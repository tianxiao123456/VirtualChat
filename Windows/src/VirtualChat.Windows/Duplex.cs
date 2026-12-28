using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using VirtualChat.Core;
using VirtualChat.Windows.Services;

namespace VirtualChat.Windows;
public sealed partial class MainWindow
{
    private readonly ToggleSwitch denoise=new(){Header="RNNoise 本机降噪"};
    private readonly ToggleSwitch recheck=new(){Header="低置信度语音二次复核"};
    private readonly ToggleSwitch duplex=new(){Header="全双工收音与自动插话 · 建议使用耳机"};
    private readonly ToggleSwitch floating=new(){Header="通话悬浮字幕"};
    private Window? bubbleWindow;
    private TextBlock? floatingText;
    private CancellationTokenSource? capture;
    private string spoken="",lastPhrase="";
    private DateTimeOffset echoUntil,speechEndpoint;
    private readonly TextBlock latency=Label("尚未测量",12);
    private bool measured;
    private void CaptureStop(){capture?.Cancel();capture=null;}
    private async void StartCapture()
    {
        CaptureStop();
        if(!connected || !prefs.Duplex || Muted.IsChecked==true)return;
        using var request=new CancellationTokenSource();
        capture=request;
        try
        {
            await LiveCapture.Run(prefs,(words,end)=>{
                if(request.IsCancellationRequested || !connected || Muted.IsChecked==true)return;
                if((spoken.Length>0 || end<echoUntil) && SpeechGate.Echo(words,lastPhrase+spoken))return;
                speechEndpoint=end;BeginTurn(words,true);
            },request.Token);
        }
        catch(Exception ex)
        {
            if(!request.IsCancellationRequested && connected){Muted.IsChecked=true;StudioStatus.Text="麦克风不可用，已转为文字通话。"+ex.Message;}
        }
        finally {if(capture==request)capture=null;}
    }
    private void FloatingCaption()
    {
        if(!connected || bubbleWindow!=null)return;
        var w=bubbleWindow=new Window {Title="VirtualChat · 通话"};
        var presenter=(OverlappedPresenter)w.AppWindow.Presenter;
        presenter.SetBorderAndTitleBar(false,false);
        presenter.IsAlwaysOnTop=true;presenter.IsResizable=false;
        var display=DisplayArea.GetFromWindowId(w.AppWindow.Id,DisplayAreaFallback.Primary).WorkArea;
        var scale=Root.XamlRoot.RasterizationScale;
        int width=(int)Math.Min(display.Width,410*scale),height=(int)(90*scale);
        w.AppWindow.MoveAndResize(new global::Windows.Graphics.RectInt32(display.X+display.Width-width-16,display.Y+display.Height-height-24,width,height));
        floatingText=Label(Caption.Text,14,true);floatingText.MaxLines=3;floatingText.TextWrapping=TextWrapping.Wrap;
        var mark=Mark(36,prefs.Mark);
        mark.PointerPressed+=(_,e)=>{
            if(e.GetCurrentPoint(mark).Properties.IsLeftButtonPressed){ReleaseCapture();SendMessageW(WinRT.Interop.WindowNative.GetWindowHandle(w),0xA1,2,0);}
        };
        var panel=Split(floatingText,Row(4,Tool("\uE720","静音 / 恢复",(s,e)=>{Muted.IsChecked=Muted.IsChecked!=true;ToggleMute(s,e);}),
            Tool("\uE778","挂断",(_,_)=>EndCall()),Tool("\uE711","收起",(_,_)=>w.Close())));
        panel.Margin=new Thickness(48,0,0,0);
        mark.HorizontalAlignment=HorizontalAlignment.Left;
        var box=Card(new Grid {Children={mark,panel}},26,12);box.RequestedTheme=Root.ActualTheme;
        w.Content=box;
        w.Closed+=(_,_)=>{if(bubbleWindow==w){bubbleWindow=null;floatingText=null;}};
        w.Activate();
    }
    private void ShowPhrase(string phrase)
    {
        spoken=phrase;
        Caption.Text=phrase;
        if(floatingText!=null)floatingText.Text=phrase;
        Enter(Caption,190,7,.2,.82,.18,1);
    }
    private void FinishPhrase()
    {
        if(spoken.Length>0){lastPhrase=spoken;echoUntil=DateTimeOffset.UtcNow.AddMilliseconds(950);}
        spoken="";
    }
    private void TickPhrase()
    {
        if(!connected || player?.Source==null || spoken.Length==0)return;
        var session=player.PlaybackSession;
        if(!measured && session.Position.TotalMilliseconds>0 && speechEndpoint!=default)
        {
            measured=true;
            var elapsed=(DateTimeOffset.UtcNow-speechEndpoint).TotalMilliseconds-session.Position.TotalMilliseconds;
            latency.Text=$"最近一次语音结束至播放器起播约 {Math.Max(0,elapsed):0} ms";
        }
        if(!Animate || session.NaturalDuration.TotalSeconds<=0)return;
        int length=TextElements.Count(spoken);
        var text=TextElements.Take(spoken,Math.Min(length,1+(int)(length*1.16*session.Position.TotalSeconds/session.NaturalDuration.TotalSeconds)));
        Caption.Text=text;
        if(floatingText!=null)floatingText.Text=text;
    }
}
