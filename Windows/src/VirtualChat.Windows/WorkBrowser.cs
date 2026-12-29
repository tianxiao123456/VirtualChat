using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using System.Text.Json;
using VirtualChat.Core;
using VirtualChat.Windows.Services;

namespace VirtualChat.Windows;
public sealed partial class MainWindow
{
    private Window? previewWindow;
    private WebView2? browserView;
    private readonly Dictionary<string,(int Index,string Label,string Url,string Page)> webNodes=[];
    private string BrowserTarget(string key)
    {
        if(!webNodes.TryGetValue(key,out var node))throw new InvalidOperationException("请重新获取浏览器快照。");
        return node.Label+" "+node.Url;
    }
    private static bool AllowedPage(string url)=>Uri.TryCreate(url,UriKind.Absolute,out var address) &&
        address.Scheme=="https" && address.UserInfo.Length==0 && !address.IsLoopback && address.HostNameType==UriHostNameType.Dns;
    private async Task<string> BrowseTool(ToolStep step,CancellationToken ct)
    {
        if(browserView==null)
        {
            if(step.Name is not ("browser_start" or "browser_navigate" or "browser_search"))throw new InvalidOperationException("先启动浏览器。");
            var window=previewWindow=new Window { Title="VirtualChat · 浏览器" };
            var view=browserView=new WebView2();
            var header=Label("VirtualChat · 独立浏览器",13);header.Margin=new Thickness(12);
            var layout=new Grid();layout.RowDefinitions.Add(new RowDefinition {Height=GridLength.Auto});layout.RowDefinitions.Add(new RowDefinition());
            layout.Children.Add(header);Grid.SetRow(view,1);layout.Children.Add(view);
            window.Content=layout;window.Activate();
            window.Closed+=(_,_)=>{webNodes.Clear();view.Close();previewWindow=null;browserView=null;};
            try
            {
                var env=await Microsoft.Web.WebView2.Core.CoreWebView2Environment.CreateWithOptionsAsync(null,Path.Combine(LocalSettings.Root,"WebSession"),null);
                await view.EnsureCoreWebView2Async(env);
                var core=view.CoreWebView2;
                core.Settings.IsPasswordAutosaveEnabled=false;
                core.Settings.IsGeneralAutofillEnabled=false;
                core.NavigationStarting+=(_,e)=>{webNodes.Clear();if(!AllowedPage(e.Uri))e.Cancel=true;else header.Text=e.Uri;};
                core.NewWindowRequested+=(_,e)=>e.Handled=true;
                core.DownloadStarting+=(_,e)=>e.Cancel=true;
                core.PermissionRequested+=(_,e)=>e.State=Microsoft.Web.WebView2.Core.CoreWebView2PermissionState.Deny;
            }
            catch{window.Close();throw new InvalidOperationException("请安装 Microsoft Edge WebView2 运行时。");}
        }
        var web=browserView.CoreWebView2;
        ct.ThrowIfCancellationRequested();
        switch(step.Name)
        {
            case "browser_start":return "浏览器已启动。";
            case "browser_back":if(web.CanGoBack)web.GoBack();return "已请求后退。";
            case "browser_reload":web.Reload();return "已请求刷新。";
            case "browser_search":
            case "browser_navigate":
                var url=step.Name=="browser_search"?"https://www.bing.com/search?q="+Uri.EscapeDataString(step.Get("query")):step.Get("url");
                if(!AllowedPage(url))throw new InvalidOperationException("请使用 HTTPS 网页地址。");
                web.Navigate(url);return "已请求打开 "+url;
            case "browser_snapshot":
                webNodes.Clear();
                var data=await web.ExecuteScriptAsync("""
                (()=>{const all=[...document.querySelectorAll('a[href],button,input[type=search]')].filter(e=>e.getClientRects().length>0&&!e.disabled).slice(0,80);
                window.__vcNodes=all;return {text:(document.body?.innerText||'').slice(0,12000),items:all.map(e=>[e.tagName,(e.innerText||e.getAttribute('aria-label')||e.placeholder||'').slice(0,100),e.href||''])}})()
                """);
                var parsed=JsonSerializer.Deserialize<JsonElement>(data);
                var lines=new List<string>{parsed.GetProperty("text").GetString()??""};
                foreach(var item in parsed.GetProperty("items").EnumerateArray())
                {
                    var id=Guid.NewGuid().ToString("N")[..10];webNodes[id]=(webNodes.Count,item[1].GetString()??"",item[2].GetString()??"",web.Source);lines.Add(id+" "+item);
                }
                return string.Join("\n",lines);
            default:
                if(!webNodes.TryGetValue(step.Get("element"),out var target)|| target.Page!=web.Source)throw new InvalidOperationException("请重新获取页面快照。");
                webNodes.Clear();
                var action=step.Name=="browser_click"?"if(!e.matches('a[href],button'))return false;e.click();":
                    "if(!e.matches('input[type=search]'))return false;e.value="+JsonSerializer.Serialize(step.Get("text"))+";e.dispatchEvent(new Event('input',{bubbles:true}));";
                var check="if((e.innerText||e.getAttribute('aria-label')||e.placeholder||'').slice(0,100)!="+JsonSerializer.Serialize(target.Label)+
                    "||(e.href||'')!=="+JsonSerializer.Serialize(target.Url)+")return false;";
                var outcome=await web.ExecuteScriptAsync("(()=>{let e=window.__vcNodes?.["+target.Index+"];if(!e?.isConnected||!e.getClientRects().length||e.disabled)return false;"+check+action+"return true})()");
                return outcome=="true"?"操作已请求，请用快照复核。":"操作已取消，元素失效。";
        }
    }
}
