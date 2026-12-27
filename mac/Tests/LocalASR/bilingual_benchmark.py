#!/usr/bin/env python3
"""Actual native worker, synthetic Mac system TTS only. No mic or network.
Compare Mandarin CTC and optional bilingual Zipformer, preserving raw output
for deterministic downstream ITN tests. No real telephone numbers used."""
import sys,pathlib,subprocess,tempfile,wave,array,json,queue,threading,time,struct,unicodedata,os
root=pathlib.Path(sys.argv[1] if len(sys.argv)>1 else 'Resources/local-asr/runtime').resolve()
mode_list=('bilingual',) if '--bilingual-only' in sys.argv else ('zh','bilingual')
leading=3200 if '--leading-pad' in sys.argv else 0
if '--repeat' in sys.argv:mode_list*=2
examples=[
 ('zh','你好请帮我打开语音通话',[('Tingting','你好请帮我打开语音通话')]),
 ('zh','今天下午天气很好我们出去散步',[('Tingting','今天下午天气很好我们出去散步')]),
 ('zh','工作模式可以使用本地文件',[('Tingting','工作模式可以使用本地文件')]),
 ('zh','我们来测试一下语音识别的速度',[('Tingting','我们来测试一下语音识别的速度')]),
 ('zh','杭州西湖今天有点冷',[('Tingting','杭州西湖今天有点冷')]),
 ('en','hello please open the voice call',[('Samantha','Hello, please open the voice call.')]),
 ('en','the weather is really nice this afternoon',[('Samantha','The weather is really nice this afternoon.')]),
 ('en','could you save this file on my computer',[('Daniel','Could you save this file on my computer?')]),
 ('en','we are testing the speech recognition speed',[('Daniel','We are testing the speech recognition speed.')]),
 ('en','I need to change the application settings',[('Karen','I need to change the application settings.')]),
 ('mix','请用 English 回答我的问题',[('Tingting','请用'),('Samantha','English'),('Tingting','回答我的问题')]),
 ('mix','请打开 VS code 编辑项目',[('Tingting','请打开'),('Samantha','V S code'),('Tingting','编辑项目')]),
 ('mix','今天是 Monday 明天见',[('Tingting','今天是'),('Samantha','Monday'),('Tingting','明天见')]),
 ('number_zh','测试编号是零一二三四五六七八九',[('Tingting','测试编号是零一二三四五六七八九')]),
 ('number_zh','今年是二零二六年',[('Tingting','今年是二零二六年')]),
 ('number_zh','温度是二十三点五度',[('Tingting','温度是二十三点五度')]),
 ('number_zh','我买了三百二十五个苹果',[('Tingting','我买了三百二十五个苹果')]),
 ('number_en','the test code is zero one two three four five six seven eight nine',[('Samantha','The test code is zero one two three four five six seven eight nine.')]),
 ('number_en','the year is two thousand twenty six',[('Samantha','The year is two thousand twenty six.')]),
 ('number_en','temperature is twenty three point five degrees',[('Samantha','Temperature is twenty three point five degrees.')]),
 ('number_en','we bought three hundred twenty five apples',[('Karen','We bought three hundred twenty five apples.')]),
]
def norm(s,words=False):
 s=unicodedata.normalize('NFKC',s).lower()
 return ''.join(c for c in s if c.isalnum()) if not words else [''.join(c for c in w if c.isalnum()) for w in s.split() if any(c.isalnum() for c in w)]
def edits(a,b):
 d=list(range(len(b)+1))
 for i,x in enumerate(a,1):
  n=[i]
  for j,y in enumerate(b,1): n.append(min(n[-1]+1,d[j]+1,d[j-1]+(x!=y)))
  d=n
 return d[-1]
