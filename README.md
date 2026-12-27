# VirtualChat

独立跨平台应用项目。原始 macOS 版为当前功能与视觉交互基准，其他平台处于开发预览阶段。

- [mac/](mac/) — 原版 macOS SwiftUI/AppKit。
- [Windows/](Windows/) — C# / WinUI 3 原生移植，已通过 35 项可移植核心测试，Windows 实机编译尚未验证。[剩余开发清单](Windows/docs/TODO.zh-CN.md)
- [Linux/](Linux/) — C# / GTK 3 原生开发预览，逐字复用可移植核心，Linux 已编译 / 核心测试与本地归档 smoke 通过；图形交互及完整功能未验收。
- [Android/](Android/) — Kotlin / Jetpack Compose 原生起步工程，独立于 C#；JVM 文本规则测试通过，Android SDK 编译及设备测试待完成。
- [Voicebanks/](Voicebanks/) — 独立已授权公开的声库成品版本、校验和及安装说明；大文件单独通过 GitHub Releases 发布。

Windows、Linux 与 Android 不宣称达到 macOS 版功能或动画等价，不包含未经授权的用户私人资产、聊天记录或密钥。各平台完成状态、构建条件和待办清单见对应 README。
