using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using VirtualChat.Core;
using VirtualChat.Windows.Services;
using global::Windows.Storage.Pickers;

namespace VirtualChat.Windows;

public sealed partial class MainWindow
{
    private Preferences prefs = new();
    private ApiSettings[] profiles = [];
    private bool ready;
    private static readonly string[] efforts = ["auto","low","medium","high"];
    private static readonly string[] languages = ["","zh-CN","en-US"];
    private void InitStudio()
    {
        prefs = settingsStore.Options();
        ListProfiles();
        Persona.Text = prefs.Persona;
        MemoryText.Text = prefs.Memory;
        Theme.SelectedIndex = prefs.Theme;
        ReadReplies.IsOn = prefs.ReadReplies;
        UseSummary.IsOn = prefs.Summary;
        Voice.SelectedIndex = prefs.Voice;
        Device.SelectedIndex = prefs.Device;
        Recognizer.SelectedIndex = Math.Max(0,Array.IndexOf(languages,prefs.Recognizer));
        RuntimePath.Text = prefs.Runtime;
        Transcript.Text = prefs.Transcript;
        CloudVoice.Text = prefs.CloudVoice;
        Volume.Value = prefs.Volume;
        ShowPaths();
        ApplyTheme();
        usageTimer.Tick += (_,_) => ApplyTheme();
        playerTimer.Tick += UpdatePlayback;
        Root.PreviewKeyDown+=HandleShortcut;
        ready = true;
        Localize();
        if(!LocalSettings.Smoke && !prefs.Introduced && !File.Exists(Path.Combine(LocalSettings.Root,"studio-v1.json")))
            Root.Loaded+=(_,_)=>{if(!prefs.Introduced && guide==null)Introduction(0);};
    }
    private void ListProfiles()
    {
        profiles = settingsStore.Profiles();
        Profiles.ItemsSource = profiles.Select(v => $"{v.Account} · {new Uri(v.BaseURL).Host} · {v.Model}").ToArray();
    }
    private void SelectedProfile(object sender, SelectionChangedEventArgs e)
    {
        if (Profiles.SelectedIndex is var i && i >= 0 && i < profiles.Length) FillConnection(profiles[i]);
    }
    private void ScopeChanged(TextBox sender, TextBoxTextChangingEventArgs e)
    {
        if (ApiKey == null || filling) return;
        ApiKey.Password = "";
        Models.ItemsSource = null;
        ModelId.Text = WorkModel.Text = CallModel.Text = "";
    }
    private void Preset(object sender, SelectionChangedEventArgs e)
    {
        if (Presets.SelectedIndex < 0) return;
        BaseUrl.Text = new[] { "https://api.openai.com/v1","https://api.deepseek.com/v1","https://api.x.ai/v1","http://127.0.0.1:11434/v1","https://api.anthropic.com/v1" }[Presets.SelectedIndex];
        ModelId.Text = "";
    }
    private void FillConnection(ApiSettings v)
    {
        streamReply.IsOn=v.Streaming;Account.Text = v.Account;
        BaseUrl.Text = v.BaseURL;
        ApiKey.Password = "";
        ModelId.Text = v.Model;
        Effort.SelectedIndex = Math.Max(0,Array.IndexOf(efforts,v.ReasoningEffort));
        if (v == config) { WorkModel.Text = prefs.WorkModel; CallModel.Text = prefs.CallModel; }
    }
    private ApiSettings Connection() => new(BaseUrl.Text.Trim(), ModelId.Text.Trim(), efforts[Math.Max(0, Effort.SelectedIndex)], Account.Text.Trim(),streamReply.IsOn);
    private async void FetchModels(object sender, RoutedEventArgs e)
    {
        try
        {
            var v = Connection();
            var key = ApiKey.Password.Length == 0 ? settingsStore.LoadKey(v) : ApiKey.Password;
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(20));
            SettingsStatus.Text = "正在获取模型…";
            var models = await api.Models(v.BaseURL,key,timeout.Token);
            if (v != Connection()) return;
            Models.ItemsSource = models;
            SettingsStatus.Text = $"获取到 {models.Length} 个模型。";
        }
        catch (Exception ex) { SettingsStatus.Text = ex.Message; }
    }
    private void ChooseFetched(object sender, SelectionChangedEventArgs e)
    {
        if (Models.SelectedItem is string model) ModelId.Text = model;
    }
    private void ApplyTheme() => Root.RequestedTheme = prefs.Theme == 3 ? prefs.Night(DateTimeOffset.Now) ? ElementTheme.Dark : ElementTheme.Light : (ElementTheme)prefs.Theme;
    private void ThemeChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!ready || filling || Theme.SelectedIndex < 0) return;
        prefs = prefs with { Theme = Theme.SelectedIndex };
        ApplyTheme();
        if(originalSettings==null) Persist();
    }
    private void Persist()
    {
        try { settingsStore.Save(prefs); }
        catch (Exception ex) { Status.Text = OptionStatus.Text = ex.Message; }
    }
    private void ReadChanged(object sender, RoutedEventArgs e)
    {
        if (!ready) return;
        prefs = prefs with { ReadReplies = ReadReplies.IsOn == true };
        Persist();
    }
    private void ShowPaths()
    {
        RuntimePath.Text = prefs.Runtime;
        rvcInfo.Text=string.Join(" · ",new[]{prefs.RvcRoot,Path.GetFileName(prefs.RvcModel)}.Where(x=>x.Length>0));
        VoicePaths.Text = string.Join("  ·  ",new[] {prefs.Reference,prefs.Checkpoint,prefs.Weights}.Where(File.Exists).Select(x=>Path.GetFileName(x)));
        SetArtwork();
    }
    private void ClearBackground(object sender,RoutedEventArgs e)
    {
        prefs = prefs with { Background = "none" }; ShowPaths();
    }
    private void VoiceSettings(object sender,RoutedEventArgs e) => OpenSettings("声音");
    private void InitPicker(object picker) => WinRT.Interop.InitializeWithWindow.Initialize(picker,WinRT.Interop.WindowNative.GetWindowHandle(this));
    private async Task<string?> Pick(params string[] types)
    {
        var picker = new FileOpenPicker();
        InitPicker(picker);
        foreach (var type in types) picker.FileTypeFilter.Add(type);
        return (await picker.PickSingleFileAsync())?.Path;
    }
    private async Task<string?> Folder()
    {
        var picker = new FolderPicker(); InitPicker(picker); picker.FileTypeFilter.Add("*");
        return (await picker.PickSingleFolderAsync())?.Path;
    }
    private async void PickOption(object sender, RoutedEventArgs e)
    {
        try
        {
            var tag = (string)((Button)sender).Tag;
            var path = tag switch {
                "runtime" or "rvc-root" => await Folder(), "rvc-model"=>await Pick(".pth"), "image" => await Pick(".jpg",".png",".jpeg"),
                "bank" => await Pick(".zip"), _ => await Pick("." + tag)
            };
            if (path == null) return;
            if (tag == "bank")
            {
                OptionStatus.Text = "正在校验…";
                await Studio.InstallVoice(path,LocalSettings.Root,CancellationToken.None);
                OptionStatus.Text = "已安装 e4 和 e6。";
                return;
            }
            if (tag is "rvc-root" or "rvc-model" or "runtime" or "ckpt" or "pth" && !await Confirm("仅使用可信程序和模型","此文件或目录中的代码可能以你的身份运行。确认信任并使用？\n" + path)) return;
            prefs = tag switch {
                "rvc-root"=>prefs with { RvcRoot=path }, "rvc-model"=>prefs with { RvcModel=path },
                "runtime" => prefs with { Runtime = path }, "image" => prefs with { Background = path },
                "wav" => prefs with { Reference = path }, "ckpt" => prefs with { Checkpoint = path },
                "pth" => prefs with { Weights = path }, _ => prefs
            };
            ShowPaths();
        }
        catch (Exception ex) { OptionStatus.Text = ex.Message; }
    }
}
