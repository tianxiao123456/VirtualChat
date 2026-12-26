"""Local GPT-SoVITS v2 inference for an explicitly user-selected profile."""
from pathlib import Path
import argparse
import os
import sys
import json
import pickle

# Force safe tensor-only deserialization even if upstream calls weights_only=False.
# This may reject nonstandard third-party checkpoints; never fall back to unsafe loading.
os.environ["TORCH_FORCE_WEIGHTS_ONLY_LOAD"] = "1"
os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["TRANSFORMERS_OFFLINE"] = "1"
os.environ["HF_DATASETS_OFFLINE"] = "1"

def audit(event, args):
    if event == "socket.connect" and len(args) > 1 and isinstance(args[1], tuple):
        raise OSError("Network access disabled for local inference")
    if event in ("socket.getaddrinfo", "socket.gethostbyname", "socket.gethostbyaddr"):
        raise OSError("Network access disabled for local inference")
sys.addaudithook(audit)

parser = argparse.ArgumentParser()
parser.add_argument("--root", type=Path, required=True)
parser.add_argument("--request", type=Path, required=True)
parser.add_argument("--output", type=Path, required=True)
args = parser.parse_args()
error_path = args.request.parent / "error-code"
def fail(code):
    error_path.write_text(code, encoding="utf8")
    raise SystemExit(1)

try:
    payload = json.loads(args.request.read_text("utf8"))
    args.request.unlink()
    profile = payload["profile"]
    text = payload["text"].strip()
    gpt_path, sovits_path, reference = [
        Path(profile[key]).resolve(strict=True)
        for key in ("gptPath", "sovitsPath", "referencePath")
    ]
    language = {"zh": "all_zh", "en": "en", "ja": "all_ja", "ko": "all_ko", "yue": "all_yue"}[profile["language"]]
    transcript = profile["transcript"].strip()
    assert text and len(text) <= 1200 and transcript and len(transcript) <= 1200
    assert gpt_path.is_file() and gpt_path.suffix.lower() == ".ckpt"
    assert sovits_path.is_file() and sovits_path.suffix.lower() == ".pth"
    assert reference.is_file() and reference.suffix.lower() == ".wav"
    root = args.root.resolve(strict=True)
    g = root / "GPT-SoVITS"
    os.chdir(g)
    sys.path[:0] = [str(g / "GPT_SoVITS"), str(g)]
    import numpy as np
    import soundfile as sf
    import yaml
    import torch
    # Standard SoVITS v2 files serialize only a simple HParams mapping.
    # This audited local class has no custom deserialization hooks.
    from utils import HParams
    torch.serialization.add_safe_globals([HParams])
    from process_ckpt import get_sovits_version_from_path_fast
    try:
        _, model_version, is_lora = get_sovits_version_from_path_fast(str(sovits_path))
    except (KeyError, ValueError):
        fail("unsupported_version")
    if model_version != "v2" or is_lora:
        fail("unsupported_version")
    try:
        ref = sf.info(reference)
        if not 3 <= ref.duration <= 10:
            fail("reference")
    except (RuntimeError, ValueError):
        fail("reference")
    from TTS_infer_pack.TTS import TTS, TTS_Config
    cfg = dict(
        device="cpu", is_half=False, version="v2",
        t2s_weights_path=str(gpt_path), vits_weights_path=str(sovits_path),
        bert_base_path=str(g / "GPT_SoVITS/pretrained_models/chinese-roberta-wwm-ext-large"),
        cnhuhbert_base_path=str(g / "GPT_SoVITS/pretrained_models/chinese-hubert-base"),
    )
    for key in ("t2s_weights_path", "vits_weights_path", "bert_base_path", "cnhuhbert_base_path"):
        if not Path(cfg[key]).exists():
            fail("missing_runtime")
    config_path = error_path.parent / "tts-config.yaml"
    config_path.write_text(yaml.safe_dump({"custom": cfg}), encoding="utf8")
    pipe = TTS(TTS_Config(str(config_path)))
    if pipe.configs.version != "v2":
        fail("unsupported_version")
    params = dict(
        text=text, text_lang=language, ref_audio_path=str(reference),
        prompt_text=transcript, prompt_lang=language,
        text_split_method="cut5" if len(text) > 100 else "cut0",
        batch_size=1, seed=1235, parallel_infer=False,
        use_cuda_graph=False, use_flash_attention=False, streaming_mode=False,
    )
    chunks = []
    rate = None
    for sr, audio in pipe.run(params):
        rate = sr
        chunks.append(audio)
    if not chunks:
        fail("output")
    audio = np.concatenate(chunks)
    if rate != 32000 or audio.ndim != 1 or not np.isfinite(audio).all() or len(audio) <= 3200:
        fail("output")
    peak = np.max(np.abs(audio.astype(np.float32)))
    if peak <= (10 if np.issubdtype(audio.dtype, np.integer) else 0.005):
        fail("output")
    sf.write(args.output, audio, rate, subtype="PCM_16")
except pickle.UnpicklingError:
    fail("unsafe_weights")
except Exception as error:
    if "Weights only load failed" in str(error) or "WeightsUnpickler" in str(error):
        fail("unsafe_weights")
    fail("inference")
