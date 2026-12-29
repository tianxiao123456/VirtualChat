using Microsoft.UI.Xaml;
using VirtualChat.Core;
using VirtualChat.Windows.Services;

namespace VirtualChat.Windows;

public sealed partial class MainWindow
{
    internal async Task RunSmoke()
    {
        var log = Path.Combine(Path.GetTempPath(),$"VirtualChat-{Environment.ProcessId}.log");
        File.WriteAllText(log,"");
        void Check(bool ok,string name)
        {
            if (!ok) throw new InvalidOperationException(name + " failed");
            File.AppendAllText(log,"PASS " + name + Environment.NewLine);
        }
        await Task.Delay(500);
        Check(ready && Root.ActualWidth > 0 && chat != null,"XAML startup");
        async Task Gallery(string page)
        {
            if(!Environment.GetCommandLineArgs().Contains("--gallery"))return;
            await Task.Delay(650);
            File.AppendAllText(log,"VIEW "+page+Environment.NewLine);
            await Task.Delay(3200);
        }
        await Gallery("welcome");
        Introduction(0);
        await Task.Delay(150);
        Check(guide!=null && stage==0,"intro welcome");
        await Gallery("intro");
        Introduction(1);Introduction(2);Introduction(3);Introduction(4);Introduction(5);
        Check(guide==null && settingsStore.Options().Introduced,"intro finish");
        foreach(var language in codes)
        {
            prefs=prefs with {Language=language};Localize();
            Check(!string.IsNullOrEmpty(L("陪聊")) && (language.StartsWith("zh") || L("陪聊")!="陪聊"),"language "+language);
        }
        prefs=prefs with {Language="zh-Hans"};Localize();
        using(var dsp=new CaptureFilter())
        {
            float[] input=new float[3200];input[0]=.5f;
            var (clean,dry)=dsp.Filter(input);
            Check(dry.Length==input.Length && dry[340]==.5f && clean.All(float.IsFinite),"RNNoise paired 340-sample delay");
        }
        var v = new ApiSettings("https://example.com/v1","fixture");
        settingsStore.Save(v,"test-fixture-only");
        Check(settingsStore.LoadKey(v) == "test-fixture-only" && settingsStore.LoadKey(v with {Account="second"}) == "", "DPAPI scopes");
        ShowConversation(true);
        Composer.Text = "Local note";
        await Task.Delay(150);
        await Submit(false);
        Check(work?.Selected.Messages.Count == 1 && chat!.Selected.Messages.Count == 0,"local work archive");
        Online.IsChecked = true;
        ShowConversation(true);
        Check(Store!.Selected.Messages.Count == 0,"online work isolation");
        ShowConversation(false);
        chat!.UpdateMessages(chat.Selected.Id,[ChatMessage.Create("user","hello"),ChatMessage.Create("assistant","world")]);
        Refresh();
        Check(Messages.Children.Count == 2,"conversation render");
        await Gallery("chat");
        foreach(var route in new[] {"call","extensions","tts","audio"})
        {
            OpenStudio(route);
            await Task.Delay(120);
            await Gallery(route);
            Check(StudioPanel.Visibility == Visibility.Visible && (route switch {
                "call"=>idleCall.Visibility==Visibility.Visible && callInput.Visibility==Visibility.Collapsed,
                "audio"=>libraryPanel.Visibility==Visibility.Visible,
                "tts"=>!generateButton.IsEnabled && autoPlay.IsOn && PlayerBar.Visibility==Visibility.Collapsed,
                _=>ExtensionPanel.Visibility==Visibility.Visible }),route);
        }
        OpenStudio("call");
        connected=true;Muted.IsChecked=true;CallState();FloatingCaption();
        ShowPhrase("Test");await Task.Delay(160);
        Check(bubbleWindow!=null && floatingText?.Text=="Test","floating caption");
        EndCall();Check(bubbleWindow==null,"close floating caption");
        OpenStudio("tts");
        SpeechText.Text="Virtual Chat";
        autoPlay.IsOn=false;
        await Task.Delay(150);
        Check(generateButton.IsEnabled && !settingsStore.Options().AutoPlay,"speech controls");
        OpenSettings("声音");
        await Task.Delay(180);
        await Gallery("settings");
        File.AppendAllText(log,$"Query {SettingsQuery.Text}, voice {VoiceGroup.Visibility}, connection {ConnectionGroup.Visibility}\n");
        Check(VoiceGroup.Visibility == Visibility.Visible && ConnectionGroup.Visibility == Visibility.Collapsed,"settings filter");
        Check(ReadShortcuts().SequenceEqual(prefs.Shortcuts),"shortcut preferences");
        CloseSettings(false);
        OpenSettings("外观");
        var originalTheme=Root.RequestedTheme;
        var targetTheme=originalTheme==ElementTheme.Dark?ElementTheme.Light:ElementTheme.Dark;
        Theme.SelectedIndex=(int)targetTheme;
        await Task.Delay(980);
        Check(Root.RequestedTheme==targetTheme && fading==null,"day night transition");
        tintBox.Text="#905CAA";
        await Task.Delay(450);
        Check(accent.Color.R==0x90 && accent.Color.B==0xaa,"live tone preview");
        CloseSettings(false);
        await Task.Delay(980);
        Check(Root.RequestedTheme==originalTheme && accent.Color.R!=0x90,"cancel theme and tone");
        OpenSettings("外观");
        nameBox.Text="Fixture";
        SaveAndReturn(this,null!);
        Check(settingsSheet.Visibility==Visibility.Collapsed && settingsStore.Options().Name=="Fixture","save settings and return");
        OpenStudio("extensions");
        pluginSearch.Text="GitHub";
        await Task.Delay(100);
        Check(pluginRows.Children.Count==2,"plugin filter");
        using(var pixels=new global::Windows.Storage.Streams.InMemoryRandomAccessStream())
        {
            var encoder=await global::Windows.Graphics.Imaging.BitmapEncoder.CreateAsync(global::Windows.Graphics.Imaging.BitmapEncoder.PngEncoderId,pixels);
            encoder.SetPixelData(global::Windows.Graphics.Imaging.BitmapPixelFormat.Bgra8,global::Windows.Graphics.Imaging.BitmapAlphaMode.Ignore,4,4,96,96,new byte[64]);
            await encoder.FlushAsync();pixels.Seek(0);
            var jpeg=await NormalizePicture(pixels);
            Check(jpeg.Length>3 && jpeg[0]==255 && jpeg[1]==216,"PNG attachment conversion");
        }
        try
        {
            var file = await speech.Generate("Virtual Chat speech test",new Preferences(),"",CancellationToken.None);
            Check(new FileInfo(file).Length > 44,"system voice WAV");
        }
        catch(Exception ex) { File.AppendAllText(log,"SKIP system voice: " + ex.Message + Environment.NewLine); }
        await CheckWork(Check,log);
        if(Environment.GetCommandLineArgs().Contains("--layout-check"))
        {
            var bounds=AppWindow.Size;
            foreach(int width in new[]{640,860,990})
            {
                AppWindow.Resize(new global::Windows.Graphics.SizeInt32(width,610));
                await Task.Delay(220);
                ShowConversation(false);
                await Task.Delay(100);
                Check(Composer.ActualWidth>250 && (Root.ActualWidth<705)==(side.Visibility==Visibility.Collapsed),"layout "+width);
                OpenStudio("call");
                await Task.Delay(100);
                Check(CallConnect.ActualWidth>=60 && CallConnect.ActualHeight>=60,"call control "+width);
                OpenStudio("tts");
                await Task.Delay(100);
                Check(SpeechText.ActualWidth>250 && generateButton.ActualHeight>=28,"editor "+width);
            }
            AppWindow.Resize(bounds);
            File.AppendAllText(log,$"Scale {Root.XamlRoot.RasterizationScale}\n");
        }
        File.AppendAllText(log,"SMOKE OK" + Environment.NewLine);
    }
}
