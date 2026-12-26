#!/usr/bin/env python3
"""Session-local, stdio-only GPT-SoVITS worker; no HTTP server or network inference."""
import argparse
import json
import os
import re
import sys
import tempfile
from pathlib import Path

# Upstream libraries print input text. Only protocol messages may leave stdout.
_protocol = os.fdopen(os.dup(sys.stdout.fileno()), "w", encoding="utf-8", buffering=1)
with open(os.devnull, "w") as sink:
    os.dup2(sink.fileno(), sys.stdout.fileno())
    os.dup2(sink.fileno(), sys.stderr.fileno())

def send(event, **values):
    print(json.dumps({"event": event, **values}, ensure_ascii=False), file=_protocol, flush=True)

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True, type=Path)
    parser.add_argument("--epoch", required=True, type=int, choices=[4, 6])
    parser.add_argument("--profile", type=Path)
    args = parser.parse_args()
    profile=None
    if args.profile:
        profile=json.loads(args.profile.read_text("utf-8"))
        args.profile.unlink()
        os.environ["TORCH_FORCE_WEIGHTS_ONLY_LOAD"]="1"
    fast=os.environ.get("VIRIDIS_LOW_LATENCY")=="1"
    def audit(event, values):
        if event in ("socket.getaddrinfo","socket.gethostbyname","socket.gethostbyaddr") or (event=="socket.connect" and len(values)>1 and isinstance(values[1],tuple)):
            raise OSError("offline TTS only")
    sys.addaudithook(audit)
    root = args.root.resolve()
    gpt = root / "GPT-SoVITS"
    outputs = root / "outputs"
    outputs.mkdir(parents=True, exist_ok=True)
    os.chdir(gpt)
    sys.path[:0] = [str(gpt / "GPT_SoVITS"), str(gpt)]
    # The same CPU, precision, weights, reference and inference parameters as
    # voice_tts.py; only model construction/cache lifetime changes.
    import numpy as np
    import soundfile as sf
    import yaml
    import torch
    torch.set_num_interop_threads(1)
    if profile is not None:
        from utils import HParams
        torch.serialization.add_safe_globals([HParams])
        from process_ckpt import get_sovits_version_from_path_fast
        _, version, lora=get_sovits_version_from_path_fast(profile["sovitsPath"])
        if version!="v2" or lora:raise ValueError("unsupported model")
    from TTS_infer_pack.TTS import TTS, TTS_Config
    files = list((gpt / "SoVITS_weights_v2").glob(f"virtualchat_e{args.epoch}_s*.pth"))
    if profile is None and len(files) != 1:
        raise RuntimeError("model unavailable")
    ref = "virtualchat_0012.wav"
    refs = json.loads((gpt / "references/references.json").read_text("utf-8")) if profile is None else {}
    reference_path=str(gpt/"references"/ref) if profile is None else profile["referencePath"]
    transcript=refs[ref] if profile is None else profile["transcript"]
    language="all_zh" if profile is None else {"zh":"all_zh","en":"en","ja":"all_ja","ko":"all_ko","yue":"all_yue"}[profile["language"]]
    cfg = dict(device="cpu", is_half=False, version="v2",
        t2s_weights_path=str(gpt / f"GPT_weights_v2/virtualchat-e{args.epoch}.ckpt") if profile is None else profile["gptPath"],
        vits_weights_path=str(files[0]) if profile is None else profile["sovitsPath"],
        bert_base_path=str(gpt / "GPT_SoVITS/pretrained_models/chinese-roberta-wwm-ext-large"),
        cnhuhbert_base_path=str(gpt / "GPT_SoVITS/pretrained_models/chinese-hubert-base"))
    if not all(Path(cfg[k]).exists() for k in ("t2s_weights_path", "vits_weights_path", "bert_base_path", "cnhuhbert_base_path")):
        raise RuntimeError("model unavailable")
    # TTS_Config may rewrite YAML; isolate from the installed voice settings.
    with tempfile.TemporaryDirectory(prefix="virtualchat-call-config-") as scratch:
        path = Path(scratch) / "config.yaml"
        path.write_text(yaml.safe_dump({"custom": cfg}), encoding="utf-8")
        model = TTS(TTS_Config(str(path)))
        def generate(text,low_latency=fast):
            params = dict(text=text, text_lang=language, ref_audio_path=reference_path,
                prompt_text=transcript, prompt_lang=language,
                text_split_method="cut5" if len(text)>100 else "cut0",
                batch_size=1, seed=1235, parallel_infer=low_latency,
                use_cuda_graph=False, use_flash_attention=False, streaming_mode=False)
            chunks=[]; rate=None
            with torch.inference_mode() if low_latency else torch.no_grad():
                for sr, chunk in model.run(params):
                    rate=sr; chunks.append(chunk)
            if not chunks:
                raise RuntimeError("no audio")
            audio=np.concatenate(chunks)
            if rate != 32000 or audio.ndim != 1 or len(audio)<=3200 or not np.isfinite(audio).all() or np.max(np.abs(audio.astype("float32")))<=10:
                raise RuntimeError("invalid audio")
            return rate, audio
        # Prime the reference/prompt cache and CPU kernels during listening.
        generate({"all_zh":"你好。","en":"Hello.","all_ja":"こんにちは。","all_ko":"안녕하세요.","all_yue":"你好。"}[language])
        from collections import OrderedDict
        cache=OrderedDict()
        send("ready")
        for line in sys.stdin:
            if len(line)>32768:
                break
            try:
                task=json.loads(line)
                if task.get("event")=="close":
                    break
                identifier=task["id"]
                text=task["text"].strip()
                name=task["filename"]
                if not re.fullmatch(r"[0-9a-fA-F-]{36}",identifier) or not re.fullmatch(r"(?:VirtualChat 伙伴-e[46]|custom-voice)-[0-9A-Fa-f-]{36}\.wav",name):
                    raise ValueError("invalid job")
                if not text or len(text)>1200 or "\0" in text:
                    raise ValueError("invalid text")
                low_latency=task.get("fast",fast) is True
                key=(text,low_latency)
                if key in cache:
                    rate,audio=cache[key];cache.move_to_end(key)
                else:
                    rate,audio=generate(text,low_latency)
                    if len(text)<=20 and audio.nbytes<=2*1024*1024:
                        cache[key]=(rate,audio.copy())
                        if len(cache)>12:cache.popitem(last=False)
                sf.write(outputs / name, audio, rate)
                send("done", id=identifier)
            except Exception:
                # Do not leak input or model paths in error output; the process
                # exits to prevent stale model state after a failed synthesis.
                send("failed")
                break
if __name__=="__main__":
    try:
        main()
    except BaseException:
        send("failed")
        sys.exit(1)
