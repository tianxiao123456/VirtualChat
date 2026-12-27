#!/usr/bin/env python3
"""Session-local, stdio-only GPT-SoVITS worker; no HTTP server or network inference."""
import argparse
import json
import os
import re
import sys
import tempfile
from pathlib import Path
# Do not mutate signed app Resources by generating bytecode on first import.
sys.dont_write_bytecode = True
from cooperative_cancel import Control, RenderCancelled, install_checkpoints
from contextlib import closing

# Upstream libraries print input text. Only protocol messages may leave stdout.
_protocol = os.fdopen(os.dup(sys.stdout.fileno()), "w", encoding="utf-8", buffering=1)
with open(os.devnull, "w") as sink:
    os.dup2(sink.fileno(), sys.stdout.fileno())
    os.dup2(sink.fileno(), sys.stderr.fileno())

def send(event, **values):
    print(json.dumps({"event": event, **values}, ensure_ascii=False), file=_protocol, flush=True)

# Stage identifiers contain no text, paths, traceback, or model parameters.
_stage = "dependency"
def failure_code(error, fallback):
    if isinstance(error, LookupError) and any(x in str(error).lower() for x in ("averaged_perceptron", "cmudict", "nltk_data")):
        return "language_data"
    if isinstance(error, ImportError):
        return "dependency"
    if isinstance(error, PermissionError):
        return "filesystem"
    if isinstance(error, MemoryError) or "out of memory" in str(error).lower():
        return "memory"
    return fallback

def output_path(outputs, name):
    hidden = re.fullmatch(r"\.virtualchat-duplex-[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\.wav", name) is not None
    ordinary = re.fullmatch(r"(?:VirtualChat 伙伴-e[46]|custom-voice)-[0-9A-Fa-f-]{36}\.wav", name) is not None
    if not ordinary and not hidden:
        raise ValueError("invalid output name")
    out = outputs / name
    if hidden and (outputs.is_symlink() or out.is_symlink() or out.exists()):
        raise PermissionError("unsafe private output")
    return out, hidden

def main():
    global _stage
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
    fast=os.environ.get("VIRTUALCHAT_LOW_LATENCY")=="1"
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
    _stage = "model"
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
        control = Control()
        cooperative = install_checkpoints(gpt, model, control.check)
        _stage = "warmup"
        # This worker is CPU-only. Tensor refcounts free the normal temporaries;
        # generation-0 GC each response and full cycle collection every eighth
        # response avoids repeated expensive walks of the resident model graph.
        # Identical PCM SHA-256 was checked on 8 fixed Chinese/mixed clauses.
        import gc
        collect_count = 0
        def collect_cpu():
            nonlocal collect_count
            collect_count += 1
            gc.collect() if collect_count % 8 == 0 else gc.collect(0)
        model.empty_cache = collect_cpu
        def generate(text,low_latency=fast):
            params = dict(text=text, text_lang=language, ref_audio_path=reference_path,
                prompt_text=transcript, prompt_lang=language,
                text_split_method="cut5" if len(text)>100 else "cut0",
                batch_size=1, seed=1235, parallel_infer=low_latency,
                use_cuda_graph=False, use_flash_attention=False, streaming_mode=False)
            chunks=[]; rate=None
            control.check()
            with torch.inference_mode() if low_latency else torch.no_grad():
                # Explicit generator close also runs upstream cleanup if a
                # cancellation arrives just after it yields a full fragment.
                with closing(model.run(params)) as result:
                    for sr, chunk in result:
                        control.check()
                        rate=sr; chunks.append(chunk)
            control.check()
            if not chunks:
                raise RuntimeError("no audio")
            audio=np.concatenate(chunks)
            if rate != 32000 or audio.ndim != 1 or len(audio)<=3200 or not np.isfinite(audio).all() or np.max(np.abs(audio.astype("float32")))<=10:
                raise RuntimeError("invalid audio")
            return rate, audio
        # Prime the reference/prompt cache and CPU kernels during listening.
        warm_text={"all_zh":"你好。","en":"Hello.","all_ja":"こんにちは。","all_ko":"안녕하세요.","all_yue":"你好。"}[language]
        warm_rate,warm_audio=generate(warm_text)
        # GPT-SoVITS loads English POS/G2P only on the first mixed clause.
        # Move that setup to the connection warmup, not the first answer.
        # A custom runtime lacking optional language assets may still use its
        # native language; any mixed render then reports language_data.
        try:
            from text.english import g2p as warm_english
            warm_english("Hello AI.")
        except (ImportError, LookupError, OSError):
            pass
        from collections import OrderedDict
        # Keep the exact waveform just computed during warmup instead of
        # regenerating the same phrase. Model, seed, quality and speed are unchanged.
        cache=OrderedDict([((warm_text,fast),(warm_rate,warm_audio.copy()))])
        control.start()
        send("ready", cancelMode="cooperative" if cooperative else "drain",
             capabilities=["cancel_v1"] if cooperative else ["cancel_drain_v1"])
        _stage = "render"
        while True:
            task=control.take()
            if task is None:
                break
            identifier=task["id"]
            out=None
            owned=False
            try:
                control.check()
                text=task["text"].strip()
                name=task["filename"]
                out, hidden = output_path(outputs, name)
                if not text or len(text)>1200 or "\0" in text:
                    raise ValueError("invalid text")
                low_latency=task.get("fast",fast) is True
                key=(text,low_latency)
                hit=key in cache
                if hit:
                    rate,audio=cache[key]
                else:
                    rate,audio=generate(text,low_latency)
                control.check()
                # Exclusive create for both private and ordinary UUID names.
                # Cancellation cleanup can never remove a pre-existing file.
                with out.open("xb") as staged:
                    owned=True
                    sf.write(staged, audio, rate, format="WAV")
                def publish():
                    if hit:
                        cache.move_to_end(key)
                    elif len(text)<=20 and audio.nbytes<=2*1024*1024:
                        cache[key]=(rate,audio.copy())
                        if len(cache)>12:cache.popitem(last=False)
                    send("done", id=identifier)
                control.commit(identifier, publish)
            except RenderCancelled:
                if owned:
                    out.unlink(missing_ok=True)
                control.finish_cancelled(identifier, lambda: send("cancelled", id=identifier))
            except Exception as error:
                if owned:
                    out.unlink(missing_ok=True)
                send("failed", id=identifier, code=failure_code(error, "render"))
                return 1
            finally:
                # No cancelled waveform or stale partial buffer held by the
                # worker's next request; completed short cache stays bounded.
                audio=None
if __name__=="__main__":
    try:
        sys.exit(main() or 0)
    except SystemExit:
        raise
    except BaseException as error:
        send("failed", code=failure_code(error, _stage))
        sys.exit(1)
