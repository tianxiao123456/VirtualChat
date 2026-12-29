using global::Windows.Storage.Pickers;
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
        MemoryGroup.Children.Add(Pill("导出长期记忆…",ExportRecall));
        MemoryGroup.Children.Add(Pill("导入长期记忆…",ImportRecall));
        MemoryGroup.Children.Add(Pill("清除自动记忆",async (_,_)=>{
            try
            {
                if(chat==null || !await Confirm("清除自动记忆？","将忽略此前的所有对话内容并撤销自动记忆授权。点击保存后生效。"))return;
                prefs=prefs with {ImportedRecall=[],ClearedThrough=chat.Conversations.ToDictionary(x=>x.Id,x=>x.Messages.Count),RecallScopes=[]};
                recallPreview.Text="";allowRecall.IsOn=false;
            }catch(Exception ex){OptionStatus.Text=ex.Message;}
        }));
        MemoryGroup.Children.Add(Pill("撤销所有自动记忆授权",(_,_)=>{prefs=prefs with{RecallScopes=[]};allowRecall.IsOn=false;}));
    }
    private async void ExportRecall(object sender,RoutedEventArgs args)
    {
        if(chat==null)return;
        try
        {
            if(!await Confirm("导出长期记忆？","JSON 包含个人对话摘要，不包含授权信息。请保存在安全的位置。"))return;
            var data=Recall.Export(chat.Conversations,prefs);
            var picker=new FileSavePicker { SuggestedFileName="VirtualChat-memory" };
            InitPicker(picker);
            picker.FileTypeChoices.Add("JSON",new[]{".json"});
            if(await picker.PickSaveFileAsync() is {} file)await File.WriteAllBytesAsync(file.Path,data);
        }
        catch(Exception ex){OptionStatus.Text=ex.Message;}
    }
    private async void ImportRecall(object sender,RoutedEventArgs args)
    {
        if(chat==null)return;
        try
        {
            var picker=new FileOpenPicker();InitPicker(picker);
            picker.FileTypeFilter.Add(".json");
            if(await picker.PickSingleFileAsync() is not {} file)return;
            await using var stream=File.OpenRead(file.Path);
            if(stream.Length>Recall.Limit)throw new InvalidDataException("记忆文件超过 16 MiB。");
            var data=new byte[(int)stream.Length];await stream.ReadExactlyAsync(data);
            var next=Recall.Merge(chat.Conversations,prefs,data);
            var count=next.ImportedRecall.Length-prefs.ImportedRecall.Length;
            if(count==0){OptionStatus.Text="没有新的记忆。";return;}
            if(!await Confirm("导入长期记忆？",$"将添加 {count} 组未验证的记忆并撤销旧授权。请核对预览，点击保存后生效。"))return;
            prefs=next;allowRecall.IsOn=false;
            recallPreview.Text=Recall.Context(chat.Conversations,prefs with {AutoMemory=true},null);
        }
        catch(Exception ex){OptionStatus.Text=ex.Message;}
    }
}
