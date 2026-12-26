from pathlib import Path
import sys, os, argparse, json
import numpy as np
import soundfile as sf
import yaml

r = Path(__file__).resolve().parent
g = r / 'GPT-SoVITS'
os.chdir(g)
sys.path[:0] = [str(g / 'GPT_SoVITS'), str(g)]
from TTS_infer_pack.TTS import TTS, TTS_Config

ap = argparse.ArgumentParser(description='本机 GPT-SoVITS v2 文字转语音')
ap.add_argument('--epoch', type=int, choices=(4,6), default=4)
ap.add_argument('--text', required=True)
ap.add_argument('--output', type=Path, required=True)
ap.add_argument('--reference', choices=('virtualchat_0012.wav','virtualchat_0102.wav'), default='virtualchat_0012.wav')
ap.add_argument('--lowtemp', action='store_true')
ap.add_argument('--seed', type=int, default=1235)
args = ap.parse_args()
weights = list((g/'SoVITS_weights_v2').glob(f'virtualchat_e{args.epoch}_s*.pth'))
assert len(weights)==1, weights
refs = json.loads((g/'references/references.json').read_text('utf8'))
cfg=dict(device='cpu',is_half=False,version='v2',
         t2s_weights_path=str(g/f'GPT_weights_v2/virtualchat-e{args.epoch}.ckpt'),
         vits_weights_path=str(weights[0]),
         bert_base_path=str(g/'GPT_SoVITS/pretrained_models/chinese-roberta-wwm-ext-large'),
         cnhuhbert_base_path=str(g/'GPT_SoVITS/pretrained_models/chinese-hubert-base'))
for key in ('t2s_weights_path','vits_weights_path','bert_base_path','cnhuhbert_base_path'):
    assert Path(cfg[key]).exists(), cfg[key]
cfgpath=r/'config'/f'cpu-gpt-e{args.epoch}.yaml'
cfgpath.write_text(yaml.safe_dump({'custom':cfg}),encoding='utf8')
pipe=TTS(TTS_Config(str(cfgpath)))
params=dict(text=args.text,text_lang='all_zh',ref_audio_path=str(g/'references'/args.reference),
            prompt_text=refs[args.reference],prompt_lang='all_zh',
            text_split_method='cut5' if len(args.text)>100 else 'cut0',
            batch_size=1,seed=args.seed,parallel_infer=False,
            use_cuda_graph=False,use_flash_attention=False,streaming_mode=False)
if args.lowtemp: params.update(temperature=0.75,top_p=0.9,top_k=15)
chunks=[];rate=None
for sr,a in pipe.run(params):
    rate=sr;chunks.append(a)
assert chunks,'No output'
a=np.concatenate(chunks)
assert np.isfinite(a).all() and len(a)>rate//10 and np.max(np.abs(a.astype('float32')))>10
args.output.parent.mkdir(parents=True,exist_ok=True);sf.write(args.output,a,rate)
print(f'Voice generated: {args.output}, {rate}Hz, {len(a)/rate:.2f}s',flush=True)
