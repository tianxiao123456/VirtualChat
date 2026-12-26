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
    args = parser.parse_args()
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
    from TTS_infer_pack.TTS import TTS, TTS_Config
    files = list((gpt / "SoVITS_weights_v2").glob(f"virtualchat_e{args.epoch}_s*.pth"))
    if len(files) != 1:
        raise RuntimeError("model unavailable")
    ref = "virtualchat_0012.wav"
    refs = json.loads((gpt / "references/references.json").read_text("utf-8"))
    cfg = dict(device="cpu", is_half=False, version="v2",
        t2s_weights_path=str(gpt / f"GPT_weights_v2/virtualchat-e{args.epoch}.ckpt"),
        vits_weights_path=str(files[0]),
        bert_base_path=str(gpt / "GPT_SoVITS/pretrained_models/chinese-roberta-wwm-ext-large"),
        cnhuhbert_base_path=str(gpt / "GPT_SoVITS/pretrained_models/chinese-hubert-base"))
    if not all(Path(cfg[k]).exists() for k in ("t2s_weights_path", "vits_weights_path", "bert_base_path", "cnhuhbert_base_path")):
        raise RuntimeError("model unavailable")
    # TTS_Config may rewrite YAML; isolate from the installed voice settings.
    with tempfile.TemporaryDirectory(prefix="virtualchat-call-config-") as scratch:
        path = Path(scratch) / "config.yaml"
        path.write_text(yaml.safe_dump({"custom": cfg}), encoding="utf-8")
        model = TTS(TTS_Config(str(path)))
        def generate(text):
            params = dict(text=text, text_lang="all_zh", ref_audio_path=str(gpt / "references" / ref),
                prompt_text=refs[ref], prompt_lang="all_zh",
                text_split_method="cut5" if len(text)>100 else "cut0",
                batch_size=1, seed=1235, parallel_infer=False,
                use_cuda_graph=False, use_flash_attention=False, streaming_mode=False)
            chunks=[]; rate=None
            for sr, chunk in model.run(params):
                rate=sr; chunks.append(chunk)
            if not chunks:
                raise RuntimeError("no audio")
            audio=np.concatenate(chunks)
            if rate != 32000 or audio.ndim != 1 or len(audio)<=3200 or not np.isfinite(audio).all() or np.max(np.abs(audio.astype("float32")))<=10:
                raise RuntimeError("invalid audio")
            return rate, audio
        # Prime the reference/prompt cache and CPU kernels during listening.
        generate("你好。")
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
                if not re.fullmatch(r"[0-9a-fA-F-]{36}",identifier) or not re.fullmatch(r"VirtualChat 伙伴-e[46]-[0-9A-Fa-f-]{36}\.wav",name):
                    raise ValueError("invalid job")
                if not text or len(text)>1200 or "\0" in text:
                    raise ValueError("invalid text")
                rate, audio=generate(text)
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
