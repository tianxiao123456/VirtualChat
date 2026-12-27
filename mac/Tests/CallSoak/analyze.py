import re,json,sys,statistics,math
from pathlib import Path
d=Path(sys.argv[1]);expected=int(sys.argv[2]) if len(sys.argv)>2 else 12
t=(d/'soak.log').read_text()
def metric(vals):
 a=sorted(vals)
 if not a:return None
 return {'n':len(a),'min_ms':round(a[0],1),'p50_ms':round(statistics.median(a),1),'p95_ms':round(a[math.ceil(.95*len(a))-1],1),'max_ms':round(a[-1],1),'under_500ms':sum(n<500 for n in a)}
asrs=re.findall(r'^ASR (\d+) (.+?) tail_ms (-?[\d.]+)',t,re.M)
req=re.findall(r'^ROUND (\d+) speech_end_to_player_request_ms (-?[\d.]+) api_to_player_ms (-?[\d.]+)',t,re.M)
driver=re.findall(r'^DRIVER (\d+) end_to_driver_started_ms (-?[\d.]+)',t,re.M)
samples=[list(map(float,x.split())) for x in (d/'resource.tsv').read_text().splitlines() if x[0].isdigit()]
counts=[int(row[0]) for row in asrs]
partials=re.findall(r'^PARTIAL (\d+) onset_to_internal_partial_ms ([.\d]+)',t,re.M)
thread_rows=[x.split() for x in (d/'resource.tsv').read_text().splitlines() if x.startswith('THREADS')]
sample_sums=[]
for r in thread_rows:
 time=float(r[1]);n=int(r[3])
 if not sample_sums or time-sample_sums[-1][0]>.7:sample_sums.append([time,n])
 else:sample_sums[-1][1]+=n
want=['请帮我打开语音通话','今天天气怎么样','我想做1个测试','请告诉我现在几点']
summary={'duration':float((re.search(r'^DONE ([.\d]+)',t,re.M) or [None,0])[1]),'expected_turns':expected,'submitted_turns':counts,'duplicate_turns':len(counts)-len(set(counts)),'missing_turns':sorted(set(range(1,expected+1))-set(counts)),'transcript_mismatches':[(int(i),v) for i,v,_ in asrs if v.replace('一个','1个')!=want[(int(i)-1)%4]],'end_to_local_transcript_and_mock_request':metric([float(n) for _,_,n in asrs]),'end_to_play_queue_lower_bound':metric([float(n) for _,n,_ in req]),'mock_request_to_play_queue':metric([float(n) for _,_,n in req]),'end_to_avdriver_started_not_acoustic':metric([float(n) for _,n in driver]),'completed_replies':len(req),'resource_peak_sum_RSS_MiB_not_unique':round(max(r[2] for r in samples)/1024,1),'resource_peak_processes':int(max(r[1] for r in samples)),'unexpected_phase_events':re.findall(r'^PHASE .+? (?:paused|recovering).*$' ,t,re.M)}
summary['onset_to_first_internal_partial']=metric([float(v) for _,v in partials])
summary['max_observed_total_threads']=max([s[1] for s in sample_sums],default=None)
summary['max_sampled_total_cpu_percent']=round(max(r[3] for r in samples),1)
print(json.dumps(summary,indent=2,ensure_ascii=False))
if summary['transcript_mismatches'] or summary['duration']<180 and expected==12 or summary['missing_turns'] or summary['duplicate_turns'] or summary['unexpected_phase_events'] or (len(req)!=expected and expected==12):sys.exit(2)
