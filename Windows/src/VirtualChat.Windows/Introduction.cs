using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using VirtualChat.Core;
using VirtualChat.Windows.Services;
using global::Windows.Foundation;

namespace VirtualChat.Windows;
public sealed partial class MainWindow
{
    private Grid? guide;
    private int stage;
    private string draftBase="",draftModel="";
    private void Introduction(int index)
    {
        if(guide!=null)Root.Children.Remove(guide);
        stage=index;
        if(index>=5)
        {
            guide=null;prefs=prefs with {Introduced=true};Persist();Localize();ShowConversation(false);
            return;
        }
        string[] titles=["欢迎初次使用","让文字有声音","连接你的模型","赋予工作能力","欢迎使用"];
        string[] subtitles=["几步简单的设置，即可进入 VirtualChat。","安装声库，打开朗读和语音通话的能力。","填写服务商信息，在这里完成 API 配置。","由你选择要开放的能力，授权始终可以撤回。","VirtualChat"];
        bool dark=Root.ActualTheme==ElementTheme.Dark;
        var backdrop=Ink(dark?0x121412:0xfbfcfa);
        guide=new Grid {Background=backdrop,Padding=new Thickness(30,24,30,24)};
        guide.RowDefinitions.Add(new RowDefinition {Height=GridLength.Auto});
        guide.RowDefinitions.Add(new RowDefinition());
        guide.RowDefinitions.Add(new RowDefinition {Height=GridLength.Auto});
        Grid.SetColumnSpan(guide,2);Root.Children.Add(guide);
        PaintField(guide,index,dark);
        var choice=new ComboBox {ItemsSource=names,SelectedIndex=Array.IndexOf(codes,prefs.Language),CornerRadius=new CornerRadius(16)};
        choice.SelectionChanged+=(_,_)=>{if(choice.SelectedIndex>=0 && codes[choice.SelectedIndex]!=prefs.Language){
            prefs=prefs with {Language=codes[choice.SelectedIndex]};Introduction(index);}};
        var skip=Pill(L("暂不设置"),(_,_)=>FinishGuide());Bare(skip);
        guide.Children.Add(Split(choice,skip));
        var stack=new StackPanel {MaxWidth=500,Spacing=13,VerticalAlignment=VerticalAlignment.Center,Padding=new Thickness(6,8,6,8)};
        TextBlock Center(string value,double size,bool bold=false)
        {
            var b=Label(L(value),size,bold);b.TextAlignment=TextAlignment.Center;b.TextWrapping=TextWrapping.Wrap;
            b.HorizontalAlignment=HorizontalAlignment.Center;stack.Children.Add(b);return b;
        }

        var heading=Center(titles[index],index is 0 or 4?61:49,true);
        heading.CharacterSpacing=-23;heading.FontWeight=Microsoft.UI.Text.FontWeights.Black;
        var subtitle=Center(subtitles[index],15);subtitle.Foreground=quiet;
        var message=Label("",12);message.TextWrapping=TextWrapping.Wrap;message.Foreground=accent;
        Action next=()=>{if(index==4)FinishGuide();else Introduction(index+1);};
        if(index==0)Center("你的本机 AI 伙伴",13,true).Foreground=accent;
        if(index==1)
        {
            var installed=Directory.Exists(Path.Combine(LocalSettings.Root,"Viridis-v1"));
            var install=Pill(L("安装"),async (_,_)=>{
                try
                {
                    if(await Pick(".zip") is not {} file)return;
                    message.Text="正在校验…";
                    await Studio.InstallVoice(file,LocalSettings.Root,CancellationToken.None);
                    message.Text=L("本地声库已就绪");RefreshNavigation();
                }catch(Exception ex){message.Text=ex.Message;}
            });
            install.IsEnabled=!installed;
            stack.Children.Add(Card(Split(Label(L(installed?"本地声库已就绪":"GPT-SoVITS 本地声库"),15,true),install)));
            stack.Children.Add(Pill(L("下载独立声库"),async (_,_)=>{
                try {await global::Windows.System.Launcher.LaunchUriAsync(new Uri("https://github.com/tianxiao123456/VirtualChat/releases/tag/voicebank-viridis-v1"));}
                catch(Exception ex){message.Text=ex.Message;}
            }));
        }
        if(index==2)
        {
            var address=new TextBox {Header="Base URL",Text=draftBase.Length==0?config.BaseURL:draftBase};
            var model=new TextBox {Header=L("模型 ID"),Text=draftModel.Length==0?config.Model:draftModel};
            var key=new PasswordBox {Header="API Key"};
            var providers=new ComboBox {ItemsSource=new[]{"OpenAI","DeepSeek","Grok","Ollama","Anthropic"},PlaceholderText=L("选择 API 服务商")};
            providers.SelectionChanged+=(_,_)=>{if(providers.SelectedIndex>=0){address.Text=new[]{"https://api.openai.com/v1","https://api.deepseek.com/v1","https://api.x.ai/v1","http://127.0.0.1:11434/v1","https://api.anthropic.com/v1"}[providers.SelectedIndex];model.Text="";}};
            address.TextChanging+=(_,_)=>{draftBase=address.Text;key.Password="";};
            model.TextChanging+=(_,_)=>draftModel=model.Text;
            foreach(var field in new Control[]{providers,address,model,key})field.CornerRadius=new CornerRadius(10);
            stack.Children.Add(Card(new StackPanel {Spacing=6,Children={providers,address,model,key}}));
            next=()=>{
                if(model.Text.Trim().Length>0 || key.Password.Length>0)
                {
                    var candidate=new ApiSettings(address.Text.Trim(),model.Text.Trim());
                    settingsStore.Save(candidate,key.Password);config=candidate;ListProfiles();
                }
                key.Password="";Introduction(3);
            };
        }
        if(index==3)
        {
            var mic=Pill(L("麦克风"),async (_,_)=>{try{await global::Windows.System.Launcher.LaunchUriAsync(new Uri("ms-settings:privacy-microphone"));}catch(Exception ex){message.Text=ex.Message;}});
            stack.Children.Add(Card(Split(Label(L("语音识别"),15,true),mic)));
            stack.Children.Add(Card(Split(Label(L("工作区"),15,true),Pill(L("选择项目"),ChooseFolder))));
        }
        stack.Children.Add(message);
        var advance=Pill(L(index switch {0=>"开始设置",2=>"保存并继续",4=>"进入应用",_=>"下一步"}),(_,_)=>{try{next();}catch(Exception ex){message.Text=ex.Message;}},true);
        advance.Background=Ink(dark?0xffffff:0x000000);advance.Foreground=Ink(dark?0:0xffffff);
        advance.FontSize=15;advance.Padding=new Thickness(24,12,24,12);advance.CornerRadius=new CornerRadius(25);
        advance.HorizontalAlignment=HorizontalAlignment.Center;advance.MinHeight=40;advance.MinWidth=142;
        stack.Children.Add(advance);
        var viewport=new ScrollViewer { Content=stack,HorizontalContentAlignment=HorizontalAlignment.Center,VerticalContentAlignment=VerticalAlignment.Center };
        Grid.SetRow(viewport,1);guide.Children.Add(viewport);
        var dots=Row(7);
        for(int i=0;i<5;i++)dots.Children.Add(new Border {Background=i==index?accent:line,Width=i==index?25:6,Height=6,CornerRadius=new CornerRadius(3)});
        var back=Pill(L("返回"),(_,_)=>Introduction(index-1));Bare(back);back.Visibility=index==0?Visibility.Collapsed:Visibility.Visible;
        var footer=Split(dots,Row(8,back,Label($"{index+1} / 5",12)));
        Grid.SetRow(footer,2);guide.Children.Add(footer);
        if(index==4){footer.Visibility=Visibility.Collapsed;guide.Tapped+=(_,_)=>FinishGuide();}
        foreach(var body in stack.Children.OfType<FrameworkElement>().Skip(2))Enter(body,760,110,.28,.89,.20,1);
        Enter(subtitle,650,45,.23,1,.32,1);
        Enter(heading,780,72,.19,1,.22,1);
    }
}
