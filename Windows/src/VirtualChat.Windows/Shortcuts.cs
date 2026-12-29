using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using global::Windows.System;
using global::Windows.UI.Core;
using VirtualChat.Core;

namespace VirtualChat.Windows;
public sealed partial class MainWindow
{
    private readonly List<ComboBox> shortcutChoices=[];
    private static readonly string[] shortcutTitles=["发送消息或生成语音","新建对话","打开设置","语音输入","停止当前任务","浏览项目文件","工作区设置","切换外观","对话操作"];
    private StackPanel ShortcutEditor()
    {
        var list=new StackPanel {Spacing=8};
        string[] keys=["Enter",",",".",.."ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".Select(c=>c.ToString())];
        string[] available=["关闭",..new[]{"Ctrl+","Ctrl+Shift+","Ctrl+Alt+"}.SelectMany(mod=>keys.Where(key=>mod!="Ctrl+" || !"ACFVWXZSP".Contains(key)).Select(key=>mod+key))];
        foreach(var title in shortcutTitles)
        {
            var choice=new ComboBox {ItemsSource=available,Width=166};
            shortcutChoices.Add(choice);list.Children.Add(Split(Label(title),choice));
        }
        list.Children.Add(Pill("恢复默认",(_,_)=>FillShortcuts(new Preferences())));
        return list;
    }
    private void FillShortcuts(Preferences value)
    {
        for(int i=0;i<shortcutChoices.Count;i++)shortcutChoices[i].SelectedItem=value.Shortcuts[i];
    }
    private string[] ReadShortcuts()
    {
        var values=shortcutChoices.Select(box=>box.SelectedItem as string??"关闭").ToArray();
        if(values.Where(s=>s!="关闭").GroupBy(s=>s).Any(g=>g.Count()>1))throw new ArgumentException("有重复的快捷键，请修改后再保存。");
        return values;
    }
    private void HandleShortcut(object sender,KeyRoutedEventArgs e)
    {
        if(guide!=null)return;
        if(e.Key==VirtualKey.Escape)
        {
            if(settingsSheet.Visibility==Visibility.Visible) CloseSettings(false);
            else if(connected)EndCall();else Stop(this,e);
            e.Handled=true;return;
        }
        bool Down(VirtualKey key)=>Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);
        if(!Down(VirtualKey.Control))return;
        if(e.Key==VirtualKey.F && !Down(VirtualKey.Shift) && !Down(VirtualKey.Menu))
        {
            (settingsSheet.Visibility==Visibility.Visible?SettingsQuery:currentRoute=="audio"?audioSearch:currentRoute=="extensions"?pluginSearch:SearchBox).Focus(FocusState.Keyboard);
            e.Handled=true;return;
        }
        if(settingsSheet.Visibility==Visibility.Visible)return;
        var key=(int)e.Key switch {188=>",",190=>".",13=>"Enter",>=48 and <=57 or >=65 and <=90=>((char)e.Key).ToString(),_=>""};
        if(key=="")return;
        var binding="Ctrl+"+(Down(VirtualKey.Shift)?"Shift+":"")+(Down(VirtualKey.Menu)?"Alt+":"")+key;
        switch(Array.IndexOf(prefs.Shortcuts,binding))
        {
            case 0 when ChatPanel.Visibility==Visibility.Visible:SendMessage(this,e);break;
            case 0 when currentRoute=="tts" && generateButton.IsEnabled && generation==null:Speak(this,e);break;
            case 1:NewConversation(this,e);break;
            case 2:OpenSettings("");break;
            case 3 when ChatPanel.Visibility==Visibility.Visible:Dictate(this,e);break;
            case 4:if(connected)Interrupt(this,e);else Stop(this,e);break;
            case 5 when currentRoute=="work":Browse(this,e);break;
            case 6:OpenSettings("工作区");break;
            case 7:Theme.SelectedIndex=Root.ActualTheme==ElementTheme.Dark?1:2;break;
            case 8 when ChatPanel.Visibility==Visibility.Visible:Actions.Flyout.ShowAt(Actions);break;
            default:return;
        }
        e.Handled=true;
    }
}
