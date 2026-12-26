#!/bin/zsh
# Install exclusively from locally provided, exactly pinned archives. No sudo/downloads.
set -euo pipefail
umask 077
if [[ $# != 2 ]]; then print -u2 '用法: install.sh 包文件夹 安装目录'; exit 2; fi
folder="${1:A}"
dest="${2:A}"
resources="${0:A:h}"
fail() { print -u2 -- "$*"; exit 1; }
# Public source edition has no proprietary model package or digest manifest.
[[ -s "$resources/package.sha256" ]] || fail '此公开源码未包含声库安装包或对应校验清单。文字聊天无需声库；请使用自己有授权的自定义模型与运行时。'
[[ "$(uname -m)" == arm64 ]] || fail '此离线声库适用于 Apple Silicon Mac（M 系列）。Intel Mac 仍可使用文字聊天。'
[[ -d "$folder" ]] || fail '无法读取安装包文件夹。'
[[ -d "${dest:h}" ]] || fail '安装位置的父文件夹不存在。'
[[ ! -e "$dest" && ! -L "$dest" ]] || fail '安装目录已存在，为防止覆盖文件，未写入。请先备份并移走旧的不完整声库后再安装。'
typeset -a common parts
common=(VirtualChat_Pinned_Source.zip VirtualChat_GPT_SoVITS_v2_e4_e6.zip VirtualChat_Mac_ARM64_Runtime.zip)
parts=(VirtualChat_GPT_BaseAssets.zip.part01 VirtualChat_GPT_BaseAssets.zip.part02 VirtualChat_GPT_BaseAssets.zip.part03 VirtualChat_GPT_BaseAssets.zip.part04)
for f in "${common[@]}"; do
  [[ -f "$folder/$f" && ! -L "$folder/$f" ]] || fail "缺失安装文件或不是正常 ZIP：$f"
done
if [[ -f "$folder/VirtualChat_GPT_BaseAssets.zip" && ! -L "$folder/VirtualChat_GPT_BaseAssets.zip" ]]; then
  complete=1
else
  complete=0
  for part in "${parts[@]}"; do
    [[ -f "$folder/$part" && ! -L "$folder/$part" ]] || fail "缺少基础资产分卷：$part"
  done
fi
free_kb="$(/bin/df -Pk "${dest:h}" | /usr/bin/awk 'NR==2 {print $4}')"
[[ "$free_kb" == <-> && "$free_kb" -ge 8388608 ]] || fail '请先确认至少有 8 GiB 可用空间。'
work="$(/usr/bin/mktemp -d "${dest:h}/.VirtualChatVoice-install.XXXXXX")"
stage="$work/root"
archives="$work/archives"
cleanup() { if [[ -n "${work:-}" && -d "$work" ]]; then /bin/rm -rf -- "$work"; fi; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$stage" "$archives"
# Copy before validation so the original folder cannot replace files between digest and extraction.
# APFS clone when supported; ordinary copy for another volume.
for f in "${common[@]}"; do
  /bin/cp -c "$folder/$f" "$archives/$f" 2>/dev/null || /bin/cp "$folder/$f" "$archives/$f"
done
if (( complete )); then
  /bin/cp -c "$folder/VirtualChat_GPT_BaseAssets.zip" "$archives/VirtualChat_GPT_BaseAssets.zip" 2>/dev/null || /bin/cp "$folder/VirtualChat_GPT_BaseAssets.zip" "$archives/VirtualChat_GPT_BaseAssets.zip"
else
  print '正在自动拼接四段基础模型资产…'
  for part in "${parts[@]}"; do
    /bin/cat "$folder/$part"
  done > "$archives/VirtualChat_GPT_BaseAssets.zip"
fi
print '正在校验 4 个安装包（SHA256）…'
(cd "$archives"; /usr/bin/shasum -a 256 -c "$resources/package.sha256") || fail '安装包校验失败，请重新获取缺失或损坏文件。'
# CRC/decompression checks provide a second integrity test; all archives are pinned above.
for f in VirtualChat_Pinned_Source.zip VirtualChat_GPT_BaseAssets.zip VirtualChat_GPT_SoVITS_v2_e4_e6.zip VirtualChat_Mac_ARM64_Runtime.zip; do
  /usr/bin/unzip -tq "$archives/$f" >/dev/null || fail "ZIP CRC 校验失败：$f"
done
print '正在解压本地声库与便携 Python…'
# Exact digest pinning above means these have the same known-safe member paths as the original.
# Runtime produced by make_offline_runtime.py; it contains regular files only.
# The preexisting source/model archives were verified for traversal/symlinks during creation.
/usr/bin/ditto -x -k "$archives/VirtualChat_Pinned_Source.zip" "$stage"
/usr/bin/ditto -x -k "$archives/VirtualChat_GPT_BaseAssets.zip" "$stage/GPT-SoVITS"
/usr/bin/ditto -x -k "$archives/VirtualChat_GPT_SoVITS_v2_e4_e6.zip" "$stage/GPT-SoVITS"
/usr/bin/ditto -x -k "$archives/VirtualChat_Mac_ARM64_Runtime.zip" "$stage"
# macOS-specific patch from the tested runtime.
cp "$resources/portable_runtime.py" "$stage/GPT-SoVITS/tools/portable_runtime.py"
cp "$resources/voice_tts.py" "$stage/voice_tts.py"
cp "$resources/gpt-mac-arm64-python312-lock.txt" "$stage/"
mkdir -p "$stage"/{cache,temp,config,outputs}
chmod +x "$stage/gpt-env/bin/python" "$stage/python-local/bin/python3.12" "$stage/bin/ffmpeg" "$stage/bin/ffprobe"
# All runtime scratch/cache files remain in staging. No model or asset download.
export PATH="$stage/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export LANG=en_US.UTF-8 PYTHONUTF8=1 PYTHONIOENCODING=utf-8
export PYTHONPATH="$stage/GPT-SoVITS/GPT_SoVITS:$stage/GPT-SoVITS" version=v2
export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1
export HF_HOME="$stage/cache/huggingface" TORCH_HOME="$stage/cache/torch"
export NUMBA_CACHE_DIR="$stage/cache/numba" MPLCONFIGDIR="$stage/cache/matplotlib" TMPDIR="$stage/temp"
export OMP_NUM_THREADS=4 MKL_NUM_THREADS=4 OPENBLAS_NUM_THREADS=4
print '正在验证 Python 与本地声库（合成一次简短测试语音）…'
"$stage/gpt-env/bin/python" -c 'import sys,torch,torchaudio,numpy,soundfile; print(sys.version.split()[0],torch.__version__,flush=True)'
"$stage/gpt-env/bin/python" "$stage/voice_tts.py" --epoch 4 --text '你好，声库安装成功。' --output "$stage/temp/install-test.wav" > "$stage/temp/install-test.log" 2>&1 || {
    tail -10 "$stage/temp/install-test.log" >&2; fail '本地推理验收失败，未修改现有目录。'
}
"$stage/gpt-env/bin/python" -c 'import soundfile as s,numpy as n,sys; y,r=s.read(sys.argv[1]); assert r==32000 and y.ndim==1 and len(y)>3200 and n.isfinite(y).all() and n.max(n.abs(y))>0.005; print("32kHz 本地语音测试通过")' "$stage/temp/install-test.wav"
# Stage-specific generated machine paths must not be committed as actual model configuration.
rm -f "$stage/config/cpu-gpt-e4.yaml" "$stage/temp/install-test.wav" "$stage/temp/install-test.log"
[[ ! -e "$dest" && ! -L "$dest" ]] || fail '安装位置在执行期间已被创建，未覆盖。'
# Darwin's RENAME_EXCL prevents a race from overwriting or nesting into another directory.
"$stage/gpt-env/bin/python" -c 'import ctypes,os,sys; c=ctypes.CDLL(None,use_errno=True); f=c.renamex_np; f.argtypes=[ctypes.c_char_p,ctypes.c_char_p,ctypes.c_uint]; f.restype=ctypes.c_int; result=f(os.fsencode(sys.argv[1]),os.fsencode(sys.argv[2]),4); err=ctypes.get_errno(); assert result==0, os.strerror(err)' "$stage" "$dest" || fail '安装目录冲突；未覆盖现有文件。'
[[ ! -d "$stage" && -x "$dest/gpt-env/bin/python" ]] || fail '安装目录冲突；未覆盖现有文件。'
print '本地声库已安装。'
