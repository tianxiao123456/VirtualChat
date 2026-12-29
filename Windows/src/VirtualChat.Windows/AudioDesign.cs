using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using VirtualChat.Core;
using VirtualChat.Windows.Services;

namespace VirtualChat.Windows;

public sealed partial class MainWindow
{
    private ComboBox studioVoice=null!;
    private ToggleSwitch autoPlay=null!;
    private Button floatButton=null!;
    private Button generateButton=null!,interruptButton=null!;
    private Border captionCard=null!;
    private Grid callInput=null!,libraryPanel=null!;
    private StackPanel idleCall=null!;
    private TextBlock callTitle=null!,callInfo=null!,libraryCount=null!;
    private TextBox audioSearch=null!;
    private ToggleButton favoritesOnly=null!;
    private static Grid Split(UIElement first,FrameworkElement last)
    {
        var row=new Grid { ColumnSpacing=10 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width=new GridLength(1,GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width=GridLength.Auto });
        row.Children.Add(first); Grid.SetColumn(last,1);row.Children.Add(last);
        return row;
    }
    private void UpdateGenerate()
    {
        var busy=generation!=null;
        generateButton.IsEnabled=busy || !string.IsNullOrWhiteSpace(SpeechText.Text);
        generateButton.Content=busy?"停止":autoPlay.IsOn?"生成并播放":"生成音频";
    }
    private void BuildAudio()
    {
        var surfaceStack=new StackPanel { Spacing=21,Margin=new Thickness(0,14,0,4) };
        surfaceStack.Children.Add(Row(16,Mark(64),Label("让文字有声音。",27,true)));
        var editor=new StackPanel { Spacing=14 };
        var count=Label("0 / 6000 字",12); count.Foreground=quiet;
        editor.Children.Add(Split(Label("朗读文本",15,true),Row(12,Pill("导入文本",ImportText),count)));
        SpeechText=new TextBox { MaxLength=6000, AcceptsReturn=true, TextWrapping=TextWrapping.Wrap,
            MinHeight=150,MaxHeight=290,FontSize=16,BorderThickness=new Thickness(0),Background=Ink(0,0),
            Padding=new Thickness(3,8,3,8),PlaceholderText="写下想让她读出来的话…" };
        AutomationProperties.SetName(SpeechText,"朗读文本");
        editor.Children.Add(SpeechText);
        autoPlay=new ToggleSwitch { OnContent="",OffContent="",MinWidth=46,Width=46 };
        AutomationProperties.SetName(autoPlay,"生成后自动播放");
        editor.Children.Add(Split(Label("生成后自动播放"),autoPlay));
        studioVoice=new ComboBox { CornerRadius=new CornerRadius(14),FontSize=13 };
        foreach(var name in new[]{"Windows 本地语音","第二版 · e4","新版 · e6","自定义声线","Google Cloud","Gemini TTS","RVC"}) studioVoice.Items.Add(name);
        AutomationProperties.SetName(studioVoice,"声线版本");
        generateButton=Pill("生成并播放",(s,e)=>{if(generation!=null) Stop(s,e);else Speak(s,e);},true);
        generateButton.MinHeight=38;
        editor.Children.Add(Split(Row(8,Label("声线版本"),studioVoice,Tool("\uE713","声音与声库",VoiceSettings)),generateButton));
        surfaceStack.Children.Add(Card(editor,21,20));
        SpeechPanel=new ScrollViewer { Content=surfaceStack,Visibility=Visibility.Collapsed };
        StudioPanel.Children.Add(SpeechPanel);
        SpeechText.TextChanged+=(_,_)=>{count.Text=$"{SpeechText.Text.Length} / 6000 字";UpdateGenerate();};
        autoPlay.Toggled+=(_,_)=>{ if(ready && autoPlay.IsOn!=prefs.AutoPlay) { prefs=prefs with { AutoPlay=autoPlay.IsOn };Persist(); } UpdateGenerate(); };
        studioVoice.SelectionChanged+=(_,_)=>{
            if(!ready || studioVoice.SelectedIndex<0 || studioVoice.SelectedIndex==prefs.Voice)return;
            prefs=prefs with {Voice=studioVoice.SelectedIndex};Persist();
            StudioStatus.Text=prefs.Voice is 4 or 5?"Google 会接收朗读文本，可能产生费用。":"✓  已就绪";
        };

        CallPanel=new Grid { Visibility=Visibility.Collapsed, RowSpacing=10 };
        foreach(var height in new[]{GridLength.Auto,new GridLength(1,GridUnitType.Star),GridLength.Auto,GridLength.Auto})
            CallPanel.RowDefinitions.Add(new RowDefinition {Height=height});
        CallPanel.Children.Add(Split(Pill("当前陪聊 API  ⌄",(_,_)=>OpenSettings("连接")),Tool("\uE713","通话设置",(_,_)=>OpenSettings("语音通话"))));
        idleCall=new StackPanel { Spacing=8,VerticalAlignment=VerticalAlignment.Center,HorizontalAlignment=HorizontalAlignment.Center };
        var rings=new Grid();
        foreach(var size in new[]{174,144}) rings.Children.Add(new Border { Width=size,Height=size,CornerRadius=new CornerRadius(size/2),BorderBrush=line,BorderThickness=new Thickness(1) });
        rings.Children.Add(Mark(118));idleCall.Children.Add(rings);
        callTitle=Label("",23,true);
        var note=Label("语音通话",14);note.Foreground=quiet;
        var state=Label("●  准备就绪",12);state.Foreground=accent;
        foreach(var item in new[]{callTitle,note,state}) {item.HorizontalAlignment=HorizontalAlignment.Center;idleCall.Children.Add(item);}
        Grid.SetRow(idleCall,1);CallPanel.Children.Add(idleCall);
        Caption=new TextBlock { TextAlignment=TextAlignment.Center,FontSize=22,TextWrapping=TextWrapping.Wrap,IsTextSelectionEnabled=true,VerticalAlignment=VerticalAlignment.Center };
        Captions=new ScrollViewer { Content=Caption,MaxHeight=265,VerticalContentAlignment=VerticalAlignment.Center };
        captionCard=Card(Captions,28,24);captionCard.VerticalAlignment=VerticalAlignment.Center;
        captionCard.HorizontalAlignment=HorizontalAlignment.Center;captionCard.MinWidth=182;captionCard.MaxWidth=550;
        Grid.SetRow(captionCard,1);CallPanel.Children.Add(captionCard);
        CallConnect=new Button { Width=72,Height=72,CornerRadius=new CornerRadius(36),BorderThickness=new Thickness(0),Foreground=Ink(0xffffff) };
        CallConnect.Click+=ToggleCall;
        Muted=new ToggleButton {Content="静音",CornerRadius=new CornerRadius(18)};Muted.Click+=ToggleMute;
        interruptButton=Pill("打断",Interrupt);
        var tools=Row(18,Muted,CallConnect,interruptButton);
        floatButton=Tool("\uE8A7","悬浮字幕",(_,_)=>{if(bubbleWindow!=null)bubbleWindow.Close();else FloatingCaption();});
        tools.Children.Add(floatButton);tools.HorizontalAlignment=HorizontalAlignment.Center;
        Grid.SetRow(tools,2);CallPanel.Children.Add(tools);
        callInfo=Label("",12);callInfo.Foreground=quiet;callInfo.TextAlignment=TextAlignment.Center;
        callInfo.TextWrapping=TextWrapping.Wrap;callInfo.Margin=new Thickness(0,0,0,6);
        Grid.SetRow(callInfo,3);CallPanel.Children.Add(callInfo);
        CallText=new TextBox { PlaceholderText="输入文字也可以继续通话",CornerRadius=new CornerRadius(16) };
        CallText.KeyDown+=CallKey;
        callInput=Split(CallText,Pill("发送",CallSend,true));Grid.SetRow(callInput,3);CallPanel.Children.Add(callInput);
        StudioPanel.Children.Add(CallPanel);

        libraryPanel=new Grid { RowSpacing=12 };
        libraryPanel.RowDefinitions.Add(new RowDefinition {Height=GridLength.Auto});
        libraryPanel.RowDefinitions.Add(new RowDefinition {Height=new GridLength(1,GridUnitType.Star)});
        audioSearch=new TextBox { PlaceholderText="搜索音频",CornerRadius=new CornerRadius(16) };
        libraryCount=Label("",12);libraryCount.Foreground=quiet;
        favoritesOnly=new ToggleButton { Content="★  收藏",CornerRadius=new CornerRadius(16) };
        libraryPanel.Children.Add(Split(audioSearch,Row(12,libraryCount,favoritesOnly,Tool("\uE838","收藏或取消收藏",Favorite))));
        Library=new ListView();Library.SelectionChanged+=PlayItem; Grid.SetRow(Library,1);
        libraryPanel.Children.Add(Library);StudioPanel.Children.Add(libraryPanel);
        audioSearch.TextChanged+=(_,_)=>ListAudio();favoritesOnly.Click+=(_,_)=>ListAudio();
    }
    private void CallState()
    {
        callTitle.Text=Character;
        callInfo.Text="本机语音识别 · 听写文本会发送给当前服务\n"+new Uri(config.BaseURL).Host+"  ·  "+
            (ApiPolicy.ValidModel(prefs.CallModel)?prefs.CallModel:ApiPolicy.ValidModel(config.Model)?config.Model:"未选择模型");
        idleCall.Visibility=callInfo.Visibility=connected?Visibility.Collapsed:Visibility.Visible;
        captionCard.Visibility=floatButton.Visibility=Captions.Visibility=callInput.Visibility=Muted.Visibility=interruptButton.Visibility=Volume.Visibility=connected?Visibility.Visible:Visibility.Collapsed;
        if(Root.XamlRoot!=null)Enter(connected?Captions:idleCall,460);
        CallConnect.Content=Symbol(connected?"\uE778":"\uE717",28);
        CallConnect.Background=Ink(connected?0xdd4141:0x2eb663);
        AutomationProperties.SetName(CallConnect,connected?"挂断":"开始通话");
    }
    private void Favorite(object sender,RoutedEventArgs e)
    {
        if(Library.SelectedItem is not string file) {StudioStatus.Text="请先选择音频。";return;}
        var files=prefs.Favorites.ToHashSet();
        if(!files.Add(file))files.Remove(file);
        prefs=prefs with {Favorites=files.ToArray()};Persist();
        StudioStatus.Text=files.Contains(file)?"已收藏":"已取消收藏";
        ListAudio();
    }
    private void ListAudio()
    {
        try
        {
            var files=Directory.EnumerateFiles(SpeechService.Library,"*.wav").Select(f=>Path.GetFileName(f))
                .Where(f=>f.Contains(audioSearch.Text.Trim(),StringComparison.OrdinalIgnoreCase) && (favoritesOnly.IsChecked!=true || prefs.Favorites.Contains(f)))
                .OrderDescending().ToArray();
            libraryCount.Text=$"{files.Length} 条音频";
            Library.ItemsSource=files;
            if(files.Length==0) StudioStatus.Text="没有符合条件的音频。";
            else if(StudioStatus.Text=="没有符合条件的音频。")StudioStatus.Text="选择音频开始播放";
        }
        catch(Exception ex){StudioStatus.Text=ex.Message;}
    }
}
