"""Local GPT-SoVITS v2 worker. The selected distribution supplies Python and model dependencies."""
import json
import os
from pathlib import Path
import sys
import tempfile

protocol = sys.stdout
sys.stdout = sys.stderr
sys.path[:0] = [str(Path.cwd() / "GPT_SoVITS"), os.getcwd()]


def main():
    import numpy as np
    import soundfile as sf
    import torch
    import yaml
    from TTS_infer_pack.TTS import TTS, TTS_Config

    torch.set_num_threads(max(1, min(6, (os.cpu_count() or 2) - 1)))
    pipeline = None
    with tempfile.TemporaryDirectory() as temp:
        for line in sys.stdin.buffer:
            req = json.loads(line)
            if pipeline is None:
                cuda = req["device"] != 1 and torch.cuda.is_available()
                if req["device"] == 2 and not cuda:
                    raise RuntimeError("CUDA unavailable")
                cfg = dict(version="v2", device="cuda" if cuda else "cpu", is_half=cuda,
                           t2s_weights_path=req["gpt"], vits_weights_path=req["sovits"],
                           bert_base_path="GPT_SoVITS/pretrained_models/chinese-roberta-wwm-ext-large",
                           cnhuhbert_base_path="GPT_SoVITS/pretrained_models/chinese-hubert-base")
                for field, path in cfg.items():
                    if field.endswith("_path") and not Path(path).exists():
                        raise FileNotFoundError(field)
                config = Path(temp) / "tts.yaml"
                config.write_text(yaml.safe_dump({"custom": cfg}), encoding="utf-8")
                pipeline = TTS(TTS_Config(str(config)))
            if not 3 <= sf.info(req["reference"]).duration <= 10:
                raise ValueError("Reference must be 3-10 seconds")
            samples = []
            for part in req["parts"]:
                params = dict(text=part, text_lang="auto", ref_audio_path=req["reference"],
                              prompt_text=req["prompt"], prompt_lang="all_zh", seed=1235,
                              text_split_method="cut5" if len(part) > 100 else "cut0",
                              batch_size=1, parallel_infer=False, streaming_mode=False,
                              use_cuda_graph=False, use_flash_attention=False)
                for rate, audio in pipeline.run(params):
                    samples.append(audio)
            audio = np.concatenate(samples)
            if not np.isfinite(audio).all() or not np.any(audio):
                raise ValueError("No speech generated")
            sf.write(req["output"], audio, rate, format="WAV", subtype="PCM_16")
            print("OK " + cfg["device"], file=protocol, flush=True)


if __name__ == "__main__":
    main()
