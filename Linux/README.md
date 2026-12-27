# VirtualChat · Linux 开发预览

这是 Linux 源码，不是从 Windows 提取的可执行文件，也不是完整移植。对照基线：macOS 2.6.11 build 38；便携 C# 基线：Windows `c3c23c9`。

**现在就能做的事：** 在 GTK 3 窗口里新建会话、输入并保存本地记录、切换会话；退出后再次运行可恢复记录。不会调用外部模型，不会索取密钥，不会伪装 AI 回复。正常窗口使用 `$XDG_DATA_HOME/virtualchat-linux/sessions.json`（缺省使用 `~/.local/share`）。当前仅支持单实例编辑归档，不要同时开两个进程编辑。归档不是加密备份。

## 输入与设置

陪聊和工作区共用两行输入栏。点击「＋」添加 UTF-8 文本，点击附件标签依次移除，点击圆环预览上下文统计。箭头仅保存到本机。会话切换时草稿相互独立，未保存的草稿在应用关闭时丢弃。工作记录另存到同一目录的 `work-notes-v1.json`，不执行任务。模型、长期记忆和语音输入尚不可用。

右上角「设置」支持搜索显示和输入选项。换行、角色标注和回车保存的偏好在本次运行期间生效。

## 启动

需要 Linux、匹配 `global.json` 的 .NET 10 SDK（10.0.405 或同特性带更高补丁）。图形入口另需 GTK 3 运行库和 Wayland/X11 图形会话。没有第三方 NuGet 包，无需 WinUI/Windows SDK。

```sh
cd Linux
dotnet run --project src/VirtualChat.Linux
```

不支持的参数会返回错误。没有图形会话时不会创建用户归档。以下离线检查只用临时的合成数据，不会接触现有会话、麦克风、账号或密钥：

```sh
sh check-shared.sh                           # 源码一致性，需 Python 3 和相邻的 Windows/
dotnet run --project tests/VirtualChat.Core.Smoke
dotnet run --project src/VirtualChat.Linux -- --smoke
# 有桌面会话时直接执行；无桌面时用 xvfb-run -a 包住整条命令
dotnet run --project src/VirtualChat.Linux -- --gui-smoke
```

最后一项通过真正 GTK 窗口与控件的信号验证设置筛选、跨模式草稿隔离、上下文预览、输入保存、切回并重读归档。该自动化检查不代表人耳通话、桌面观感或无障碍验收。

## 本次实际测试范围

- Debian 13 x86_64、微软 .NET SDK 10.0.405：原样复用的便携用例 **30/30 通过**；含网络协议的测试使用本地测试输入，没有发送真实 API 请求。
- Linux GTK 桌面项目编译通过；同一应用入口的 `--smoke` 已用合成记录验证保存、关闭文件及重新读取归档。
- 无显示服务的普通启动已验证：GTK 返回明确提示和退出码 2，未创建用户数据。
- 未通过验收的项目：云机未配 Xvfb，现有 Xorg 不能创建本地显示套接字，故**未实测显示后的 GTK 按钮操作、Wayland/X11 真机观感或可访问性**。未测试真实语音通话、实时 API 或安装包，不应作为已完成的发行版。

## 复用边界

`src/VirtualChat.Core`、`tests/VirtualChat.Core.Smoke`、`global.json` 和 `Directory.Build.props` 直接复用 Windows 便携版本，Linux 文件夹可以单独构建。同步时两个平台对应文件应逐字一致，提交前运行 `sh check-shared.sh`。已复用会话模型、附件/引用校验、会话级摘要与归档、API 策略及流解析、通话阶段计时；不是所有核心能力都已接到 Linux UI。WinUI 3、DPAPI、WASAPI、原 Mac 二进制及私人声库均未复制。

## 交付前待办（目前均未完成）

| 优先级 | 功能 | Linux 验收标准 |
|---|---|---|
| P0 | 真实陪聊和凭据 | 用户主动添加多服务商、多模型和推理强度；流式发送、取消、错误/超时、来源隔离、可选本机 Secret Service；不得把密钥写入会话或诊断。接通草稿、附件、引用、重生成、长期记忆进出，工作人格独立。 |
| P0 | 语音/通话 | 接入 PipeWire（含 PulseAudio 兼容路由）、真实采集与播放、路由变化恢复。接本地双语 ASR/VAD、授权 TTS/RVC、系统/Google 回退、流式断句、打断、文字通话、保持和悬浮球。测实际三分钟多轮不中断，分别报告冷/热和说完至首音延迟，不以 mock 为达标。 |
| P0 | 工作模式 | 构建默认/自选工作区、沙箱内读写/运行、显式审批与资源限制；在 Linux 实机验证 portal/隔离 runner，验证拒绝、撤销、目录越界及取消。不得以未沙箱化的 shell/桌面控制冒充功能，缺失安全后端时保持禁用。 |
| P1 | 界面等价 | 对照现有 Mac 布局，迁移所有导航、会话按钮悬停、响应式侧栏、输入/状态行、上下文圆环、通话字幕/悬浮球形变、首次引导视差、昼夜配色。逐项核对贝塞尔曲线/时长/锚点、缩放、键盘操作、减弱动态和七种语言；原版动画尚未移植。 |
| P1 | 其余功能 | 音频库、声库搜索/安装/切换、TTS 导出；右侧文件/隔离浏览器、编辑器、Blender、Git、MCP/技能、可选且受控的 Computer Use；系统通知、休眠、工作区权限和快捷键。逐功能真实操作，不把空页面算完成。 |
| P2 | 发行 | x64/arm64、Wayland/X11、缩放和音频实机，桌面和无头回归；安装/升级/回滚、数据迁移与依赖诊断、授权清单、签名及实际发行包。 |

更细粒度功能参见 [原版功能对照](../Windows/docs/PORTING.md) 与 [Mac 源码覆盖清单](../Windows/docs/macos-source-inventory.json)。Windows 验收不替代 Linux 验收。
