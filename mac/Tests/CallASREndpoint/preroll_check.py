"""Uses only the locally synthesized QA fixture; no microphone or remote input."""
import sys,struct,wave,array,json,subprocess,hashlib
from pathlib import Path
import tempfile
scratch=None
if len(sys.argv)>1:
 audio=Path(sys.argv[1])
else:
 scratch=tempfile.TemporaryDirectory(prefix="vc-preroll-")
 audio=Path(scratch.name)/"fixture.wav"
 aiff=audio.with_suffix(".aiff")
 subprocess.run(["/usr/bin/say","-v","Tingting","-o",str(aiff),"请告诉我现在几点"],check=True)
 subprocess.run(["/usr/bin/afconvert","-f","WAVE","-d","LEI16@16000","-c","1",str(aiff),str(audio)],check=True)
print("fixture SHA256",hashlib.sha256(audio.read_bytes()).hexdigest(),flush=True)
rt=Path(__file__).resolve().parents[2]/'Resources/local-asr/runtime'
wavefile=wave.open(str(audio));a=array.array("h",wavefile.readframes(wavefile.getnframes()));speech=[v/32768 for v in a]
assert wavefile.getframerate()==16000
def packet(op,id,samples=[]):
 return struct.pack("<III",op,id,len(samples))+struct.pack("<%sf"%len(samples),*samples)
def invoke(wire):
 return [json.loads(l) for l in subprocess.run([str(rt/'virtualchat-asr'),str(rt/'model.int8.onnx'),str(rt/'tokens.txt'),'front'],input=wire,stdout=subprocess.PIPE,check=True).stdout.splitlines()]
for offset in range(0,512,64):
 pcm=[0.]*(16000+offset)+speech+[0.]*8192
 wire=packet(5,1)+b''.join(packet(6,1,pcm[i:i+512]) for i in range(0,len(pcm),512))+packet(7,1)
 v=invoke(wire);pos=next(int(m['text'].split(':')[1]) for m in v if m['event']=='vad' and m['text'].startswith('1:'))
 trims={'96ms':pos-512-1536,'500ms':pos-8000}
 wire=b''
 for j,(name,start) in enumerate(trims.items(),2):
  pieces=pcm[max(start,0):];wire+=packet(1,j)+b''.join(packet(2,j,pieces[i:i+512]) for i in range(0,len(pieces),512))+packet(3,j)
 finals=[m['text'] for m in invoke(wire) if m['event']=='final']
 print(offset,'silero ms',round((pos-16000-offset)/16),'first retained ms',[(k,round((i-16000-offset)/16)) for k,i in trims.items()],finals,flush=True)
 assert finals[1]=='请告诉我现在几点',finals
