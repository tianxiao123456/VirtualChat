# API 连接工具
- 选择服务商预设只填写 Base URL，不猜测模型、不联网，换地址同步清空旧 Key 和模型。设置页保存/取消仍由原 Keychain 流程负责。
- 获取模型按钮访问当前兼容 API 的 GET /models，可能发送已填 Key；返回列表是服务端报告，不保证每个模型支持对话，亦可手填模型 ID。
- 测试对话连接在明确点击确认后发送固定的两个英文测试句子（没有用户聊天历史、人设或背景信息），使用所选模型，可能消耗服务商额度。只提示连接成功与否，不保留服务端返回内容。
- 不跟随重定向；仅 HTTPS 或本机回环 HTTP；错误不显示服务端原文，避免意外泄露密钥。列表响应限 8 MiB，配置改变时取消旧请求，不保存模型列表。
- 不是所有 API 都提供兼容 /models 或 /chat/completions；不支持列表的服务可手填模型 ID。未进行任何付费或外部 API 实测。

预设接口来源（2026-12-26 查阅官方文档）：
- OpenAI: https://developers.openai.com/api/reference/resources/models/methods/list
- DeepSeek: https://api-docs.deepseek.com/zh-cn/quick_start/your_first_api_call/ 与 https://api-docs.deepseek.com/zh-cn/api/list-models/
- Grok: https://docs.grok.com/developers/rest-api-reference/inference/models 与 https://docs.grok.com/developers/quickstart （旧 docs.x.ai 文档已跳转）
- Ollama: https://docs.ollama.com/api/openai-models

回归测试：在项目根目录执行 python3 Tests/APIExtras/run.py 。仅启动本机回环模拟服务，使用假凭证，验证无效地址、规范化、模型清洗/空列表、403/404/429/格式错误、超大响应、重定向未跟随、无效 Key 请求前拒绝，及诊断正文固定。测试不接触真实 Keychain。
