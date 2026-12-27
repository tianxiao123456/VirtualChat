# VirtualChat · Android 原生起步版

此目录独立于 `mac/` 和 `Windows/`。Kotlin + Jetpack Compose，未移植或复制 C#。**目前不是完整客户端，也没有通过真机验收的 APK。**

### 现在可以从哪里开始
- 启动入口是 `MainActivity`。页面包含陪聊草稿、系统朗读和工作草稿。三个输入区域互相独立，切页或应用进入后台时将草稿保存在应用私有空间。清除应用数据会清空草稿。
- 朗读页使用 Android 自带的 TTS 接口，只选引擎声明为离线且已安装的声音；可开始、停止，并显示进度或失败。没有库时只提示，不自动下载。它**不是小松绿声库**。
- 此版本不发送对话、不保存 API key，不请求网络、麦克风、通知、无障碍或外部存储权限；不包含历史记录、模型权重或立绘。安卓 11+ 的 TTS 服务可见性声明不是麦克风权限。系统语音引擎由安装方管理。

### 构建并尝试
1. 进入本目录，而非仓库根目录。安装 JDK 17、Gradle **8.9** 及 Android SDK Platform **35** / Build Tools **34.0.0**；设置 `JAVA_HOME` 和 `ANDROID_HOME`。本起步工程没有附带 Gradle Wrapper 或 SDK。
2. 运行 `gradle :app:assembleDebug`；首次编译需从 Google Maven 等下载依赖。最低设备版本 Android 8.0（API 26），不是发布到应用商店的版本。
3. 在授权的测试设备上，运行 `adb install -r app/build/outputs/apk/debug/app-debug.apk`，然后从桌面打开 **VirtualChat**。不用连接服务商、登录账号或提供任何 Key。
4. 依次验证：分别编辑三页并来回切换、退到后台再打开/旋转后检查文本、输入中文/英文/emoji 并朗读和停止、没有离线声音时确认禁用朗读。还需测试 API 26/35、软键盘、系统深浅色和横屏。

只测不依赖 Android 的文本规则时运行 `sh tests/smoke.sh`（JDK 17+）。它直接调用界面用到的同一个 DraftPolicy，覆盖空输入、空白、中英数字、emoji 和长度边界，**不代替 SDK 编译或设备测试**。本次已通过 6 项 JVM 检查；开发机缺少 Gradle/Android SDK，未构建 APK、未验证 Compose 展示/系统语音或硬件。

### 还没做哪些功能
| 顺序 | 工作项 | 完成的判据 |
|---|---|---|
| P0 | 使用 Android 工具链构建、安装和回归 | 可重现 APK；在两档安卓版本验证上述流程及后台恢复 |
| P1 | 陪聊、模型与本地设置 | 用户明确配置服务商和模型后才发送；敏感凭证使用 Android Keystore 支持的加密存储，不进入备份、日志或 Git；实现真实流式消息、回复、历史和记忆 |
| P1 | 电话/ASR、声库与音频库 | 录音时才请求麦克风；通话前台服务、音频焦点、打断/耳机、热模型复用及取消。验证连续 3 分钟、多轮、弱网、延迟和内存；单独处理授权模型与 Google TTS |
| P2 | 工作区和插件 | 使用系统文件选择器/SAF 获取指定目录的授权，不映射桌面绝对路径；实现审批、工具和撤销授权；不以安卓无障碍替代无限制桌面控制 |
| P2 | 手机适配和视觉一致性 | 消息动作改为点击/长按，手机单栏、平板双栏；与 Mac 逐项对照设置、动效、引导、字幕、悬浮球、七种语言和无障碍，而非直接照搬窗口 |
| P3 | 发布 | 签名、备份迁移验证、安装包校验和、发布时再确认商店要求；不把调试 APK 当发布包 |

官方参考：[AGP 8.7 兼容表](https://developer.android.com/build/releases/agp-8-7-0-release-notes)、[Compose 编译器](https://developer.android.com/develop/ui/compose/compiler)、[系统 TTS](https://developer.android.com/reference/android/speech/tts/TextToSpeech)、[Storage Access Framework](https://developer.android.com/training/data-storage/shared/documents-files)、[前台服务类型](https://developer.android.com/develop/background-work/services/fgs/service-types)。
