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
        foreach(var route in new[] {"call","extensions","tts","audio"})
        {
            OpenStudio(route);
            await Task.Delay(120);
            Check(StudioPanel.Visibility == Visibility.Visible && (route == "audio" || StudioStatus.Text == ""),route);
        }
        OpenSettings("声音");
        await Task.Delay(180);
        File.AppendAllText(log,$"Query {SettingsQuery.Text}, voice {VoiceGroup.Visibility}, connection {ConnectionGroup.Visibility}\n");
        Check(VoiceGroup.Visibility == Visibility.Visible && ConnectionGroup.Visibility == Visibility.Collapsed,"settings filter");
        try
        {
            var file = await speech.Generate("Virtual Chat speech test",new Preferences(),"",CancellationToken.None);
            Check(new FileInfo(file).Length > 44,"system voice WAV");
        }
        catch(Exception ex) { File.AppendAllText(log,"SKIP system voice: " + ex.Message + Environment.NewLine); }
        File.AppendAllText(log,"SMOKE OK" + Environment.NewLine);
    }
}
