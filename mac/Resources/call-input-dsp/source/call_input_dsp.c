// Offline capture normalizer, based on Xiph RNNoise v0.1. See COPYING.
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "rnnoise.h"
#define EXPORT __attribute__((visibility("default")))
enum { FRAME=160, HI=480, TAPS=61, DELAY=340 };
typedef struct {
 DenoiseState *rn;
 float up[TAPS], down[TAPS], raw[DELAY];
 int upPos, downPos, rawPos, pos, vadRun;
 float hi[HI], reduced[FRAME], delayedRaw[FRAME], out[FRAME];
 float previousVad, gain, noiseFloor, rmsHistory[20];
 int historyPos, historyCount;
} DSP;
static float fir[TAPS];
static pthread_once_t once = PTHREAD_ONCE_INIT;
static void init_common(void) {
 double sum=0;
 for(int i=0;i<TAPS;i++){
   double d=i-(TAPS-1)/2;
   double ideal=d==0 ? .30 : sin(M_PI*.30*d)/(M_PI*d);
   fir[i]=(float)(ideal*(.54-.46*cos(2*M_PI*i/(TAPS-1))));
   sum+=fir[i];
 }
 for(int i=0;i<TAPS;i++) fir[i]/=(float)sum;
 // v0.1 lazily initializes shared FFT tables: serialize the first use.
 DenoiseState *st=calloc(1,(size_t)rnnoise_get_size());
 if(st){float a[HI]={0}, b[HI]={0}; rnnoise_init(st); rnnoise_process_frame(st,b,a); rnnoise_destroy(st);}
}
static inline float filt(float *mem,int *pos,float value) {
 mem[*pos]=value;
 float y=0;
 for(int i=0,j=*pos;i<TAPS;i++,j=(j==0?TAPS-1:j-1)) y+=fir[i]*mem[j];
 *pos=(*pos+1)%TAPS; return y;
}
static inline float bounded(float f) {return fminf(.999f,fmaxf(-.999f,isfinite(f)?f:0));}
static void block(DSP *s){
 float dn[HI];
 float vad=rnnoise_process_frame(s->rn,dn,s->hi);
 double clean=0, raw=0;
 float peak=0;
 for(int i=0;i<HI;i++){
   float y=filt(s->down,&s->downPos,dn[i]/32768.f);
   if(i%3==0) s->reduced[i/3]=isfinite(y)?y:0;
 }
 for(int i=0;i<FRAME;i++){
   clean+=s->reduced[i]*s->reduced[i];
   raw+=s->delayedRaw[i]*s->delayedRaw[i];
 }
 float rms=sqrtf((float)clean/FRAME), rawRms=sqrtf((float)raw/FRAME);
 float p=s->previousVad;
 s->previousVad=isfinite(vad)?vad:0;
 // Preserve consonants/timbre of likely speech; minimal raw mix otherwise.
 // Estimate stationary background from the low envelope over 200ms.
 // Unlike RNNoise's VAD this cannot become locked to an incorrectly low
 // initial noise floor when steady noise starts at capture startup.
 s->rmsHistory[s->historyPos]=rawRms;
 s->historyPos=(s->historyPos+1)%20;
 if(s->historyCount<20)s->historyCount++;
 float ordered[20];
 for(int i=0;i<s->historyCount;i++){
    float r=s->rmsHistory[i];int j=i;
    while(j>0 && ordered[j-1]>r){ordered[j]=ordered[j-1];j--;}
    ordered[j]=r;
 }
 s->noiseFloor=fmaxf(.0005f,ordered[(s->historyCount-1)/4]);
 int voiced=s->historyCount>=20 && p>.85f && rms>.0025f && rawRms>.003f &&
   rawRms>2.f*s->noiseFloor;
 float mix=(p>.80f && rms>.0015f && rawRms>.002f) ?
    fminf(.35f,.35f*rms/(rawRms+.00001f)) : .02f;
 if(voiced) {
   if(s->vadRun<1000) s->vadRun++;
 } else {s->vadRun=0;}
 for(int i=0;i<FRAME;i++){
   s->out[i]=(1-mix)*s->reduced[i]+mix*s->delayedRaw[i];
   peak=fmaxf(peak,fabsf(s->out[i]));
 }
 // Digital-only <=+6dB, sustained voiced confidence, no noise amplification.
 float target=s->vadRun>=5 ? fmaxf(1,fminf(2,.045f/(rms+1e-6f))) : 1;
 // If a frame is not clearly voiced, never increase its RMS versus the
 // aligned dry signal. Reduce persistent background even if RNNoise
 // predicts residual voice. No additional hard noise gate.
 if(!voiced) {
   float ceiling=rawRms > 0 ? rawRms/(rms*(1-mix)+mix*rawRms+1e-6f) : 0;
   if(rawRms<=1.3f*s->noiseFloor && p<.65f) ceiling=fminf(ceiling,.75f);
   target=fminf(target,ceiling);
 }
 target=fminf(target,.89f/fmaxf(.001f,peak));
 if(!voiced) s->gain=fminf(s->gain,target);
 float next=s->gain+(target-s->gain)*(target>s->gain?.12f:.8f);
 float applied=fminf(next,.89f/fmaxf(.001f,peak));
 for(int i=0;i<FRAME;i++) {
   float g=fminf(s->gain+(applied-s->gain)*(i+1)/FRAME,.89f/fmaxf(.001f,peak));
   s->out[i]=bounded(s->out[i]*g);
 }
 s->gain=applied;
}
EXPORT uint32_t vc_input_dsp_version(void){return 1;}
EXPORT uint32_t vc_input_dsp_latency_samples(void){return DELAY;}
EXPORT void *vc_input_dsp_create(void){
 pthread_once(&once,init_common);
 DSP *s=calloc(1,sizeof(DSP)); if(!s)return NULL;
 s->rn=calloc(1,(size_t)rnnoise_get_size());
 if(!s->rn){free(s);return NULL;}
 rnnoise_init(s->rn);s->gain=1;return s;
}
EXPORT void vc_input_dsp_reset(void *p){
 DSP *s=p;if(!s)return; DenoiseState *rn=s->rn;
 memset(s,0,sizeof(*s));s->rn=rn;rnnoise_init(rn);s->gain=1;
}
EXPORT void vc_input_dsp_destroy(void *p){
 DSP *s=p;if(!s)return;rnnoise_destroy(s->rn);free(s);
}
static void process_pair(void *p,const float *input,float *output,float *dry,uint32_t n){
 DSP *s=p;if(!input||!output)return;
 if(!s){memmove(output,input,n*sizeof(float));if(dry)memmove(dry,input,n*sizeof(float));return;}
 for(uint32_t i=0;i<n;i++){
   float x=fminf(1.f,fmaxf(-1.f,isfinite(input[i])?input[i]:0)); int j=s->pos;
   if(dry) dry[i]=s->raw[s->rawPos];
   output[i]=s->out[j]; // Complete previous block; fixed framing 10ms.
   enum { RAW_BLOCK_DELAY=DELAY-FRAME };
   int delayed=(s->rawPos+DELAY-RAW_BLOCK_DELAY)%DELAY;
   s->delayedRaw[j]=s->raw[delayed]; s->raw[s->rawPos]=x;
   s->rawPos=(s->rawPos+1)%DELAY;
   for(int k=0;k<3;k++) s->hi[j*3+k]=filt(s->up,&s->upPos,k==0?x*3.f:0)*32768.f;
   if(++s->pos==FRAME){block(s);s->pos=0;}
 }
}

EXPORT void vc_input_dsp_process(void *p,const float *input,float *output,uint32_t n){process_pair(p,input,output,NULL,n);}
EXPORT void vc_input_dsp_process_pair(void *p,const float *input,float *output,float *dry,uint32_t n){process_pair(p,input,output,dry,n);}
