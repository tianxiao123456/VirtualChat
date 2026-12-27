# 小松绿 / Viridis voicebank

本仓库所有者明确授权将训练完成的成品权重公开发布。本包为非官方同人模型资产，不代表角色本人或所属机构的官方产品；公开发布不等同于授予其他权利，使用者应尊重声音、角色与相关权利人的许可。禁止冒充真人、误导他人或用于未经许可的内容。

## 下载

- [GPT-SoVITS v2 e4 / e6 权重](https://github.com/tianxiao123456/VirtualChat/releases/download/voicebank-viridis-v1/Viridis_GPT_SoVITS_v2_weights_e4_e6.zip)
- [RVC v2 e5 / e15 权重与推理索引](https://github.com/tianxiao123456/VirtualChat/releases/download/voicebank-viridis-v1/Viridis_RVC_v2_weights_e5_e15.zip)
- [校验清单](manifest.json) / [SHA256SUMS.txt](SHA256SUMS.txt)

大文件由 [独立声库 Release](https://github.com/tianxiao123456/VirtualChat/releases/tag/voicebank-viridis-v1) 分发。此目录只保留文档和校验信息，不是完整推理环境，不会改变 VirtualChat 应用版本。

## 使用说明

- GPT-SoVITS v2：选择同版本的一对 GPT checkpoint 和 SoVITS 权重（e4 或 e6）；导入到相应 GPT-SoVITS v2 推理环境或 VirtualChat 支持的自定义声库界面。用户需另外提供有权使用的短参考 WAV、对应文字，以及所需基础模型和运行依赖。参考/训练音频、文字和基础资产不在公开包中。
- RVC v2：选择 e5 或 e15 权重，并在兼容的 RVC v2 本地推理环境中选用附带的索引；RVC 是语音转换而非独立文本转语音，需要另行提供有权使用的输入语音（如系统 TTS）。
- 下载完成先校验 SHA-256，再解压到自己的模型目录。不要通过不可信权重运行任意反序列化代码。VirtualChat Windows/Linux/Android 适配仍在开发中，尚未验证这些系统可以直接推理声库；macOS 可使用已适配的本地推理工作流。
