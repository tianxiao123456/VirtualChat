# 原生 Computer Use 安全验收（macOS）

运行 `Tests/WorkComputer/run.sh`，在临时目录编译独立 Swift smoke test。
测试用完整的 mock AX backend，不会请求 macOS 辅助功能权限、不读取真实窗口、
不操作实际应用。测试覆盖应用筛选、无权限、权限申请只能明确触发、快照中敏感
控件过滤、动作批准一次性、批准前后状态比对、控件/进程变化、过期、重复批准
及不支持的动作。Native 实际实现使用 AppKit/ApplicationServices 的 AXUIElement，
需本人在工作模式选择目标、从显式按钮申请 macOS 辅助功能权限后再操作。

第一版范围：TextEdit 普通短文档正文可以在人工批准每次替换后修改（不自动保存到磁盘）；
Calculator 已知数字与算术键可在单独批准后按下。Preview、Chess 与 Grapher 仅能快照普通窗口。
Safari、所有其他浏览器、终端、钥匙串、系统设置、非普通对话框、敏感头部及密码输入、
任意键鼠/脚本、发送、支付、保存及共享等不开放。AX 快照不是截图，只是用户指定应用的
有界控件树。快照可能有窗口名或普通文档的一小段文字；若使用远程 API，界面应在发送前
提示并让用户审阅具体快照。审批弹层应展示完整 `summary`，取消后主动 `invalidate()`。
真实 AX 授权、不同 macOS 版本的控件角色和属性、实际操作成功率没有由 mock test 证明。
