from pathlib import Path
import json
q=Path(__file__).parent
def read(n):return json.loads((q/n/'summary.json').read_text())
def num(s,k,m='p50_ms'):return s[k][m]
b,f,st0,st=map(read,('baseline','final-v3','stress-baseline','stress-v3'))
tail=lambda n: next(float(x.split('tail_ms ')[1]) for x in (q/n/'soak.log').read_text().splitlines() if x.startswith('ASR 3 '))
text=f"""# VirtualChat 语音多轮实机验收

同一台 Mac，在实际时间播放合成普通话输入。主流程走项目的 RNNoise、Silero、原生 ASR、对话控制器、真实 e4 声库、音量设为 0 的真实 AVAudioPlayer。模型回复由 25 ms 本地测试流提供，12 条回复均不同。没有读取个人对话、采集房间声音、使用用户的 API Key 或改变系统音量。因此验证的是本机软件链路，而不是实际房间回声、蓝牙或公网服务商。

- 修复前：{b['duration']:.1f} 秒，{b['completed_replies']}/12 轮完成；说完至本地识别完成并交给模型，中位 {num(b,'end_to_local_transcript_and_mock_request')} ms，P95 {num(b,'end_to_local_transcript_and_mock_request','p95_ms')} ms；说完至声音进入播放队列中位 {num(b,'end_to_play_queue_lower_bound')} ms。
- 第一轮完整候选：182 秒；12 次发送、12 次播放，但同一句“请告诉我现在几点”3 次误为“并告诉我现在几点”，未准予通过。压力测试另一次的探测和完整识别均误为“听”。合成输入与归档波形对齐证实 96 ms 前置缓存截掉了 45.6 ms 的有效字头；恢复 500 ms 前置缓存后，标准复测在字头前保留了 310.4 ms。
- 修复后：{f['duration']:.1f} 秒，{f['completed_replies']}/12 轮完成，漏句 {len(f['missing_turns'])}，重复 {f['duplicate_turns']}，逐句文字错误 {len(f['transcript_mismatches'])}，意外暂停或恢复 {len(f['unexpected_phase_events'])}。
- 修复后开始说话至本地首个内部识别字：中位 {num(f,'onset_to_first_internal_partial')} ms；说完至确认转写（模型请求开始）：中位 {num(f,'end_to_local_transcript_and_mock_request')} ms，P95 {num(f,'end_to_local_transcript_and_mock_request','p95_ms')} ms。
- 说完至声音进入播放队列：中位 {num(f,'end_to_play_queue_lower_bound')} ms（可与旧版同比）。**说完至实际 AVAudioPlayer 启动**：中位 {num(f,'end_to_avdriver_started_not_acoustic')} ms，P95 {num(f,'end_to_avdriver_started_not_acoustic','p95_ms')} ms，最快 {num(f,'end_to_avdriver_started_not_acoustic','min_ms')} ms，低于 500 ms 共 {num(f,'end_to_avdriver_started_not_acoustic','under_500ms')}/12。这里不是人耳实际听见的时间；公网模型未计入。
- 52 秒独立压力测试：4 秒的静音 WAV 正播放时发起下一句，第三句输入振幅调至原来的 10%，随后正常继续。最终 {len(st['submitted_turns'])}/5 次正确进入模型、{st['completed_replies']} 次播完（1 次依要求打断），无额外重发。弱声从说完到进入模型：{tail('stress-baseline'):.0f} → {tail('stress-v3'):.0f} ms。此项依赖真实本机识别和播放驱动，但用预制 WAV 刻意排除了 TTS 推理成本。
- 资源（含真实 e4，子进程 RSS 之和可能重复计算共享页）：峰值 {f['resource_peak_sum_RSS_MiB_not_unique']:.0f} MiB；同时最多 {f['resource_peak_processes']} 个进程，间隔采样最多 {f['max_observed_total_threads']} 个线程；该口径不能换算成系统独占内存。
- **结论：稳定性和字头问题在这组可复现测试中已修复；0.5 秒全链路目标未达标。** 三分钟不能证明任意时长或任何麦克风均不会停顿。实际带回声的扬声器、蓝牙及远程 API 仍需条件允许时验证。
"""
(q/'验收记录.md').write_text(text)
