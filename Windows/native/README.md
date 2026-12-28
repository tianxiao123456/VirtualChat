# Microphone filter

The unmodified Xiph RNNoise v0.1 archive is stored as Base64 so the offline
build can verify its SHA-256 before extracting it. See RNNoise-LICENSE.txt
and RNNoise-AUTHORS.txt. Upstream source is available at
https://codeload.github.com/xiph/rnnoise/tar.gz/refs/tags/v0.1

The wrapper is the VirtualChat 16 kHz capture filter with Windows exports.
Construction is serialized by the managed driver. The paired output delays
the dry track and the filtered track by the same 340 samples.
