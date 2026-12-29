using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using System.Text.Json;
using VirtualChat.Core;

namespace VirtualChat.Windows;

public sealed partial class MainWindow
{
    private StackPanel pluginRows=null!;
    private TextBox pluginSearch=null!;
    private bool installedOnly;
    private void BuildExtensions(StackPanel skillPage)
    {
        var content=new StackPanel {Spacing=16};
        var panel=new StackPanel {Spacing=16};
        Button plugins=null!,skills=null!,suggested=null!,added=null!;
        plugins=Pill("插件",(_,_)=>Show(false));
        skills=Pill("技能",(_,_)=>Show(true));
        var tabs=Row(4,plugins,skills);tabs.HorizontalAlignment=HorizontalAlignment.Center;
        void Show(bool local)
        {
            panel.Visibility=local?Visibility.Collapsed:Visibility.Visible;
            skillPage.Visibility=local?Visibility.Visible:Visibility.Collapsed;
            plugins.Background=local?hover:userColor;skills.Background=local?userColor:hover;
        }
        content.Children.Add(tabs);content.Children.Add(panel);content.Children.Add(skillPage);
        var summary=new StackPanel {Spacing=4};
        summary.Children.Add(Label("插件",25,true));summary.Children.Add(Label("通过官方 MCP 服务扩展工作区能力"));
        panel.Children.Add(Split(summary,Pill("＋  自定义插件",(_,_)=>EditPlugin(null))));
        pluginSearch=new TextBox {PlaceholderText="搜索插件",MaxWidth=185,CornerRadius=new CornerRadius(14),HorizontalAlignment=HorizontalAlignment.Right};
        pluginRows=new StackPanel {Spacing=8};
        pluginSearch.TextChanged+=(_,_)=>RefreshPlugins();
        suggested=Pill("推荐",(_,_)=>Filter(false));
        added=Pill("已添加",(_,_)=>Filter(true));
        void Filter(bool installed)
        {
            installedOnly=installed;
            suggested.Background=installed?hover:userColor;added.Background=installed?userColor:hover;
            RefreshPlugins();
        }
        panel.Children.Add(Split(Row(7,Label("插件目录",16,true),suggested,added),pluginSearch));
        panel.Children.Add(pluginRows);
        ExtensionPanel.Content=content;Show(false);Filter(false);
    }
    private void RefreshPlugins()
    {
        pluginRows.Children.Clear();
        var all=installedOnly?prefs.Plugins:Plugin.Catalog;
        foreach(var group in all.Where(p=>ComposerDraft.Matches(pluginSearch.Text,p.Name+" "+p.Address.Host))
                    .GroupBy(p=>installedOnly?"已添加":p.Name is "飞书" or "钉钉" or "腾讯文档" or "高德地图" or "百度地图"?"国内":"国际"))
        {
            pluginRows.Children.Add(Label(group.Key,13,true));
            foreach(var item in group)
            {
                var info=new StackPanel {Spacing=3};
                info.Children.Add(Label(item.Name,15,true));
                var host=Label(item.Address.Host,12);host.Foreground=quiet;info.Children.Add(host);
                var action=Row(5);
                if(prefs.Plugins.Any(p=>p.Scope==item.Scope))action.Children.Add(Pill("工具",(_,_)=>RunPlugin(item)));
                action.Children.Add(Pill(action.Children.Count>0?"管理":"添加",(_,_)=>EditPlugin(item)));
                pluginRows.Children.Add(Card(Split(Row(12,Symbol(item.Name switch {"Gmail"=>"\uE715","Google Drive"=>"\uE753","GitHub"=>"\uE943",_=>"\uE774"},23),info),action),15,13));
            }
        }
        if(pluginRows.Children.Count==0)pluginRows.Children.Add(Label(installedOnly?"没有匹配的已添加插件":"没有匹配的插件"));
    }
    private async void EditPlugin(Plugin? item)
    {
        try
        {
            var saved=item!=null && prefs.Plugins.Any(p=>p.Scope==item.Scope);
            var name=new TextBox {Header="名称",Text=item?.Name??"",IsReadOnly=item!=null};
            var address=new TextBox {Header="HTTPS 服务地址",Text=item?.Endpoint??"",IsReadOnly=item!=null,TextWrapping=TextWrapping.Wrap};
            var key=new PasswordBox {Header=item?.Name switch {"高德地图"=>"高德 MCP Key","百度地图"=>"百度 AK","腾讯文档"=>"腾讯文档 Token","钉钉" when !saved=>"钉钉完整 MCP 地址（含 key）",_=>"Token · 留空保留原值"}};
            var tenant=new TextBox {Header="Microsoft Entra 租户 UUID",Visibility=item?.Endpoint.Contains("/TENANT/")==true?Visibility.Visible:Visibility.Collapsed};
            var ui=new StackPanel {Spacing=8,Children={name,address,tenant,key, new TextBlock {Text="只使用可信服务。连接时会将令牌发送给上面的地址。",TextWrapping=TextWrapping.Wrap}}};
            var dialog=new ContentDialog { XamlRoot=Root.XamlRoot,Title="配置插件",Content=ui,PrimaryButtonText="保存",CloseButtonText="取消",SecondaryButtonText=saved?"移除":"" };
            var result=await dialog.ShowAsync();
            if(result==ContentDialogResult.None)return;
            var p=new Plugin(name.Text.Trim(),address.Text.Trim());
            var resolved=p.Resolve(item?.Name=="钉钉"?key.Password:tenant.Text,key.Password);
            p=resolved.Plugin;
            var remaining=prefs.Plugins.Where(v=>v.Scope!=p.Scope).ToArray();
            if(result==ContentDialogResult.Primary)
            {
                if(remaining.Any(x=>x.Name==p.Name))throw new InvalidDataException("同名插件已经存在。");
                settingsStore.StoreKey(p.Scope,resolved.Key);remaining=[..remaining,p];
            }
            else settingsStore.RemovePluginKey(p);
            prefs=prefs with {Plugins=remaining};Persist();RefreshPlugins();
            StudioStatus.Text=result==ContentDialogResult.Primary?"已保存 · 点「工具」连接服务":"已移除插件";
        }
        catch(Exception ex){StudioStatus.Text=ex.Message;}
    }
    private async void RunPlugin(Plugin item)
    {
        try
        {
            if(!await Confirm("连接插件？",$"向 {item.Address} 发送已保存的令牌，获取可用工具列表。","连接"))return;
            StudioStatus.Text="正在连接 "+item.Name;
            using var client=new PluginSession(item,settingsStore.Secret(item.Scope));
            var tools=await client.Discover(CancellationToken.None);
            StudioStatus.Text=$"发现 {tools.Length} 个工具";
            if(tools.Length==0 || currentRoute!="extensions")return;
            var choose=new ComboBox {ItemsSource=tools.Select(t=>t.Name).ToArray(),HorizontalAlignment=HorizontalAlignment.Stretch};
            var note=new TextBox {IsReadOnly=true,TextWrapping=TextWrapping.Wrap,AcceptsReturn=true,Height=140};
            var args=new TextBox {Header="JSON 参数",Text="{}",AcceptsReturn=true,Height=96};
            choose.SelectionChanged+=(_,_)=>{if(choose.SelectedIndex<0)return;var tool=tools[choose.SelectedIndex];note.Text=tool.Description+"\n"+tool.Schema;args.Text="{}";};
            choose.SelectedIndex=0;
            if(!await Confirm(item.Name,new StackPanel {Spacing=6,Children={choose,note,args}},"预览调用"))return;
            var selected=tools[choose.SelectedIndex];
            var arguments=JsonSerializer.Deserialize<JsonElement>(args.Text);
            var preview=new TextBox {IsReadOnly=true,AcceptsReturn=true,TextWrapping=TextWrapping.Wrap,MaxHeight=300,
                Text=$"{item.Address}\n{selected.Name}\n{arguments.GetRawText()}\n\n操作可能修改远程数据，确认只执行这一次？"};
            if(!await Confirm("确认调用",preview,"执行一次"))return;
            var result=await client.Call(selected,arguments,CancellationToken.None);
            if(currentRoute!="extensions")return;
            StudioStatus.Text="工具调用已返回";
            var output=new TextBox {IsReadOnly=true,TextWrapping=TextWrapping.Wrap,AcceptsReturn=true,MaxHeight=300,Text=result};
            if(await Confirm("工具返回内容",output,"附到工作草稿") && active==null)
            {
                ShowConversation(true);
                if(working){draft.AddSnapshot(new ChatAttachment(Guid.NewGuid(),"MCP.txt","text","text/plain",result,null));RefreshFiles();}
            }
        }
        catch(Exception ex){StudioStatus.Text=ex.Message;}
    }
}
