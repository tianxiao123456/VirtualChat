// VirtualChat local SenseVoiceSmall offline verifier, no mic, disk audio or network.
// All PCM is temporary bounded memory: 16 kHz mono little-endian float32.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <unistd.h>
#include <sys/resource.h>
#include <limits.h>
#include "sherpa-onnx/c-api/c-api.h"
enum { MAX_PCM=320000, MAX_PACKET=8192, VAD_FRAME=512 };
static void erase(float *p,size_t n){
  volatile float *v=p;for(size_t i=0;i<n;i++)v[i]=0;
}
static int read_exact(void *dst,size_t n){return fread(dst,1,n,stdin)==n;}
static void json_string(const char *s) {
  putchar('"');
  for(const unsigned char *p=(const unsigned char*)(s?s:"");*p;p++){
    if(*p=='"'||*p=='\\'){putchar('\\');putchar(*p);}
    else if(*p<32)printf("\\u%04x",*p);
    else putchar(*p);
  }
  putchar('"');
}
static void emit(const char *event,uint32_t id,const char *text){
  printf("{\"event\":\"%s\",\"id\":%u,\"text\":",event,id);
  json_string(text);puts("}");fflush(stdout);
}
typedef struct {uint32_t voiced,longest;int available;} Evidence;
static void emit_final(uint32_t id,const char *text,uint32_t n,Evidence e){
  printf("{\"event\":\"final\",\"id\":%u,\"text\":",id);json_string(text);
  printf(",\"sampleCount\":%u,\"vadAvailable\":%s,\"voiceDetected\":%s,\"voicedSamples\":%u,\"longestVoicedSamples\":%u}\n",
    n,e.available?"true":"false",e.available&&e.longest>4800?"true":"false",e.voiced,e.longest);fflush(stdout);
}
static const SherpaOnnxVoiceActivityDetector *create_vad(const char *model_path){
  // Model directory is runtime/refine, use already-bundled runtime Silero.
  char path[PATH_MAX];
  const char *slash=strrchr(model_path,'/');
  size_t prefix=slash?(size_t)(slash-model_path+1):0;
  static const char relative[]="../silero_vad.int8.onnx";
  if(prefix+sizeof relative>sizeof path)return NULL;
  memcpy(path,model_path,prefix);memcpy(path+prefix,relative,sizeof relative);
  if(access(path,R_OK)!=0)return NULL;
  SherpaOnnxVadModelConfig v;memset(&v,0,sizeof v);
  v.silero_vad.model=path;
  v.silero_vad.threshold=0.5f;
  v.silero_vad.min_speech_duration=0.064f;
  v.silero_vad.min_silence_duration=0.032f;
  v.silero_vad.max_speech_duration=20.0f;
  v.silero_vad.window_size=VAD_FRAME;
  v.sample_rate=16000;v.num_threads=1;v.provider="cpu";
  return SherpaOnnxCreateVoiceActivityDetector(&v,22.0f);
}
static Evidence evidence(const SherpaOnnxVoiceActivityDetector *vad,const float *pcm,uint32_t n){
  Evidence result={0,0,0};uint32_t run=0;
  if(!vad)return result;
  result.available=1;
  SherpaOnnxVoiceActivityDetectorReset(vad);
  for(uint32_t i=0;i<n;i+=VAD_FRAME){
    float frame[VAD_FRAME]={0};
    uint32_t count=n-i;if(count>VAD_FRAME)count=VAD_FRAME;
    memcpy(frame,pcm+i,count*sizeof(float));
    SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad,frame,VAD_FRAME);
    // Precision is bounded by the VAD frame/hysteresis. Never count padding.
    if(SherpaOnnxVoiceActivityDetectorDetected(vad)){
      result.voiced+=count;run+=count;if(run>result.longest)result.longest=run;
    }else run=0;
    while(!SherpaOnnxVoiceActivityDetectorEmpty(vad))SherpaOnnxVoiceActivityDetectorPop(vad);
    erase(frame,VAD_FRAME);
  }
  SherpaOnnxVoiceActivityDetectorReset(vad);
  return result;
}
int main(int argc,char **argv){
  if(argc!=4 || (strcmp(argv[3],"zh") && strcmp(argv[3],"en") && strcmp(argv[3],"auto")))return 2;
  if(access(argv[1],R_OK) || access(argv[2],R_OK))return 3;
  struct rlimit core={0,0};setrlimit(RLIMIT_CORE,&core);
  (void)setpriority(PRIO_PROCESS,0,3);
  setvbuf(stdout,NULL,_IOLBF,0);
  // Defense in depth: the caller enforces its tighter latency limit and
  // cancels a blocked inference by killing this isolated owned process.
  alarm(12);
  SherpaOnnxOfflineRecognizerConfig c;memset(&c,0,sizeof c);
  c.feat_config.sample_rate=16000;c.feat_config.feature_dim=80;
  c.model_config.sense_voice.model=argv[1];
  c.model_config.sense_voice.language=argv[3];
  c.model_config.sense_voice.use_itn=0; // Caller controls deterministic ITN.
  c.model_config.tokens=argv[2];c.model_config.num_threads=1;
  c.model_config.provider="cpu";c.model_config.debug=0;
  c.decoding_method="greedy_search";c.max_active_paths=4;
  const SherpaOnnxOfflineRecognizer *r=SherpaOnnxCreateOfflineRecognizer(&c);
  if(!r)return 3;
  const SherpaOnnxVoiceActivityDetector *vad=create_vad(argv[1]);
  float *pcm=calloc(MAX_PCM,sizeof(float));
  if(!pcm){SherpaOnnxDestroyOfflineRecognizer(r);return 5;}
  float packet[MAX_PACKET];uint32_t active=0,total=0,last_ack=0;
  char boot[32];snprintf(boot,sizeof boot,"refine:%s",argv[3]);
  emit("boot",0,boot);alarm(30);
  uint32_t hdr[3];
  while(read_exact(hdr,sizeof hdr)){
    uint32_t op=hdr[0],id=hdr[1],n=hdr[2];
    if(!id || n>MAX_PACKET || (op!=2 && n!=0) || (op!=1&&op!=2&&op!=3&&op!=8)){erase(pcm,MAX_PCM);free(pcm);return 4;}
    if(n&&!read_exact(packet,n*sizeof(float)))break;
    if(op==1){
      erase(pcm,total);total=0;last_ack=0;active=id;emit("ready",id,"");alarm(5);continue;
    }
    if(id!=active){if(n)erase(packet,n);continue;}
    if(op==8){
      erase(pcm,total);active=0;total=0;last_ack=0;emit("cancelled",id,"");alarm(30);continue;
    }
    if(op==2){
      if(n>MAX_PCM-total){
        erase(pcm,total);erase(packet,n);active=0;total=0;last_ack=0;
        emit("error",id,"二次识别音频超过20秒限制");alarm(30);continue;
      }
      for(uint32_t i=0;i<n;i++){float v=packet[i];pcm[total+i]=!isfinite(v)?0.0f:(v>1.0f?1.0f:(v<-1.0f?-1.0f:v));}
      erase(packet,n);total+=n;
      if(total-last_ack>=4096){char count[32];snprintf(count,sizeof count,"%u",total);emit("ack",id,count);last_ack=total;}
      alarm(5);continue;
    }
    // op=3: process a single immutable turn; no partial/stale text. Native
    // input deadline stays bounded during synchronous VAD + offline decode.
    alarm(12);
    Evidence e=evidence(vad,pcm,total);
    if(!total){emit_final(id,"",total,e);}
    else{
      const SherpaOnnxOfflineStream *s=SherpaOnnxCreateOfflineStream(r);
      if(!s){emit("error",id,"无法启动二次识别流");}
      else{
        SherpaOnnxAcceptWaveformOffline(s,16000,pcm,total);
        SherpaOnnxDecodeOfflineStream(r,s);
        const SherpaOnnxOfflineRecognizerResult *res=SherpaOnnxGetOfflineStreamResult(s);
        const char *text=res&&res->text?res->text:"";
        if(strlen(text)>32768)emit("error",id,"二次识别文字超过限制");
        else emit_final(id,text,total,e);
        if(res)SherpaOnnxDestroyOfflineRecognizerResult(res);
        SherpaOnnxDestroyOfflineStream(s);
      }
    }
    erase(pcm,total);total=0;last_ack=0;active=0;alarm(30);
  }
  erase(packet,MAX_PACKET);erase(pcm,MAX_PCM);free(pcm);
  if(vad)SherpaOnnxDestroyVoiceActivityDetector(vad);
  SherpaOnnxDestroyOfflineRecognizer(r);alarm(0);return 0;
}
