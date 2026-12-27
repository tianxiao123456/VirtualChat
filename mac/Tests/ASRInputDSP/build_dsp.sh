#!/bin/zsh
set -eu
cd "$(dirname "$0")"
echo '488f6d6eb5f021f18e14fd194150b264bd1798b24f3ac8d54a778ab95aebff61  rnnoise-0.1-codeload.tar.gz' | shasum -a 256 -c
[[ -d rnnoise-0.1 ]] || tar xzf rnnoise-0.1-codeload.tar.gz
mkdir -p Resources/call-input-dsp
dst=Resources/call-input-dsp/libvc_input_dsp.dylib
xcrun clang -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 -O2 -fvisibility=hidden -dynamiclib -I rnnoise-0.1/include -I rnnoise-0.1/src Native/call_input_dsp.c rnnoise-0.1/src/{denoise,rnn,rnn_data,pitch,kiss_fft,celt_lpc}.c -install_name @rpath/libvc_input_dsp.dylib -o "$dst"
/usr/bin/codesign --force --sign - "$dst"
/usr/bin/codesign --verify --strict "$dst"
cp rnnoise-0.1/COPYING Resources/call-input-dsp/RNNoise-LICENSE.txt
cp rnnoise-0.1/AUTHORS Resources/call-input-dsp/RNNoise-AUTHORS.txt
lipo -info "$dst"
otool -L "$dst"
