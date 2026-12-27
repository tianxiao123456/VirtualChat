// VirtualChat local ASR bridge. Fixed framed stdin (float32 LE, mono/16kHz)
// and bounded JSON lines stdout. No microphone/device, network or disk audio I/O.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <unistd.h>
#include <sys/resource.h>
#include <limits.h>
#include "sherpa-onnx/c-api/c-api.h"
static int read_exact(void *dst,size_t n){return fread(dst,1,n,stdin)==n;}
static void json_string(const char *s) {
  putchar('"');
  for (const unsigned char *p=(const unsigned char*)s;*p;p++){
    if(*p=='"'||*p=='\\'){putchar('\\');putchar(*p);}
    else if(*p<32)printf("\\u%04x",*p);
    else putchar(*p);
  }
  putchar('"');
}
static void emit(const char *event,uint32_t id,const char *text){
  printf("{\"event\":\"%s\",\"id\":%u,\"text\":",event,id);
  json_string(text?text:""); puts("}"); fflush(stdout);
}
static int drain(const SherpaOnnxOnlineRecognizer *r,const SherpaOnnxOnlineStream *s){
  int decoded=0;
  for(;decoded<256 && SherpaOnnxIsOnlineStreamReady(r,s);decoded++)SherpaOnnxDecodeOnlineStream(r,s);
  return decoded;
}
static void sanitize(float *samples,uint32_t n){
  for(uint32_t i=0;i<n;i++){if(!isfinite(samples[i]))samples[i]=0;else if(samples[i]>1)samples[i]=1;else if(samples[i]<-1)samples[i]=-1;}
}
static void ack(uint32_t id,uint32_t total,uint32_t *last_ack){
  if(total-*last_ack>=4096){
    char count[32];snprintf(count,sizeof count,"%u",total);
    emit("ack",id,count);*last_ack=total;
  }
}
static const SherpaOnnxVoiceActivityDetector *create_vad(const char *model){
  char path[PATH_MAX];const char *slash=strrchr(model,'/');
  size_t dir=slash?(size_t)(slash-model+1):0;
  if(dir+sizeof("silero_vad.int8.onnx")>sizeof path)return NULL;
  memcpy(path,model,dir);strcpy(path+dir,"silero_vad.int8.onnx");
  if(access(path,R_OK)!=0)return NULL;
  SherpaOnnxVadModelConfig cfg;memset(&cfg,0,sizeof cfg);
  cfg.silero_vad.model=path;
  cfg.silero_vad.threshold=0.5f;
  cfg.silero_vad.min_speech_duration=0.064f;
  cfg.silero_vad.min_silence_duration=0.032f;
  cfg.silero_vad.max_speech_duration=20.0f;
  cfg.silero_vad.window_size=512;
  cfg.sample_rate=16000;cfg.num_threads=1;cfg.provider="cpu";
  // Bounded history, and segment queue is drained immediately while streaming.
  return SherpaOnnxCreateVoiceActivityDetector(&cfg,22.0f);
}
// Exactly one existing Silero instance; optional op9 tracks acoustic end-of-speech
// on this same native thread. Off during ordinary dictation and full frozen replay.
static void classify(const SherpaOnnxVoiceActivityDetector *vad,const float *samples,uint32_t n,uint32_t id,const char *event,
  uint32_t *end,uint32_t *pending,float frame[512]){
      for(uint32_t i=0;i<n;){
        uint32_t take=512-(*pending);if(take>n-i)take=n-i;
        memcpy(frame+(*pending),samples+i,take*sizeof(float));(*pending)+=take;i+=take;
        if((*pending)==512){
          SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad,frame,512);
          (*end)+=512;(*pending)=0;
          char state[48];snprintf(state,sizeof state,"%d:%u",
            SherpaOnnxVoiceActivityDetectorDetected(vad)?1:0,(*end));
          emit(event,id,state);
          while(!SherpaOnnxVoiceActivityDetectorEmpty(vad))SherpaOnnxVoiceActivityDetectorPop(vad);
        }
      }
}
#ifndef ASR_THREADS
#define ASR_THREADS 1
#endif
static int sibling_path(char *out,size_t cap,const char *base,const char *relative){
  const char *slash=strrchr(base,'/');
  size_t prefix=slash?(size_t)(slash-base+1):0;
  size_t len=strlen(relative);
  if(prefix+len+1>cap)return 0;
  memcpy(out,base,prefix);memcpy(out+prefix,relative,len+1);
  return access(out,R_OK)==0;
}
// Native command-line mode is fixed for this process. The default and older
// two-argument clients keep the previous Mandarin recognizer, and bilingual
// mode fails closed if any requested asset is absent (no disguised fallback).
int main(int argc,char **argv){
  int bilingual=0,front=0;
  if(argc<3 || argc>5)return 2;
  for(int i=3;i<argc;i++){
    if(!strcmp(argv[i],"bilingual") && !bilingual && !front)bilingual=1;
    else if(!strcmp(argv[i],"front") && !front && i==argc-1)front=1;
    else return 2;
  }
  // Playback-stage inference must yield to TTS and other foreground work.
  // Both models still use exactly one ONNX inference thread; no busy loops.
  if(front)(void)setpriority(PRIO_PROCESS,0,5);
  struct rlimit core={0,0};setrlimit(RLIMIT_CORE,&core);
  setvbuf(stdout,NULL,_IOLBF,0);
  SherpaOnnxOnlineRecognizerConfig c; memset(&c,0,sizeof(c));
  c.feat_config.sample_rate=16000; c.feat_config.feature_dim=80;
  char encoder[PATH_MAX],decoder[PATH_MAX],joiner[PATH_MAX],tokens[PATH_MAX];
  if(bilingual){
    if(!sibling_path(encoder,sizeof encoder,argv[1],"bilingual/encoder.int8.onnx") ||
       !sibling_path(decoder,sizeof decoder,argv[1],"bilingual/decoder.onnx") ||
       !sibling_path(joiner,sizeof joiner,argv[1],"bilingual/joiner.int8.onnx") ||
       !sibling_path(tokens,sizeof tokens,argv[1],"bilingual/tokens.txt"))return 3;
    c.model_config.transducer.encoder=encoder;
    c.model_config.transducer.decoder=decoder;
    c.model_config.transducer.joiner=joiner;
    c.model_config.tokens=tokens;
  }else{c.model_config.zipformer2_ctc.model=argv[1];c.model_config.tokens=argv[2];}
  c.model_config.num_threads=ASR_THREADS;c.model_config.provider="cpu"; c.model_config.debug=0;
  c.decoding_method=(bilingual&&!front)?"modified_beam_search":"greedy_search";c.max_active_paths=4;c.enable_endpoint=0;
  const SherpaOnnxOnlineRecognizer *r=SherpaOnnxCreateOnlineRecognizer(&c);
  if(!r)return 3;
  const SherpaOnnxOnlineStream *s=NULL;
  const SherpaOnnxVoiceActivityDetector *vad=create_vad(argv[1]);
  int vad_mode=0, timed_asr=0;
  uint32_t vad_frame_end=0,vad_pending=0;
  float vad_frame[512];
  uint32_t active=0,total=0,last_ack=0; char prev[4096]={0}; float samples[8192];
  emit("boot",0,front?(bilingual?"front-bilingual":"front-zh"):(bilingual?"bilingual":""));
  uint32_t hdr[3];
  while(read_exact(hdr,sizeof hdr)){
    uint32_t op=hdr[0],id=hdr[1],n=hdr[2];
    if(n>8192 || ((op!=2 && op!=6) && n!=0) || !((op>=1 && op<=3)||(op>=5 && op<=9)))return 4;
    if(n && !read_exact(samples,n*sizeof(float)))break;
    if(op==5){
      if(s){SherpaOnnxDestroyOnlineStream(s);s=NULL;}
      if(!vad){emit("error",id,"本地语音检测模型未安装。");active=0;vad_mode=0;continue;}
      SherpaOnnxVoiceActivityDetectorReset(vad);
      active=id;total=0;last_ack=0;vad_frame_end=0;vad_pending=0;vad_mode=1;
      emit("ready",id,"");continue;
    }
    if(op==1 || op==9){
      timed_asr=op==9 && vad!=NULL;
      if(timed_asr){SherpaOnnxVoiceActivityDetectorReset(vad);vad_frame_end=vad_pending=0;}
      if(vad_mode){SherpaOnnxVoiceActivityDetectorReset(vad);vad_mode=0;}
      if(s)SherpaOnnxDestroyOnlineStream(s);
      s=SherpaOnnxCreateOnlineStream(r);active=id;total=0;last_ack=0;prev[0]=0;
      if(!s){emit("error",id,"无法启动本地识别流。");continue;}
      if(bilingual){
        // Seed the bilingual model with 200ms of zero context immediately.
        // No wall-clock wait; this synthetic prefix is never added to the
        // submitted PCM count/heartbeat and is not shared between streams.
        float prefix[3200]={0};
        SherpaOnnxOnlineStreamAcceptWaveform(s,16000,prefix,3200);
      }
      emit("ready",id,"");continue;
    }
    if(active!=id)continue;
    if(op==8){
      // Ordered on stdin: this acknowledgement follows all previously
      // submitted PCM decode. No final transcript is generated. A receiver
      // can now activate the complete worker without overlapping inference.
      if(s){SherpaOnnxDestroyOnlineStream(s);s=NULL;}
      if(vad_mode && vad)SherpaOnnxVoiceActivityDetectorReset(vad);
      vad_mode=0;active=0;total=0;last_ack=0;vad_frame_end=0;vad_pending=0;prev[0]=0;
      emit("cancelled",id,"");continue;
    }
    if(vad_mode){
      if(op==7){
        SherpaOnnxVoiceActivityDetectorReset(vad);vad_mode=0;active=0;
        emit("final",id,"");continue;
      }
      if(op!=6)continue;
      // VAD-only input can run throughout TTS without invoking Zipformer.
      // 32-bit counter supports >74h continuous mode; guard before overflow.
      if(total>UINT32_MAX-n){emit("error",id,"本地语音检测时长超过限制。");vad_mode=0;active=0;continue;}
      sanitize(samples,n);total+=n;
      classify(vad,samples,n,id,"vad",&vad_frame_end,&vad_pending,vad_frame);
      ack(id,total,&last_ack);continue;
    }
    if(!s || (op!=2 && op!=3))continue;
    if(op==2){
      if(total+n>16000*100){emit("error",id,"本地录音时长超过限制。");SherpaOnnxDestroyOnlineStream(s);s=NULL;continue;}
      total+=n;
      sanitize(samples,n);
      if(timed_asr)classify(vad,samples,n,id,"activity",&vad_frame_end,&vad_pending,vad_frame);
      if(n)SherpaOnnxOnlineStreamAcceptWaveform(s,16000,samples,n);
      // A live tap supplies many PCM packets smaller than a model chunk.
      // The CTC result cannot change until decode advances: don't allocate,
      // copy and destroy a Sherpa result for unchanged decoder state.
      // Acknowledgements still count every accepted PCM sample, including
      // silence, and finalization always reads the fully padded result.
      if(!drain(r,s)){ack(id,total,&last_ack);continue;}
    }else{
      float pad[16000]={0};SherpaOnnxOnlineStreamAcceptWaveform(s,16000,pad,16000);
      SherpaOnnxOnlineStreamInputFinished(s);drain(r,s);
    }
    const SherpaOnnxOnlineRecognizerResult *result=SherpaOnnxGetOnlineStreamResult(r,s);
    const char *txt=result && result->text?result->text:"";
    if(op==3){emit("final",id,txt);SherpaOnnxDestroyOnlineStream(s);s=NULL;}
    else if(strcmp(prev,txt)){emit("partial",id,txt);snprintf(prev,sizeof prev,"%s",txt);}
    if(result)SherpaOnnxDestroyOnlineRecognizerResult(result);
    if(op==2)ack(id,total,&last_ack);
  }
  if(s)SherpaOnnxDestroyOnlineStream(s);
  if(vad)SherpaOnnxDestroyVoiceActivityDetector(vad);
  SherpaOnnxDestroyOnlineRecognizer(r);return 0;
}
