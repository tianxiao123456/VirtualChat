# VirtualChat for Windows · 2.6.13 preview.2

WinUI 3 桌面客户端，面向 Windows 10 2004（内部版本 19041）及以上、Windows 11 x64。以 macOS 2.6.13 的交互为参考，保留 Windows 原生菜单、系统文件选择器和独立的用户数据目录。功能与验收差异见 [Windows 清单](docs/TODO.zh-CN.md)。

## 首次使用

安装版运行 Setup.exe，按当前用户安装。便携版须将 ZIP **完整解压**，打开目录内的 `VirtualChat.Windows.exe`，保留其余运行库。两个版本均使用 `%LOCALAPPDATA%\VirtualChat\Windows`，请避免同时打开写入相同存档。退出、更新、卸载前请自行备份需要保留的资料。预览包未进行商业代码签名，请从项目发布页下载并核对 SHA-256。

- **陪聊**　设置 → 连接。可选择服务预设、填写账户和密钥、获取模型或手填 ID，点击保存。可用本机 Ollama。密钥按 Windows 当前用户、接口和账户使用 DPAPI 保护。除密钥外，会话、偏好、附件、用量和音频在用户目录中以普通文件保存。
- **上下文**　发送时提交当前人设、已填写的跨会话偏好、未压缩的最近消息、引用和所附文件。会话摘要与人设在设置中管理，点击保存生效。切换服务后建议新建会话。右键消息可复制、引用、朗读。对话选项可以改名、导出、重试和删除。Ctrl+N 新建，Ctrl+F 搜索，Ctrl+Enter 发送或生成语音。快捷键可在设置里更改。支持多选及拖放文本和 JPEG、PNG、BMP 图片。图片会重新编码为 JPEG，不复制原文件的元数据。
- **工作**　默认仅作本机笔记。勾选“发送到工作模型”进入另一份独立的在线工作归档。手动选择项目、预览并附加 UTF-8 文件。扩展页导入的 Markdown 技能只能作为附件添加，无法执行脚本。启动计算器需逐次确认。文件浏览可编辑文本，也可在消息右键菜单选择写入项目。先预览再确认写入，支持撤销本次会话中的上一次写入。
- **扩展**　添加 HTTPS MCP 服务和可选的 Bearer 令牌，点击工具后确认连接，在参数框填入 JSON 对象。执行前请核对地址、工具名和参数，注意远程操作可能有实际影响。只会把选择的返回文本附到工作草稿。服务端授权和令牌刷新需独立完成。
- **语音通话**　使用 Windows 已安装的本机听写引擎和默认麦克风。开始通话以后，听写文字自动提交给聊天接口。边接收文字边显示字幕，收到短句即排队朗读，播放完继续听。可静音、打断或用文字接管。没有可用听写包或麦克风时仍可用文字。通话中不保留永久记录。
- **朗读**　默认使用 Windows 系统语音，可直接朗读、导入文本、选择声线、控制自动播放、检索收藏和导出 WAV。可另选 Google Cloud TTS 并配置其独立密钥，此时会向 Google 发送朗读文本，可能产生费用。耳机可降低扬声器回声。

## 独立安装本地 GPT-SoVITS v2

1. 在 Windows 上准备你信任且已验证可运行的 GPT-SoVITS v2 整合包，根目录包含 `runtime/python.exe`、`GPT_SoVITS/TTS_infer_pack` 和 `GPT_SoVITS/pretrained_models` 下的 chinese-roberta-wwm-ext-large、chinese-hubert-base。安装程序不包括第三方 Python、Torch、基础模型或参考语音。整合包与权重可能运行本机代码，务必确认来源。
2. 从 [独立声库发布页](https://github.com/tianxiao123456/VirtualChat/releases/tag/voicebank-viridis-v1) 下载原始 GPT-SoVITS e4/e6 ZIP。设置 → 声音与声库 → 校验并安装 ZIP，仅接受与仓库清单的 SHA-256 和大小一致的文件，不覆盖现有安装。也可以选“自定义”并配对可信 v2 .ckpt 和 .pth。
3. 选择根目录、3–10 秒有权使用的中文 WAV、准确台词和朗读引擎。自动模式根据当前整合包的 PyTorch CUDA 可用性选择设备。强制 NVIDIA 需要兼容的驱动、Torch 与显卡，否则报错。点击保存后先试读短句。请勿冒充真人或使用未经授权的声音。
4. 退出应用会关闭本地语音进程。声音模型与参考录音不会由客户端传给聊天服务。

## 构建

在安装 .NET 10.0.405 SDK 和 Inno Setup 6 的 Windows x64 交互式桌面，在本目录运行 PowerShell：

```powershell
.\build-windows.ps1 -Smoke -Package
```

测试使用临时数据目录和虚拟凭据，不调用付费接口。仅构建程序可省略参数，定制编译器路径用 `-Iscc`。安装器、便携包及校验值位于 artifacts。可移植测试适用 `dotnet run --project tests/VirtualChat.Core.Smoke`。Mac 移植早期的矩阵与测试记录保留在 docs，实际状态以本版清单为准。
