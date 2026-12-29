using System.Net.Http.Json;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace VirtualChat.Core;

public record Plugin(string Name,string Endpoint)
{
    [System.Text.Json.Serialization.JsonIgnore]
    public Uri Address
    {
        get
        {
            if(Name.Trim().Length is <1 or >70 || Name.Any(char.IsControl))throw new ArgumentException("插件名称无效。");
            ApiPolicy.Endpoint(Endpoint);
            var uri=new Uri(Endpoint.Trim());
            if(uri.Scheme!="https")throw new ArgumentException("远程插件仅支持 HTTPS。");
            return uri;
        }
    }
    [System.Text.Json.Serialization.JsonIgnore]
    public string Scope=>"mcp-"+Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(Address.AbsoluteUri)));
    public (Plugin Plugin,string Key) Resolve(string input,string secret)
    {
        if(Endpoint.Contains("/TENANT/"))
        {
            if(!Guid.TryParse(input,out var tenant))throw new InvalidDataException("请输入 Microsoft Entra 租户 UUID。");
            return (this with {Endpoint=Endpoint.Replace("/TENANT/","/"+tenant.ToString("D")+"/")},secret);
        }
        if(Endpoint=="https://mcp-gw.dingtalk.com/")
        {
            if(!Uri.TryCreate(input.Trim(),UriKind.Absolute,out var url) || url.GetLeftPart(UriPartial.Authority)!=Endpoint.TrimEnd('/') ||
                url.Fragment!=""||url.UserInfo!=""||!System.Text.RegularExpressions.Regex.IsMatch(url.AbsolutePath,"^/(m?server)/[a-zA-Z0-9_-]+$")||
                !url.Query.StartsWith("?key=")||url.Query.Contains('&')||url.Query.Length<=5)
                throw new InvalidDataException("请输入钉钉官方签发的完整 MCP 地址和 key。");
            return (this with { Endpoint=url.GetLeftPart(UriPartial.Path) },Uri.UnescapeDataString(url.Query[5..]));
        }
        return(this,secret);
    }
    public void Authorize(HttpRequestMessage request,string token)
    {
        var url=Address;
        if(request.RequestUri!=url || token.Any(char.IsControl) || token.Length>8192)throw new InvalidDataException("MCP 凭据或目标地址无效。");
        if(token.Length==0)return;
        var query=url.AbsoluteUri switch {
            "https://mcp.amap.com/mcp"=>"key","https://mcp.map.baidu.com/mcp"=>"ak",
            _ when url.Host=="mcp-gw.dingtalk.com" && url.IsDefaultPort && System.Text.RegularExpressions.Regex.IsMatch(url.AbsolutePath,"^/(m?server)/[a-zA-Z0-9_-]+$")=>"key",_=>null};
        if(query!=null)request.RequestUri=new UriBuilder(url){Query=query+"="+Uri.EscapeDataString(token)}.Uri;
        else if(url.AbsoluteUri=="https://docs.qq.com/openapi/mcp")request.Headers.TryAddWithoutValidation("Authorization",token);
        else request.Headers.Authorization=new("Bearer",token);
    }
    public static readonly Plugin[] Catalog=[
        new("GitHub","https://api.githubcopilot.com/mcp/"),
        new("Gmail","https://gmailmcp.googleapis.com/mcp/v1self"),
        new("Google Drive","https://drivemcp.googleapis.com/mcp/v1self"),
        new("Google Calendar","https://calendarmcp.googleapis.com/mcp/v1self"),
        new("Google Docs","https://docsmcp.googleapis.com/mcp/v1self"),
        new("Google Sheets","https://sheetsmcp.googleapis.com/mcp/v1self"),
        new("Google Slides","https://slidesmcp.googleapis.com/mcp/v1self"),
        new("Google Tasks","https://tasksmcp.googleapis.com/mcp/v1self"),
        new("Outlook Email","https://agent365.svc.cloud.microsoft/agents/tenants/TENANT/servers/mcp_MailTools"),
        new("Microsoft 365 Calendar","https://agent365.svc.cloud.microsoft/agents/tenants/TENANT/servers/mcp_CalendarTools"),
        new("飞书","https://mcp.feishu.cn/mcp"),
        new("钉钉","https://mcp-gw.dingtalk.com/"),
        new("腾讯文档","https://docs.qq.com/openapi/mcp"),
        new("高德地图","https://mcp.amap.com/mcp"),
        new("百度地图","https://mcp.map.baidu.com/mcp")
    ];
}
public record RemoteTool(string Name,string Description,JsonElement Schema);
public sealed class PluginSession(Plugin plugin,string token,HttpMessageHandler? handler=null):IDisposable
{
    private readonly HttpClient http=new(handler??new HttpClientHandler { AllowAutoRedirect=false,UseCookies=false })
        {Timeout=TimeSpan.FromSeconds(40),MaxResponseContentBufferSize=2*1024*1024};
    private string? session;
    private string version="2025-11-25";
    private int sequence;
    private async Task<JsonElement> Send(string method,object parameters,CancellationToken ct,bool notify=false)
    {
        var id=++sequence;
        var body=new Dictionary<string,object>{{"jsonrpc","2.0"},{"method",method},{"params",parameters}};
        if(!notify)body["id"]=id;
        using var request=new HttpRequestMessage(HttpMethod.Post,plugin.Address) { Content=JsonContent.Create(body) };
        request.Headers.Add("Accept","application/json, text/event-stream");
        plugin.Authorize(request,token);
        if(session!=null)request.Headers.Add("Mcp-Session-Id",session);
        if(method!="initialize")request.Headers.Add("MCP-Protocol-Version",version);
        using var response=await http.SendAsync(request,ct);
        if(!response.IsSuccessStatusCode)throw new InvalidDataException($"MCP 请求失败 · HTTP {(int)response.StatusCode}");
        if(method=="initialize" && response.Headers.TryGetValues("Mcp-Session-Id",out var ids))session=ids.FirstOrDefault();
        if(notify)return default;
        var raw=await response.Content.ReadAsStringAsync(ct);
        var events=response.Content.Headers.ContentType?.MediaType=="text/event-stream" ?
            raw.ReplaceLineEndings("\n").Split("\n\n").Select(block=>string.Join("\n",block.Split('\n').Where(s=>s.StartsWith("data:")).Select(s=>s[5..].TrimStart()))) : [raw];
        foreach(var item in events)
        {
            if(string.IsNullOrWhiteSpace(item))continue;
            using var json=JsonDocument.Parse(item);
            var root=json.RootElement;
            if(!root.TryGetProperty("id",out var rid) || rid.ToString()!=id.ToString())continue;
            if(root.TryGetProperty("error",out _))throw new InvalidDataException("插件返回错误，请检查授权和参数。");
            return root.GetProperty("result").Clone();
        }
        throw new InvalidDataException("插件未返回对应结果。");
    }
    public async Task<RemoteTool[]> Discover(CancellationToken ct)
    {
        var init=await Send("initialize",new {protocolVersion=version,capabilities=new{},clientInfo=new{name="VirtualChat",version="2.6.13"}},ct);
        version=init.GetProperty("protocolVersion").GetString() switch {
            "2025-11-25" or "2025-06-18" or "2025-03-26" => init.GetProperty("protocolVersion").GetString()!,
            _=>throw new InvalidDataException("不支持的 MCP 版本。") };
        await Send("notifications/initialized",new{},ct,true);
        var result=await Send("tools/list",new{},ct);
        return result.GetProperty("tools").EnumerateArray().Take(200).Select(t=>new RemoteTool(t.GetProperty("name").GetString()!,
            t.TryGetProperty("description",out var d)?d.GetString()??"":"",t.GetProperty("inputSchema").Clone())).ToArray();
    }
    public async Task<string> Call(RemoteTool tool,JsonElement arguments,CancellationToken ct)
    {
        if(arguments.ValueKind!=JsonValueKind.Object)throw new ArgumentException("参数应为 JSON 对象。");
        var result=await Send("tools/call",new{name=tool.Name,arguments},ct);
        return string.Join("\n",result.GetProperty("content").EnumerateArray().Where(p=>p.TryGetProperty("text",out _)).Select(p=>p.GetProperty("text").GetString()));
    }
    public void Dispose()=>http.Dispose();
}
