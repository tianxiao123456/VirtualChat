# VirtualChat for Windows · 2.6.13 preview.3

WinUI 3 桌面客户端，面向 Windows 10 2004（内部版本 19041）及以上、Windows 11 x64。以 macOS 2.6.13 的交互为参考，保留 Windows 原生菜单、系统文件选择器和独立的用户数据目录。功能与验收差异见 [Windows 清单](docs/TODO.zh-CN.md)。

## 首次使用

安装版运行 Setup.exe，按当前用户安装。便携版须将 ZIP **完整解压**，打开目录内的 `VirtualChat.Windows.exe`，保留其余运行库。两个版本均使用 `%LOCALAPPDATA%\VirtualChat\Windows`，请避免同时打开写入相同存档。退出、更新、卸载前请自行备份需要保留的资料。预览包未进行商业代码签名，请从项目发布页下载并核对 SHA-256。

- **陪聊**　设置 → 连接。可选择服务预设、填写账户和密钥、获取模型或手填 ID，点击保存。可用本机 Ollama。密钥按 Windows 当前用户、接口和账户使用 DPAPI 保护。除密钥外，会话、偏好、附件、用量和音频在用户目录中以普通文件保存。
- **上下文**　发送时提交当前人设、已填写的跨会话偏好、未压缩的最近消息、引用和所附文件。会话摘要与人设在设置中管理，点击保存生效。切换服务后建议新建会话。右键消息可复制、引用、朗读。对话选项可以改名、导出、重试和删除。Ctrl+N 新建，Ctrl+F 搜索，Ctrl+Enter 发送或生成语音。快捷键可在设置里更改。支持多选及拖放文本、PDF 和图片。PDF 限本机未加密文件、12 MiB、24 页和 256 KiB 提取文字。HEIC、WebP 等需系统支持。图片会重新编码为 JPEG，不复制原文件的元数据。
- **长期记忆**　只从陪聊正文提炼，默认需要对当前连接单独授权才能随陪聊发送。可预览、撤销授权、清除，或与 Mac 版交换版本 1 的 JSON 记忆文件。导入会撤销所有旧授权，请检查后保存。导出文件为明文，不含授权。手填偏好和个人资料单独随陪聊发送。
- **工作**　默认仅作本机笔记。勾选“发送到工作模型”进入另一份独立的在线工作归档。手动选择项目、预览并附加 UTF-8 文件。扩展页导入的 Markdown 技能只能作为附件添加，无法执行脚本。启动计算器需逐次确认。文件浏览可编辑文本，也可在消息右键菜单选择写入项目。先预览再确认写入，支持撤销本次会话中的上一次写入。
- **工具**　设置中分别开启工作或通话工具。请逐次核对操作对象与参数，以及发回模型的结果。只授权可公开给所选服务的内容。通话仅限所选窗口。工作可另用 WebView2 浏览器、Git for Windows、项目文件和插件。单文件命令与 Blender 要求已启用的 Windows Sandbox 和可信便携运行时，映射运行时目录及脚本副本，禁用沙箱网络。不支持沙箱时会拒绝执行。
- **扩展**　添加 HTTPS MCP 服务和可选的 Bearer 令牌，点击工具后确认连接，在参数框填入 JSON 对象。执行前请核对地址、工具名和参数，注意远程操作可能有实际影响。手动调用可将选择的结果附到工作草稿。服务端授权和令牌刷新需独立完成。
- **语音通话**　使用 Windows 已安装的本机听写引擎和默认麦克风。开始通话以后，听写文字自动提交给聊天接口。边接收文字边显示字幕，收到短句即排队朗读，开启双工后，播放期间仍在本地采集并检测插话。可选降噪、复核、浮动字幕。可静音、打断或用文字接管。没有可用听写包或麦克风时仍可用文字。通话中不保留永久记录。
- **朗读**　默认使用 Windows 系统语音，可直接朗读、导入文本、选择声线、控制自动播放、检索收藏和导出 WAV。可另选 Google Cloud TTS 或 Gemini TTS 并配置相应凭据，此时会向 Google 发送朗读文本，可能产生费用。耳机可降低扬声器回声。

## 独立安装本地 GPT-SoVITS v2

1. 在 Windows 上准备你信任且已验证可运行的 GPT-SoVITS v2 整合包，根目录包含 `runtime/python.exe`、`GPT_SoVITS/TTS_infer_pack` 和 `GPT_SoVITS/pretrained_models` 下的 chinese-roberta-wwm-ext-large、chinese-hubert-base。安装程序不包括第三方 Python、Torch、基础模型或参考语音。整合包与权重可能运行本机代码，务必确认来源。
2. 从 [独立声库发布页](https://github.com/tianxiao123456/VirtualChat/releases/tag/voicebank-viridis-v1) 下载原始 GPT-SoVITS e4/e6 ZIP。设置 → 声音与声库 → 校验并安装 ZIP，仅接受与仓库清单的 SHA-256 和大小一致的文件，不覆盖现有安装。也可以选“自定义”并配对可信 v2 .ckpt 和 .pth。
3. 选择根目录、3–10 秒有权使用的中文 WAV、准确台词和朗读引擎。自动模式根据当前整合包的 PyTorch CUDA 可用性选择设备。强制 NVIDIA 需要兼容的驱动、Torch 与显卡，否则报错。点击保存后先试读短句。请勿冒充真人或使用未经授权的声音。
4. 退出应用会关闭本地语音进程。声音模型与参考录音不会由客户端传给聊天服务。

使用 RVC 时，在声音设置中选择含有 rvc-env/Scripts/python.exe 或 runtime/python.exe，以及 RVC/infer/cli.py 的独立环境，再选择可信 .pth。RVC 使用系统语音作输入。请先验证运行时与模型来源。

## 构建

在安装 .NET 10.0.405 SDK、Zig 0.13.0、tar.exe 和 Inno Setup 6 的 Windows x64 交互式桌面，在本目录运行 PowerShell：

```powershell
$env:ZIG_EXE = 'C:\tools\zig\zig.exe'
.\build-windows.ps1 -Smoke -Package
.\artifacts\win-x64\VirtualChat.Windows.exe --smoke --integrations --layout-check
```

最后一行另测桌面控件、WebView2 本机测试页及三档窗口，检查 %TEMP% 下对应进程的 VirtualChat-进程号.log 是否结束于 SMOKE OK。需要 WebView2 Runtime。加 --gallery 可依次停留在主要页面。

可选参数 -SigningThumbprint 使用当前用户证书库的签名证书，需要 signtool.exe，可用 -TimestampUrl 提供 HTTPS 时间戳地址。

测试使用临时数据目录和虚拟凭据，不调用付费接口。仅构建程序可省略参数，定制编译器路径用 `-Iscc`。安装器、便携包及校验值位于 artifacts。可移植测试适用 `dotnet run --project tests/VirtualChat.Core.Smoke`。Mac 移植早期的矩阵与测试记录保留在 docs，实际状态以本版清单为准。
