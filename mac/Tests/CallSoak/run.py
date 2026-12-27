import sys,subprocess,plistlib,os,shutil,pathlib,time,threading
from pathlib import Path
q=Path(__file__).resolve().parent
src=Path(sys.argv[1]).resolve(); label=sys.argv[2]; o=q/label;o.mkdir(exist_ok=True)
app=o/'Soak.app'/'Contents'; b=app/'MacOS'/'Soak'; b.parent.mkdir(parents=True,exist_ok=True); res=app/'Resources';res.mkdir(exist_ok=True)
for n in ('local-asr','call-input-dsp','voice-setup'):
 p=res/n
 if not p.exists():p.symlink_to(src/'Resources'/n)
(app/'Info.plist').write_bytes(plistlib.dumps({'CFBundleExecutable':'Soak','CFBundleIdentifier':'org.virtualchat.private.soakfixture','CFBundlePackageType':'APPL'}))
for i,t in enumerate(['请帮我打开语音通话','今天天气怎么样','我想做一个测试','请告诉我现在几点']):
 subprocess.run(['say','-v','Tingting','-o',str(o/f'{i}.aiff'),t],check=True)
 subprocess.run(['afconvert','-f','WAVE','-d','LEI16@16000','-c','1',str(o/f'{i}.aiff'),str(o/f'{i}.wav')],check=True)
if os.environ.get('QA_STRESS')=='1':
 import wave
 with wave.open(str(o/'stress-audio.wav'),'wb') as w:
  w.setnchannels(1);w.setsampwidth(2);w.setframerate(32000);w.writeframes(bytes(32000*2*4))
s=(src/'Sources/VoiceCallCore.swift').read_text();j=s.index('@MainActor final class LocalASRMicrophoneListener');a=s[:j];s=s[j:]
i=s.index('            let status=AVCaptureDevice.authorizationStatus');f=s.index('            let decoder=',i);s=s[:i]+'            guard self.token==id,!Task.isCancelled else{return}\n'+s[f:]
i=s.index('                let eng=AVAudioEngine()');f=s.index('                self.captureBegan=',i)
s=s[:i]+'''                let format=TestTap.inputFormat(duringReply:barge != nil),activity=self.activity
                guard let pipe=LocalASRMicrophonePipe(source:format,emit:{router.feed($0)},observe:{activity.observe($0)},enhancedEmit:self.automaticEndpoint ? {dry,gate in router.feed(dry,enhanced:gate)}:nil) else{fatalError("fixture format")}
                self.pipe=pipe;TestTap.pipe=pipe
'''+s[f:]
s=s.replace(',let eng=self.engine else{return}', ' else{return}',1).replace('engineRunning:eng.isRunning,','engineRunning:true,',1)
marker='if clean != self.latest{self.latest=clean;self.lastChange=ContinuousClock.now}'
assert s.count(marker)==1
s=s.replace(marker,'if !clean.isEmpty{TestTap.partial()}\n            '+marker,1)
if os.environ.get('QA_TRACE')=='1':
 marker='finishing=true;monitor?.cancel();monitor=nil\n'
 pos=s.index(marker,s.index('private func finishDuplex'))
 s=s[:pos]+'TestTap.captureTrace(recording)\n        '+s[pos:]
 marker='let probeFinal=self.probePrefix'
 s=s.replace(marker,marker+';print("TRACE_PROBE",TestTap.index,probeFinal)',1)
 marker='let clean=fullText.trimmingCharacters(in:.whitespacesAndNewlines)'
 s=s.replace(marker,marker+';print("TRACE_FULL",TestTap.index,clean)',1)
(o/'VoiceCallCore.swift').write_text(a+s)
names='APICredentialFiles ChatAPI CustomVoice VoiceEngine LongSpeech GoogleTTS GoogleTTSRouting VoiceSetup CallSpeechSegmenter CallPromptContext ModernCallSpeech CallVoiceSession LocalSystemSpeechWriter StudioNotifications CallStreamingAPI CallAudioCues CallLatency LocalASRSession ASRRefinement CallInputDSP CallComputerTools WorkComputer WorkProtocol'.split()
subprocess.run(['xcrun','swiftc','-swift-version','5','-parse-as-library',*[str(src/'Sources'/(n+'.swift')) for n in names],str(o/'VoiceCallCore.swift'),str(q/'Soak.swift'),'-o',str(b)],check=True)
with (o/'soak.log').open('w') as log,(o/'resource.tsv').open('w') as stats:
 proc=subprocess.Popen([str(b),str(o)],stdout=log,stderr=log)
 while proc.poll() is None:
  lines=subprocess.check_output(['ps','-axo','pid=,ppid=,rss=,%cpu=,comm='],text=True).splitlines()
  rows=[x.split(None,4) for x in lines]; family={proc.pid}
  for _ in range(4):family.update(int(r[0]) for r in rows if len(r)>=4 and int(r[1]) in family)
  samples=[r for r in rows if len(r)>=4 and int(r[0]) in family]
  print(time.time(),len(samples),sum(int(r[2]) for r in samples),sum(float(r[3]) for r in samples),file=stats,flush=True)
  if int(time.time())%10==0:
   for pid in family:
    v=subprocess.run(['ps','-M','-p',str(pid),'-o','pid='],capture_output=True,text=True)
    print('THREADS',time.time(),pid,len(v.stdout.splitlines()),file=stats,flush=True)
  time.sleep(1)
 sys.exit(proc.returncode)
