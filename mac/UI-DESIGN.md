# 1.1 视觉设计参考
- 0xKoru / design-macos-interfaces: https://github.com/0xKoru/apple-hig-codex-skills
- DanielJamesTronca / apple-liquid-glass: https://github.com/DanielJamesTronca/apple-liquid-glass-skill
- AkiKawasaki21 / swiftui-glass-ui-designer: https://github.com/AkiKawasaki21/swiftui-glass-ui-codex-skill
- Apple HIG materials: https://developer.apple.com/design/human-interface-guidelines/materials

## 陪聊与工作区

两个页面共用 `MessageComposer`。附件预览在最上方，文字输入区随内容增高，最多显示六行。底部左侧依次是添加文件、陪聊长期记忆和上下文预览，右侧是模型与推理强度、语音输入和发送。窄窗口优先保留模型名，悬停可查看完整名称和推理强度。

工作区输入框左上方依次排列项目选择、文件浏览和权限菜单。输入框下方保留工作状态与停止按钮。陪聊下方显示状态和朗读开关。记忆入口打开陪聊设置，工作请求仍然使用独立上下文。

## 设置

左侧按应用设置、陪聊、声音和工作分组。按 ⌘F 聚焦搜索框，可输入设置名称、选项标签或多个以空格分隔的关键词。搜索范围仅包含预设标签和别名。右侧使用原生分组表单，切换类别时保留待保存的设置草稿。

## 用量统计

侧栏底部设置按钮右侧显示今日 Token 数。收到 API 用量后更新，点击弹出今日和累积总量，选择“查看用量明细”进入设置。设置页可切换今日与累积，先按功能汇总，再按服务商和模型列出明细。未返回用量的请求单独显示次数，不估算 Token。

统计按本机日期分日，从启用此版本起记录。自定义服务显示实际请求的主机和端口。统计数据保存在本机，只包含分组、计数和日期。
