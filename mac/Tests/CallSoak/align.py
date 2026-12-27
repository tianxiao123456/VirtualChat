import pathlib,sys,wave,audioop,array,statistics,math
p=pathlib.Path(sys.argv[1]);i=int(sys.argv[2]);fn=p/f'archive-{i}.raw'
a=array.array('f');a.frombytes(fn.read_bytes())
aa=array.array('h',(max(-32768,min(32767,round(v*32768))) for v in a)); clip=(i-1)%4
with wave.open(str(p/f'{clip}.wav'),'rb') as w:b=array.array('h');b.frombytes(w.readframes(w.getnframes()))
if i==3:b=array.array('h',(round(v*.1) for v in b))
on=next((j for j in range(len(b)) if abs(b[j])>98),0)
offsets=[]
for ts in [.35,.55,.75,1,1.20]:
 start=int(ts*16000);ref=b[start:start+256].tobytes()
 if audioop.rms(ref,2)<20:continue
 lo=max(0,next((j for j,v in enumerate(aa) if abs(v)>20),0)-32);hi=min(len(aa),lo+int(1.6*16000));idx,factor=audioop.findfit(aa[lo:hi].tobytes(),ref);idx+=lo;x=aa[idx:idx+256];y=b[start:start+256]
 delta=idx-start;dot=sum(i*j for i,j in zip(x,y));den=math.sqrt(sum(v*v for v in x)*sum(v*v for v in y));r=dot/max(den,1)
 if r>.90:offsets.append(delta)
 print(ts,idx,start,delta,'r',round(r,4))
if offsets:
 z=statistics.median(offsets);print('first-input-sample-in-archive-ms',round(z/16,1),'first-nonsilent-input-ms',round(on/16,1),'preserved-before-first-sound-ms',round((z+on)/16,1),'archive-frames',len(a))
