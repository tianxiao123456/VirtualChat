# Optional local voice runtime (public source edition)

No voice weights, reference audio, transcripts, private installation archives, Python binary runtime, or private archive checksum manifest are distributed.

Text chat works without any speech model. For speech synthesis, install an authorized GPT-SoVITS v2 runtime and dependencies in the application-defined local directory `~/VirtualChatVoice`, and configure compatible weights/reference audio that you are authorized to use. The Custom Voice panel accepts a GPT checkpoint, SoVITS weights and a short reference recording. See the official GPT-SoVITS project (https://github.com/RVC-Boss/GPT-SoVITS) for its current setup and licensing. Do not use anyone else's identity or voice without permission.

The source installer is retained for developers who prepare their own trusted offline kits and checksum manifest; the public package deliberately has no manifest and refuses to run the archive installer until one has been supplied. No private e4/e6 model is available in this repository. Do not redistribute models, audio, runtime, or system dependencies without verifying their respective licenses.
