# 自定义语音（GPT-SoVITS v2）
- 先安装应用支持的本地 Apple Silicon GPT-SoVITS v2 运行环境。
- 选择来自本人或明确授权的标准 GPT-SoVITS **v2** 配套推理权重：GPT `.ckpt`、SoVITS `.pth`，以及清晰的 3–10 秒 WAV 语音。准确填写参考音频台词，选择参考音频及待朗读文字的共同语言。
- 本模块支持中文（zh）、英语（en）、日语（ja）、韩语（ko）、粤语（yue）；当前实机只验证了中文。其它语言需要相应本地语言依赖。
- 无需训练，已有两套VirtualChat 伙伴声库不可覆盖；自定义模型路径仅在本机使用，文件移动后需要重新选择。
- 支持可读的标准 v2 完整权重，不支持 RVC、v1/v3/v4/v2Pro、LoRA 或训练中间检查点。
- 使用强制 PyTorch weights-only 加载，仅允许运行时内置的标准 HParams 配置容器；不要打开来源不明的模型。无法保证所有权重都兼容。
- 模型推理不使用网络；文本不传到语音服务。AI 陪聊文本仍由用户自行设置的 API 处理。
- 合成输出在 `~/VirtualChatVoice/outputs`，临时文本请求和生成配置完成后清除。
- 测试：从工程目录执行 `Tests/CustomVoice/run.sh`（有已授权 e4 声库时，测试真实生成并验证 32 kHz 单声道输出）；加 `--validate-only` 可仅验证配置与取消。
