import Foundation

/// Official remote MCP catalog. These entries create disabled connections;
/// entitlement, credentials and the real tool list are verified at connect time.
struct WorkPluginPreset:Identifiable,Equatable {
    enum Input:Equatable {case none,tenantID,dingtalkURL}
    let id:String,name:String,icon:String,group:String,endpoint:String,auth:WorkMCPAuthMode,input:Input,credentialLabel:String,note:String,documentation:String
    struct Resolved {let endpoint:String;let credential:String?}
    func resolve(_ supplied:String="")throws->Resolved {
        switch input {
        case .none:return .init(endpoint:endpoint,credential:nil)
        case .tenantID:
            guard let tenant=UUID(uuidString:supplied.trimmingCharacters(in:.whitespacesAndNewlines)) else{throw WorkPluginFailure("请输入 Microsoft Entra 租户 UUID。")}
            return .init(endpoint:endpoint.replacingOccurrences(of:"{tenant_id}",with:tenant.uuidString.lowercased()),credential:nil)
        case .dingtalkURL:
            guard var c=URLComponents(string:supplied.trimmingCharacters(in:.whitespacesAndNewlines)),c.scheme=="https",c.host=="mcp-gw.dingtalk.com",c.port==nil,c.user==nil,c.password==nil,c.fragment==nil,
                Self.validDingPath(c.path),c.percentEncodedPath==c.path,let query=c.queryItems,query.count==1,query[0].name=="key",let key=query[0].value,!key.isEmpty,key.utf8.count<=8192,
                key.utf8.allSatisfy({$0>=33 && $0<=126}) else {throw WorkPluginFailure("请输入钉钉官方市场签发的完整 Streamable HTTP 地址和 key。")}
            c.queryItems=nil;guard let url=c.string else{throw WorkPluginFailure("钉钉地址无效。")}
            return .init(endpoint:url,credential:key)
        }
    }
    static func validDingPath(_ path:String)->Bool {
        let segments=path.split(separator:"/",omittingEmptySubsequences:true)
        return segments.count==2 && ["server","mserver"].contains(String(segments[0])) && !segments[1].isEmpty && segments[1].utf8.allSatisfy{(48...57).contains($0)||(65...90).contains($0)||(97...122).contains($0)||$0==45||$0==95}
    }
    func matches(_ address:String)->Bool {
        switch input {
        case .none:return address==endpoint
        case .tenantID:
            let parts=address.split(separator:"/")
            guard parts.count==7,let id=UUID(uuidString:String(parts[4])) else{return false}
            return (try? resolve(id.uuidString).endpoint)==address
        case .dingtalkURL:
            guard let c=URLComponents(string:address),c.scheme=="https",c.host=="mcp-gw.dingtalk.com",c.user==nil,c.password==nil,c.port==nil,c.query==nil,c.fragment==nil,c.path==c.percentEncodedPath else{return false}
            return Self.validDingPath(c.path)
        }
    }
    static func lookup(_ id:String?)->Self? {all.first{$0.id==id}}
    private static func fixed(_ id:String,_ name:String,_ icon:String,_ group:String,_ url:String,_ label:String,_ note:String,_ doc:String,auth:WorkMCPAuthMode = .bearer)->Self{
        .init(id:id,name:name,icon:icon,group:group,endpoint:url,auth:auth,input:.none,credentialLabel:label,note:note,documentation:doc)
    }
    private static let googleDoc="https://developers.google.com/workspace/guides/configure-mcp-servers"
    private static let googleNote="需使用自己的 Google AI-agent OAuth 客户端取得 access token。此版本使用官方 v1self（无需表单 elicitation 的受限工具）；登录/刷新由官方 OAuth 流程完成。"
    private static func google(_ id:String,_ name:String,_ icon:String,_ host:String)->Self {fixed(id,name,icon,"国际", "https://"+host+"/mcp/v1self","OAuth Access Token",googleNote,googleDoc)}
    private static func microsoft(_ id:String,_ name:String,_ icon:String,_ tool:String)->Self {.init(id:id,name:name,icon:icon,group:"国际",endpoint:"https://agent365.svc.cloud.microsoft/agents/tenants/{tenant_id}/servers/"+tool,auth:.bearer,input:.tenantID,credentialLabel:"Microsoft OAuth Access Token",note:"组织 Microsoft 365 / Agent 365 的租户及应用授权；个人 Outlook.com 并非此企业入口。仅添加配置，不代替 OAuth 授权。",documentation:"https://github.com/microsoft/mcp#-microsoft-365-mail")}
    static let all:[Self]=[
        fixed("github","GitHub","chevron.left.forwardslash.chevron.right","国际","https://api.githubcopilot.com/mcp/","GitHub PAT 或 Access Token","使用 GitHub 官方同账号令牌；按需授予最小仓库权限。","https://docs.github.com/en/copilot/how-tos/copilot-in-your-ide/customize-copilot/extend-copilot-with-tools-and-context/set-up-the-github-mcp-server"),
        google("gmail","Gmail","envelope","gmailmcp.googleapis.com"),google("drive","Google Drive","externaldrive.connected.to.line.below","drivemcp.googleapis.com"),
        microsoft("outlook","Outlook Email","envelope.badge","mcp_MailTools"),google("calendar","Google Calendar","calendar","calendarmcp.googleapis.com"),
        google("docs","Google Docs","doc.text","docsmcp.googleapis.com"),google("sheets","Google Sheets","tablecells","sheetsmcp.googleapis.com"),
        google("slides","Google Slides","rectangle.on.rectangle","slidesmcp.googleapis.com"),google("tasks","Google Tasks","checklist","tasksmcp.googleapis.com"),
        microsoft("outlook-calendar","Microsoft 365 Calendar","calendar","mcp_CalendarTools"),
        fixed("feishu","飞书","bubble.left.and.bubble.right","国内","https://mcp.feishu.cn/mcp","Feishu OAuth Access Token","飞书官方服务需要 OAuth 用户授权及企业权限；需先完成官方授权并提供有效 access token。未直接托管登录。","https://open.feishu.cn/document/mcp_open_tools/end-user-use-remote-mcp-server"),
        .init(id:"dingtalk",name:"钉钉",icon:"building.2",group:"国内",endpoint:"https://mcp-gw.dingtalk.com",auth:.dingtalk,input:.dingtalkURL,credentialLabel:"钉钉市场签发的 key",note:"从官方市场开通文档、日历、待办等具体 MCP，再粘贴其完整 Streamable HTTP 地址。key 将与公开地址分开保管。",documentation:"https://help.aliyun.com/zh/model-studio/connector/dingtalk"),
        fixed("tencent-docs","腾讯文档","doc.richtext","国内","https://docs.qq.com/openapi/mcp","腾讯文档个人 Token","腾讯官方说明使用 Authorization 原始 Token（不是 Bearer 前缀）。","https://docs.qq.com/open/auth/mcp.html",auth:.tencentDocs),
        fixed("amap","高德地图","map","国内","https://mcp.amap.com/mcp","高德 MCP Key","需要官方开放平台 Key；仅在对官方端点发请求时作为 key 查询参数，配置不保存完整含密钥地址。","https://developer.amap.com/api/mcp-server/gettingstarted",auth:.amap),
        fixed("baidu-maps","百度地图","map.fill","国内","https://mcp.map.baidu.com/mcp","百度地图 AK","需要官方服务器端 AK；仅向地图官方端点发送 ak 查询参数。","https://lbs.baidu.com/docs/ai/mcpserver/quickstart",auth:.baidu)
    ]
}
