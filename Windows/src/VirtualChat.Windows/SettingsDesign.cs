using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using VirtualChat.Core;
using VirtualChat.Windows.Services;

namespace VirtualChat.Windows;

public sealed partial class MainWindow
{
    private readonly List<(string Title,string Terms,StackPanel Form,Button Tab)> settingsTabs=[];
    private readonly TextBox profileBox = new() { Header="个人资料 · 随陪聊发送",AcceptsReturn=true,TextWrapping=TextWrapping.Wrap,MaxLength=3000 };
    private readonly TextBox nameBox = new() { Header="角色名称",MaxLength=40 };
    private readonly ComboBox zoneBox = new() { Header="时区",HorizontalAlignment=HorizontalAlignment.Stretch };
    private readonly ToggleSwitch streamReply=new(){Header="使用流式回复",IsOn=true};
    private readonly ToggleSwitch nightMute = new() { Header="夜间自动静音" };
    private readonly Slider opacityBar = new() { Header="背景透明度 (%)", Minimum=4,Maximum=28,StepFrequency=1 };
    private readonly CheckBox fillImage = new() { Content="全幅背景" };
    private readonly TextBlock settingTitle = Label("连接",17,true);
    private readonly TextBox tintBox = new() { Header="色调 · #RRGGBB，留空恢复默认",MaxLength=7 };
    private readonly Grid settingsSheet = new() { Visibility=Visibility.Collapsed };
    private readonly List<TimeZoneInfo> zones=TimeZoneInfo.GetSystemTimeZones().ToList();
    private readonly List<Button> markChoices=[];
    private int pendingMark;
    private string returnRoute="chat";
    private Preferences? originalSettings;
    private string selectedSection="连接";
    private bool filling;

