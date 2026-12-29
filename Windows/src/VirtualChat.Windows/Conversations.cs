using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using VirtualChat.Core;
using VirtualChat.Windows.Services;
using global::Windows.ApplicationModel.DataTransfer;
using global::Windows.Storage.Pickers;

namespace VirtualChat.Windows;

public sealed partial class MainWindow
{
    private async Task<bool> Confirm(string title, object content, string action="确认")
    {
        var dialog = new ContentDialog { XamlRoot = Root.XamlRoot, Title = title, Content = content, PrimaryButtonText = action, CloseButtonText = "取消" };
        return await dialog.ShowAsync() == ContentDialogResult.Primary;
    }
    private void AddMessage(ChatMessage m)
    {
        var text = string.Join("\n",m.Attachments.Select(a => "📎 " + a.DisplayName).Append(m.Content));
        var body = AppendBubble(m.Role,(m.ReplyTo is { } q ? "↩ " + TextElements.Take(q.Excerpt,80) + "\n\n" : "") + text);
        var menu = new MenuFlyout();
        void Option(string name, Action action)
        {
            var item = new MenuFlyoutItem { Text = name };
            item.Click += (_,_) => { try { action(); } catch (Exception ex) { Status.Text = ex.Message; } };
            menu.Items.Add(item);
        }
        Option("复制",() => { var package = new DataPackage(); package.SetText(text); Clipboard.SetContent(package); });
        Option("引用",() => { draft.Quote = ReplyReference.Create(m); RefreshFiles(); Composer.Focus(FocusState.Programmatic); });
        if (!string.IsNullOrWhiteSpace(m.Content)) Option("朗读",() => StartSpeech(m.Content));
        if(working)Option("写入项目文件…",()=>EditFile(m.Content));
        body.ContextFlyout = menu;
    }
    private void ClearQuote(object sender,RoutedEventArgs e) { draft.Quote = null; RefreshFiles(); }
    private async void Rename(object sender,RoutedEventArgs e)
    {
        if (active != null || Store is not { } store) return;
        try
        {
            var c = store.Selected;
            var name = new TextBox { Text = c.Title, MaxLength = 80 };
            if (await Confirm("重命名",name)) { store.Rename(c.Id,name.Text); Refresh(); }
        }
        catch (Exception ex) { Status.Text = ex.Message; }
    }
    private async void DeleteConversation(object sender,RoutedEventArgs e)
    {
        if (active != null || Store is not { } store) return;
        try
        {
            var c = store.Selected;
            if (!await Confirm("删除对话？","将移除本机记录和草稿，无法撤销。\n" + c.Title,"删除")) return;
            store.Remove(c.Id,true); drafts.Remove(c.Id); Refresh();
        }
        catch (Exception ex) { Status.Text = ex.Message; }
    }
    private async void Export(object sender,RoutedEventArgs e)
    {
        if (Store is not { } store) return;
        try
        {
            var c = store.Selected;
            var picker = new FileSavePicker { SuggestedFileName = "VirtualChat" };
            InitPicker(picker);
            picker.FileTypeChoices.Add("Markdown",new[] { ".md" });
            picker.FileTypeChoices.Add("JSON",new[] { ".json" });
            var file = await picker.PickSaveFileAsync();
            if (file != null) await File.WriteAllTextAsync(file.Path,Studio.Export(c,file.FileType.Equals(".json",StringComparison.OrdinalIgnoreCase)));
        }
        catch (Exception ex) { Status.Text = ex.Message; }
    }
    private string? folder;
    private void WorkModeChanged(object sender,RoutedEventArgs e) => ShowConversation(true);
    private async void ChooseFolder(object sender,RoutedEventArgs e)
    {
        try
        {
            if (await Folder() is not { } path) return;
            if(folder!=path)lastEdit=null;
            folder = path;
            Workspace.Content = TextElements.Take(new DirectoryInfo(path).Name,15);
            ToolTipService.SetToolTip(Workspace,path);
        }
        catch (Exception ex) { Status.Text = ex.Message; }
    }
    private async void Browse(object sender,RoutedEventArgs e)
    {
        try
        {
            if (folder == null) { ChooseFolder(sender,e); return; }
            var current = folder;
            var list = new ListView { Height = 220 };
            var info = new TextBlock { TextWrapping = TextWrapping.Wrap };
            var up = new Button { Content = "上一级" };
            var preview = new TextBox { IsReadOnly=true, AcceptsReturn=true, Height=150, TextWrapping=TextWrapping.Wrap };
            var layout = new StackPanel { Spacing=6, Children = { up,info,list,preview } };
            ComposerDraft? file = null;
            void Load()
            {
                up.IsEnabled = current != folder;
                info.Text = current;
                preview.Text = "";
                file = null;
                list.ItemsSource = new DirectoryInfo(current).EnumerateFileSystemInfos()
                    .Where(x => (x.Attributes & (FileAttributes.ReparsePoint | FileAttributes.Hidden | FileAttributes.System)) == 0 && !x.Name.StartsWith('.'))
                    .Take(500).OrderByDescending(x => x is DirectoryInfo).ThenBy(x => x.Name).ToArray();
                list.DisplayMemberPath = "Name";
            }
            up.Click += (_,_) => { try { if (current != folder) { current = Directory.GetParent(current)!.FullName; Load(); } } catch (Exception ex) { info.Text=ex.Message; } };
            list.SelectionChanged += (_,_) =>
            {
                file = null;
                try
                {
                    if (list.SelectedItem is DirectoryInfo d) { current = d.FullName; Load(); }
                    else if (list.SelectedItem is FileInfo f)
                    {
                        var item = new ComposerDraft(); item.AddTextFile(f.FullName);
                        preview.Text = item.Files[0].Text; file = item;
                    }
                }
                catch (Exception ex) { preview.Text = ex.Message; }
            };
            Load();
            var dialog=new ContentDialog { XamlRoot=Root.XamlRoot,Title="本地文件预览",Content=layout,
                CloseButtonText="取消",PrimaryButtonText="附加文本",SecondaryButtonText="编辑文件" };
            var result=await dialog.ShowAsync();
            if(result==ContentDialogResult.Secondary && file!=null && list.SelectedItem is FileInfo target)
            {
                EditFile(preview.Text,Path.GetRelativePath(folder,target.FullName));return;
            }
            if (result==ContentDialogResult.Primary && file!=null)
            {
                draft.AddSnapshot(file.Files[0]); RefreshFiles();
            }
        }
        catch(Exception ex) { Status.Text = ex.Message; }
    }
    private async void Calculator(object sender,RoutedEventArgs e)
    {
        try
        {
            if (await Confirm("打开计算器？","仅启动 Windows 计算器，不读取屏幕或发送按键。"))
                await global::Windows.System.Launcher.LaunchUriAsync(new Uri("calculator:"));
        }
        catch(Exception ex) { Status.Text = ex.Message; }
    }
    private static string SkillDir => Directory.CreateDirectory(Path.Combine(LocalSettings.Root,"Skills")).FullName;
    private async void ImportSkill(object sender,RoutedEventArgs e)
    {
        try
        {
            if (await Pick(".md") is not { } path) return;
            var item = new ComposerDraft(); item.AddTextFile(path);
            var file = item.Files[0];
            using (var writer = new StreamWriter(new FileStream(Path.Combine(SkillDir,file.DisplayName),FileMode.CreateNew))) writer.Write(file.Text);
            RefreshSkills();
        }
        catch(Exception ex) { StudioStatus.Text = ex.Message; }
    }
    private void RefreshSkills()
    {
        Skills.Children.Clear();
        foreach (var path in Directory.EnumerateFiles(SkillDir,"*.md"))
        {
            var button = new Button { Content = Path.GetFileNameWithoutExtension(path) + "  → 工作草稿" };
            button.Click += (_,_) =>
            {
                if (active != null) return;
                try { ShowConversation(true); if (working) { draft.AddTextFile(path); RefreshFiles(); } }
                catch(Exception ex) { Status.Text = ex.Message; }
            };
            Skills.Children.Add(button);
        }
    }
}
