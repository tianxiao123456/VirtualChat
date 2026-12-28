using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using VirtualChat.Core;
namespace VirtualChat.Windows;

public sealed partial class MainWindow
{
    readonly ToggleSwitch autoMemory=new(){Header="从陪聊自动整理长期记忆"};
    readonly ToggleSwitch allowRecall=new(){Header="允许当前连接在陪聊中使用自动记忆"};
    readonly TextBox recallPreview=new(){Header="本机记忆预览",AcceptsReturn=true,IsReadOnly=true,Height=165,TextWrapping=TextWrapping.Wrap};
    private string RecallScope=>ApiPolicy.Scope(config.BaseURL,config.Account);
    private string ReadRecall(Guid? exclude)=>chat==null?"":Recall.Context(chat.Conversations,prefs,exclude);
    private void BuildRecall()
    {
        MemoryGroup.Children.Add(autoMemory);MemoryGroup.Children.Add(allowRecall);
        MemoryGroup.Children.Add(new TextBlock { Text="只从陪聊正文整理，不读取工作区或附件。授权按地址和账户分别保存。更换连接后请重新打开设置授权。",TextWrapping=TextWrapping.Wrap });
        MemoryGroup.Children.Add(recallPreview);
        MemoryGroup.Children.Add(Pill("清除自动记忆",async (_,_)=>{
            try
            {
                if(chat==null || !await Confirm("清除自动记忆？","将忽略此前的所有对话内容并撤销自动记忆授权。点击保存后生效。"))return;
                prefs=prefs with {ClearedThrough=chat.Conversations.ToDictionary(x=>x.Id,x=>x.Messages.Count),RecallScopes=[]};
                recallPreview.Text="";allowRecall.IsOn=false;
            }catch(Exception ex){OptionStatus.Text=ex.Message;}
        }));
        MemoryGroup.Children.Add(Pill("撤销所有自动记忆授权",(_,_)=>{prefs=prefs with{RecallScopes=[]};allowRecall.IsOn=false;}));
    }
}
