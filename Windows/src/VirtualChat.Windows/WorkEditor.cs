using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using VirtualChat.Core;

namespace VirtualChat.Windows;

public sealed partial class MainWindow
{
    private WorkspaceChange? lastEdit;
    private async void EditFile(string initial,string? localPath=null)
    {
        try
        {
            if(folder==null){Status.Text="请先选择项目。";return;}
            var project=folder;
            var path=new TextBox {Header="项目相对路径",Text=localPath??"笔记.md",IsReadOnly=localPath!=null};
            var body=new TextBox {Header="文件内容",AcceptsReturn=true,TextWrapping=TextWrapping.Wrap,Height=220,Text=initial};
            var content=new StackPanel { Spacing=6,Children={new TextBlock {Text=project,TextWrapping=TextWrapping.Wrap},path,body} };
            if(!await Confirm("编辑文件",content,"预览更改"))return;
            var change=new WorkspaceChange(project,path.Text.Trim(),body.Text);
            var preview=new TextBox {IsReadOnly=true,AcceptsReturn=true,Height=290,TextWrapping=TextWrapping.Wrap,
                Text=change.FileName+"\n\n"+(change.IsNew?"":"原文\n"+change.Original+"\n\n")+"写入后\n"+body.Text};
            if(!await Confirm(change.IsNew?"新建文件？":"替换文件内容？",preview,"写入项目"))return;
            change.Apply();lastEdit=change;Status.Text="已写入 "+Path.GetFileName(change.FileName)+" · 可撤销上次写入";
        }
        catch(Exception ex){Status.Text=ex.Message;}
    }
    private async void RevertFile(object sender,RoutedEventArgs e)
    {
        try
        {
            if(lastEdit is not {} change){Status.Text="没有可以撤销的写入。";return;}
            if(!await Confirm(change.IsNew?"移除刚创建的文件？":"还原上次写入前的内容？",change.FileName,"撤销"))return;
            change.Undo();lastEdit=null;Status.Text="已撤销上次写入";
        }
        catch(Exception ex){Status.Text=ex.Message;}
    }
}