with tempfile.TemporaryDirectory(prefix='vc-asr-bilingual-') as td:
 d=pathlib.Path(td); fixtures=[]
 for i,(kind,expected,segments) in enumerate(examples):
  pcm=[0.0]*leading
  for j,(voice,phrase) in enumerate(segments):
   a=d/f'{i}-{j}.aiff';w=d/f'{i}-{j}.wav'
   subprocess.run(['/usr/bin/say','-v',voice,'-o',str(a),phrase],check=True,stdout=subprocess.DEVNULL)
   subprocess.run(['/usr/bin/afconvert','-f','WAVE','-d','LEI16@16000','-c','1',str(a),str(w)],check=True)
   with wave.open(str(w),'rb') as wf:
    assert (wf.getnchannels(),wf.getframerate(),wf.getsampwidth())==(1,16000,2)
    data=[x/32768 for x in array.array('h',wf.readframes(wf.getnframes()))]
   pcm.extend(data)
   if j+1<len(segments):pcm.extend([0.0]*1280)
  fixtures.append((kind,expected,pcm))
 for mode in mode_list:
  begin=time.monotonic(); cmd=[str(root/'virtualchat-asr'),str(root/'model.int8.onnx'),str(root/'tokens.txt')]
  if mode=='bilingual':cmd.append(mode)
  p=subprocess.Popen(cmd,stdin=subprocess.PIPE,stdout=subprocess.PIPE)
  q=queue.Queue()
  def reader():
   for line in p.stdout:q.put((time.monotonic(),json.loads(line)))
  threading.Thread(target=reader,daemon=True).start()
  def recv(kind,id):
   first=None
   while True:
    t,item=q.get(timeout=16)
    if item['id']!=id:continue
    if item['event']=='error':raise RuntimeError(item)
    if item['event']=='partial' and first is None and item['text']:first=t
    if item['event']==kind:return t,item,first
  def send(op,id,samples=()):
   p.stdin.write(struct.pack('<III',op,id,len(samples))+struct.pack('<%df'%len(samples),*samples));p.stdin.flush()
  try:
   t,boot,_=recv('boot',0);assert boot['text']==('bilingual' if mode=='bilingual' else '')
   def rss():return int(subprocess.check_output(['/bin/ps','-o','rss=','-p',str(p.pid)],text=True).strip())/1024
   print(json.dumps({'mode':mode,'boot_s':round(t-begin,3),'boot_rss_MiB':round(rss(),2)}),flush=True)
   stats={};latencies=[]
   for i,(kind,expected,pcm) in enumerate(fixtures,1):
    if mode=='zh' and kind not in ('zh','number_zh'):continue
    send(1,i);ready,_,_=recv('ready',i)
    for at in range(0,len(pcm),1600):send(2,i,pcm[at:at+1600])
    feed=time.monotonic();send(3,i)
    final,result,first=recv('final',i)
    got=result['text'];words=kind=='en';a,b=norm(expected,words),norm(got,words)
    if kind in ('zh','en','mix'):
     prev=stats.get(kind,(0,0));stats[kind]=(prev[0]+edits(a,b),prev[1]+len(a))
    rtf=(final-ready)/(len(pcm)/16000);latencies.append(rtf)
    print(json.dumps({'mode':mode,'kind':kind,'expected':expected,'actual':got,'edits':edits(a,b),'len':len(a),'rtf':round(rtf,4),'last_feed_final_ms':round((final-feed)*1000,2),'first_partial_compute_ms':round((first-ready)*1000,2) if first else None},ensure_ascii=False),flush=True)
   print(json.dumps({'mode':mode,'synthetic_errors':stats,'mean_compute_rtf':sum(latencies)/len(latencies),'steady_rss_MiB':round(rss(),2)}),flush=True)
   # Confirm VAD still healthy in both modes and switching does not carry text.
   send(5,99);recv('ready',99);send(6,99,[0.0]*4096);_,a,_=recv('ack',99);assert a['text']=='4096',a
   # Direct VAD→ASR switch cancels the old stream and reinitializes sample position.
   handoff=time.monotonic();send(1,100);ready,_,_=recv('ready',100)
   send(2,100,[0.0]*4096);_,a,_=recv('ack',100);assert a['text']=='4096',a
   send(3,100);assert recv('final',100)[1]['text']==''
   # Cancel one partial stream via op=1 with fresh id: old text and prefix
   # cannot leak into empty or subsequent turn.
   send(1,101);recv('ready',101);send(2,101,fixtures[0][2][:4096])
   send(1,102);recv('ready',102);send(2,102,[0.0]*4096);_,a,_=recv('ack',102);assert a['text']=='4096'
   send(3,102);assert recv('final',102)[1]['text']==''
   # After canceled stream and VAD switch, a real fixture must still decode.
   send(1,103);recv('ready',103)
   for off in range(0,len(fixtures[0][2]),1600):send(2,103,fixtures[0][2][off:off+1600])
   send(3,103);assert '语音通话' in recv('final',103)[1]['text']
   print(f'PASS VAD→ASR warm handoff={1000*(ready-handoff):.3f}ms, exact ACK positions, canceled stream/empty reset, subsequent real text',flush=True)
  finally:
   p.stdin.close();_,status,usage=os.wait4(p.pid,0);p.returncode=os.waitstatus_to_exitcode(status)
   print(json.dumps({'mode':mode,'worker_exit':p.returncode,'peak_rss_MiB':round(usage.ru_maxrss/2**20,2)}),flush=True)
   assert p.returncode==0