    private void BuildSettings(StackPanel previous)
    {
        previous.Children.Clear();
        var nav = new StackPanel { Spacing=3, Padding=new Thickness(10,6,10,16) };
        var forms = new StackPanel { Spacing=12,Padding=new Thickness(20,8,20,20) };
        void Group(string title)
        {
            var header=Label(title,11,true);header.Foreground=quiet;header.Margin=new Thickness(9,12,0,3);
            nav.Children.Add(header);
        }
        void StyleFields(Panel panel)
        {
            foreach(var child in panel.Children)
            {
                if(child is Panel nested)StyleFields(nested);
                else if(child is Button b && b.Content is string)
                {
                    b.CornerRadius=new CornerRadius(15);b.Background=hover;b.BorderBrush=line;
                    b.FontSize=13;b.Padding=new Thickness(12,5,12,5);
                }
                else if(child is Control field && field is TextBox or PasswordBox or ComboBox)
                {
                    field.CornerRadius=new CornerRadius(10);field.BorderThickness=new Thickness(1);
                    field.BorderBrush=line;field.Background=hover;field.FontSize=13;
                }
            }
        }
        void Add(string title,string glyph,string terms, StackPanel body)
        {
            var b=new Button { Content=Row(9,Symbol(glyph,15),Label(title,13,true)),Height=30,HorizontalAlignment=HorizontalAlignment.Stretch,HorizontalContentAlignment=HorizontalAlignment.Left };
            Bare(b);b.Padding=new Thickness(11,0,6,0);
            b.Click+=(_,_)=>{selectedSection=title;SettingsQuery.Text="";ApplyFilter("");SettingsPanel.ChangeView(null,0,null,true);};
            settingsTabs.Add((title,title+" "+terms,body,b));
            nav.Children.Add(b);
            body.Padding=new Thickness(14);body.Background=hover;body.CornerRadius=new CornerRadius(13);
            body.Spacing=11;body.Visibility=Visibility.Collapsed;
            if(body.Children.Count>0 && body.Children[0] is TextBlock {FontSize:18})body.Children.RemoveAt(0);
            StyleFields(body);
            forms.Children.Add(body);
        }
        StackPanel Fields(params UIElement[] fields)
        {
            var panel=new StackPanel();
            foreach(var item in fields) panel.Children.Add(item);
            return panel;
        }
        Group("应用设置");
        Add("通用","\uE713","本机 存储 目录 数据",Fields(Label("VirtualChat   2.6.13",16,true),languagesMenu,reduceMotion,
            Pill("回看首次引导",(_,_)=>{CloseSettings(false);Introduction(0);}),
            new TextBlock { Text=LocalSettings.Root,TextWrapping=TextWrapping.Wrap,IsTextSelectionEnabled=true },
            Pill("打开本地数据目录",async (_,_)=>{try {await global::Windows.System.Launcher.LaunchFolderPathAsync(LocalSettings.Root);} catch(Exception ex){OptionStatus.Text=ex.Message;}})));
        ConnectionGroup.Children.Add(streamReply);
        Add("连接","\uE71B","模型 API 服务 Base URL ID Key 密钥 地址 model",ConnectionGroup);
        Add("用量统计","\uE9D2","今日 累积 Token 服务商 明细",UsageGroup);
        zoneBox.Items.Add("设备当前时区");
        foreach (var zone in zones) zoneBox.Items.Add(zone.DisplayName);
        AppearanceGroup.Children.Insert(2,zoneBox);
        AppearanceGroup.Children.Insert(3,Label("每天按当地时间 07:30 切换白天，18:00 切换黑夜。",11));
        var marksGrid=new Grid { RowSpacing=6,ColumnSpacing=6 };
        for(int c=0;c<5;c++) marksGrid.ColumnDefinitions.Add(new ColumnDefinition());
        marksGrid.RowDefinitions.Add(new RowDefinition());marksGrid.RowDefinitions.Add(new RowDefinition());
        for(int i=0;i<markNames.Length;i++)
        {
            int id=i;
            var title=Label(markNames[i],10,true);title.HorizontalAlignment=HorizontalAlignment.Center;
            var b=new Button { Content=new StackPanel { Spacing=4,Children={Mark(33,i),title} },HorizontalAlignment=HorizontalAlignment.Stretch,CornerRadius=new CornerRadius(13),BorderThickness=new Thickness(2),Padding=new Thickness(3,6,3,6) };
            b.Click+=(_,_)=>SelectMark(id);
            markChoices.Add(b); Grid.SetColumn(b,i%5);Grid.SetRow(b,i/5);marksGrid.Children.Add(b);
        }
        AppearanceGroup.Children.Insert(4,Label("界面图标",14,true));
        AppearanceGroup.Children.Insert(5,marksGrid);
        AppearanceGroup.Children.Add(fillImage);AppearanceGroup.Children.Add(opacityBar);
        foreach(var image in new[]{"official-standing.png","casual-portrait.png"})
        {
            var path=Path.Combine(AppContext.BaseDirectory,"Personal",image);
            if(File.Exists(path))AppearanceGroup.Children.Add(Pill(image.StartsWith("official")?"全身立绘":"便服半身",(_,_)=>{prefs=prefs with {Background=path};ShowPaths();}));
        }
        Add("外观","\uE790","日夜模式 浅色 深色 时区 主题 背景 图标",AppearanceGroup);
        tintBox.TextChanged+=(_,_)=>PreviewTint();
        var colors=Row(9);
        foreach(int color in new[]{0xa6ca94,0x5db8b0,0x81aaff,0xd6a0ef,0xf09293,0xe6bc79})
        {
            var b=new Button { Width=32,Height=32,CornerRadius=new CornerRadius(16),Background=Ink(color),BorderBrush=line };
            b.Click+=(_,_)=>tintBox.Text=$"#{color:X6}";colors.Children.Add(b);
        }
        Add("界面色调","\uE2B1","颜色 自定义",Fields(colors,tintBox,Pill("恢复默认",(_,_)=>tintBox.Text="")));
        Add("快捷键","\uE765","键盘 操作",ShortcutEditor());
        Group("陪聊");
        MemoryGroup.Children.Remove(Persona);
        Add("人设","\uE77B","提示词 角色",Fields(nameBox,Persona));
        Add("个人资料","\uE779","个人信息",Fields(profileBox));
        BuildRecall();
        Add("长期记忆","\uE8F1","陪聊 会话摘要 偏好 memory",MemoryGroup);
        Group("声音");
        VoiceGroup.Children.Remove(Recognizer);VoiceGroup.Children.Remove(CloudVoice);VoiceGroup.Children.Remove(CloudKey);
        BuildRvc();VoiceGroup.Children.Add(nightMute);
        Add("声音与声库","\uE9D9","语音 CPU GPU CUDA 参考 模型 自定义 安装",VoiceGroup);
        Add("语音合成服务","\uE767","Google TTS 云端",Fields(geminiModel,geminiVoice,geminiStyle,geminiKey,CloudVoice,CloudKey,cloudProject,oauthToken,new TextBlock { Text="在声音与声库中选择 Google Cloud 或 Gemini TTS 后，朗读文字会发送给 Google，可能产生费用。",TextWrapping=TextWrapping.Wrap }));
        Add("语音识别","\uE720","听写 麦克风",Fields(Recognizer,Pill("Windows 麦克风权限",async (_,_)=>{try {await global::Windows.System.Launcher.LaunchUriAsync(new Uri("ms-settings:privacy-microphone"));}catch(Exception ex){OptionStatus.Text=ex.Message;}})));
        ConnectionGroup.Children.Remove(CallModel);
        Add("语音通话","\uE717","通话模型",Fields(CallModel,callAgent,duplex,denoise,recheck,floating,latency,Label("静音时仍可输入文字继续通话。")));
        Group("工作");
        WorkspaceGroup.Children.Add(workAgent);
        WorkspaceGroup.Children.Add(new TextBlock {Text="仅处理已批准的请求。允许选择应用窗口、浏览网页、查看 Git、调用插件或在 Windows Sandbox 运行项目脚本。操作和发送结果分别确认。",TextWrapping=TextWrapping.Wrap});
        Add("工作区","\uE821","本地记录 项目 workspace",WorkspaceGroup);
        forms.Children.Add(NoSettings);
        SettingsPanel.Content=forms;
        SettingsPanel.Visibility=Visibility.Collapsed;
        SettingsQuery.Margin=new Thickness(12,12,12,0);
        var left=new Grid { Background=rail };
        left.RowDefinitions.Add(new RowDefinition { Height=GridLength.Auto });
        left.RowDefinitions.Add(new RowDefinition());
        left.Children.Add(SettingsQuery);
        var listings=new ScrollViewer { Content=nav };
        Grid.SetRow(listings,1);left.Children.Add(listings);
        var right=new Grid { Background=toolbar };
        right.RowDefinitions.Add(new RowDefinition{Height=new GridLength(60)});
        right.RowDefinitions.Add(new RowDefinition());
        var heading=Row(10,Mark(30),settingTitle);heading.Margin=new Thickness(22,0,0,0);
        right.Children.Add(heading);
        Grid.SetRow(SettingsPanel,1);right.Children.Add(SettingsPanel);
        var save=Pill("保存",SaveAndReturn,true);
        var buttons=Row(8,Pill("取消",(_,_)=>CloseSettings(false)),save);buttons.HorizontalAlignment=HorizontalAlignment.Right;
        var bottom=new Grid { Background=toolbar, BorderBrush=line, BorderThickness=new Thickness(0,1,0,0),Padding=new Thickness(18,8,18,8) };
        OptionStatus.Margin=new Thickness(0,0,168,0);OptionStatus.VerticalAlignment=VerticalAlignment.Center;
        bottom.Children.Add(OptionStatus);bottom.Children.Add(buttons);
        var sheet=new Grid { Background=surface,CornerRadius=new CornerRadius(23),MaxWidth=820,MaxHeight=610,BorderThickness=new Thickness(1),BorderBrush=line };
        sheet.ColumnDefinitions.Add(new ColumnDefinition { Width=new GridLength(192) });sheet.ColumnDefinitions.Add(new ColumnDefinition());
        sheet.RowDefinitions.Add(new RowDefinition());sheet.RowDefinitions.Add(new RowDefinition{Height=new GridLength(60)});
        Grid.SetColumn(right,1);Grid.SetRow(bottom,1);Grid.SetColumnSpan(bottom,2);
        sheet.Children.Add(left);sheet.Children.Add(right);sheet.Children.Add(bottom);
        settingsSheet.Background=Ink(0,72);settingsSheet.Children.Add(sheet); Grid.SetColumnSpan(settingsSheet,2);
        Root.Children.Add(settingsSheet);
    }
    private void ApplyFilter(string query)
    {
        bool searching=!string.IsNullOrWhiteSpace(query);
        settingTitle.Text=L(searching?"搜索设置":selectedSection);
        bool found=false;
        foreach(var tab in settingsTabs)
        {
            bool match=searching?ComposerDraft.Matches(query,tab.Terms+" "+L(tab.Title)):tab.Title==selectedSection;
            tab.Tab.Visibility=!searching || match ? Visibility.Visible:Visibility.Collapsed;
            tab.Tab.Background=match ? Ink(0x3078e5,50):Ink(0,0);
            tab.Form.Visibility=match?Visibility.Visible:Visibility.Collapsed;
            found|=match;
        }
        NoSettings.Visibility=found?Visibility.Collapsed:Visibility.Visible;
    }
    private void SelectMark(int n)
    {
        pendingMark=n;
        for(int i=0;i<markChoices.Count;i++) {markChoices[i].BorderBrush=i==n?accent:line;markChoices[i].Background=i==n?userColor:hover;}
    }
    private void FillOptions()
    {
        filling=true;
        try
        {
            nameBox.Text=prefs.Name;profileBox.Text=prefs.Profile;fillImage.IsChecked=prefs.Fill;opacityBar.Value=prefs.Opacity*100;
            tintBox.Text=prefs.Tint is int n?$"#{n:X6}":"";
            autoMemory.IsOn=prefs.AutoMemory;allowRecall.IsOn=prefs.RecallScopes.Contains(RecallScope);
            allowRecall.Header=$"允许 {config.Account} · {new Uri(config.BaseURL).Host} 使用自动记忆";
            recallPreview.Text=ReadRecall(null);
            languagesMenu.SelectedIndex=Math.Max(0,Array.IndexOf(codes,prefs.Language));reduceMotion.IsChecked=prefs.ReduceMotion;
            FillShortcuts(prefs);SelectMark(prefs.Mark);
            zoneBox.SelectedIndex=1+zones.FindIndex(x=>x.Id==prefs.TimeZone);
            workAgent.IsOn=prefs.WorkAgent;callAgent.IsOn=prefs.CallAgent;
            duplex.IsOn=prefs.Duplex;denoise.IsOn=prefs.Denoise;recheck.IsOn=prefs.Recheck;floating.IsOn=prefs.FloatCall;
            nightMute.IsOn=prefs.NightMute;
            Persona.Text=prefs.Persona;MemoryText.Text=prefs.Memory;Theme.SelectedIndex=prefs.Theme;UseSummary.IsOn=prefs.Summary;
            Voice.SelectedIndex=prefs.Voice; Device.SelectedIndex=prefs.Device;Recognizer.SelectedIndex=Math.Max(0,Array.IndexOf(languages,prefs.Recognizer));
            geminiKey.Password=oauthToken.Password="";geminiModel.Text=prefs.GeminiModel;geminiVoice.Text=prefs.GeminiVoice;
            geminiStyle.Text=prefs.GeminiStyle;cloudProject.Text=prefs.CloudProject;
            CloudKey.Password="";CloudVoice.Text=prefs.CloudVoice;Transcript.Text=prefs.Transcript;
            FillConnection(config);
            OptionStatus.Text="";SettingsStatus.Text="";
            ShowPaths();
        }
        finally { filling=false; }
    }
    private void CloseSettings(bool save)
    {
        if(!save && originalSettings!=null) { prefs=originalSettings;FillOptions();Recolor();ApplyTheme(); }
        originalSettings=null;
        settingsSheet.Visibility=SettingsPanel.Visibility=Visibility.Collapsed;
        ApiKey.Password=geminiKey.Password=oauthToken.Password=CloudKey.Password="";
        if(returnRoute is "chat" or "work") ShowConversation(returnRoute=="work"); else OpenStudio(returnRoute);
    }
    private void SaveAndReturn(object sender,RoutedEventArgs e)
    {
        try
        {
            var tint=tintBox.Text.Trim().TrimStart('#');
            if(tint.Length!=0 && (tint.Length!=6 || !int.TryParse(tint,System.Globalization.NumberStyles.HexNumber,null,out _)))
                throw new ArgumentException("色调应为 6 位十六进制颜色。");
            if(active!=null) throw new InvalidOperationException("请先等待当前回复完成。");
            var shortcuts=ReadShortcuts();
            var scopes=prefs.RecallScopes.ToHashSet();
            if(allowRecall.IsOn)scopes.Add(RecallScope);else scopes.Remove(RecallScope);
            var next=Connection();
            if (next.Model.Length>0 || ApiKey.Password.Length>0 || config.Model.Length>0)
            {
                settingsStore.Save(next,ApiKey.Password);
                config=next;ListProfiles();
            }
            prefs=prefs with { Language=codes[Math.Max(0,languagesMenu.SelectedIndex)],ReduceMotion=reduceMotion.IsChecked==true,AutoMemory=autoMemory.IsOn,RecallScopes=scopes.ToArray(),Shortcuts=shortcuts, Name=nameBox.Text.Trim(), Profile=profileBox.Text, Mark=pendingMark,
                TimeZone=zoneBox.SelectedIndex>0 ? zones[zoneBox.SelectedIndex-1].Id:"",
                Tint=tint.Length==0?null:Convert.ToInt32(tint,16), Fill=fillImage.IsChecked==true,
                WorkAgent=workAgent.IsOn,CallAgent=callAgent.IsOn,Denoise=denoise.IsOn,Recheck=recheck.IsOn,FloatCall=floating.IsOn,Duplex=duplex.IsOn,Opacity=opacityBar.Value/100, Theme=Theme.SelectedIndex,NightMute=nightMute.IsOn,
                WorkModel=WorkModel.Text.Trim(),CallModel=CallModel.Text.Trim(),
                Persona=Persona.Text,Memory=MemoryText.Text,Summary=UseSummary.IsOn,
                GeminiModel=geminiModel.Text.Trim(),GeminiVoice=geminiVoice.Text.Trim(),GeminiStyle=geminiStyle.Text,CloudProject=cloudProject.Text.Trim(),Voice=Voice.SelectedIndex,Device=Device.SelectedIndex,Transcript=Transcript.Text,
                Recognizer=languages[Recognizer.SelectedIndex],CloudVoice=CloudVoice.Text.Trim(),Volume=(int)Volume.Value };
            settingsStore.StoreKey("gemini-tts",geminiKey.Password);
            settingsStore.StoreKey("google-oauth",oauthToken.Password);
            settingsStore.StoreKey("google-cloud",CloudKey.Password);
            settingsStore.Save(prefs); Localize();ApplyTheme();Recolor();ShowPaths();CloseSettings(true);
        }
        catch(Exception ex) { OptionStatus.Text=ex.Message; }
    }
}
