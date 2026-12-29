using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using VirtualChat.Core;
using VirtualChat.Windows.Services;
using global::Windows.Media.Core;
using global::Windows.Media.Playback;
using global::Windows.Storage.Pickers;

namespace VirtualChat.Windows;

public sealed partial class MainWindow
{
    private readonly SpeechService speech = new();
    private readonly DispatcherTimer playerTimer = new() { Interval = TimeSpan.FromMilliseconds(70) };
    private MediaPlayer? player;
    private string? currentAudio;
    private bool automaticSeek;
    private CancellationTokenSource? generation, listening, turn;
    private bool connected;
    private readonly List<ChatMessage> callHistory = [];
    private string CloudSecret => prefs.Voice switch {4=>settingsStore.Secret(prefs.CloudProject.Length>0?"google-oauth":"google-cloud"),5=>settingsStore.Secret("gemini-tts"),_=>""};
    private void LeaveStudio()
    {
        EndCall();
        listening?.Cancel();
        CancelPlayback();
        playerTimer.Stop();
    }
    private void OpenStudio(string route)
    {
        LeaveStudio();
        SettingsPanel.Visibility = ChatPanel.Visibility = Actions.Visibility = Visibility.Collapsed;
        StudioPanel.Visibility = Visibility.Visible;
        SelectPage(route);
        PageTitle.Text = L(route switch { "call" => "语音通话", "extensions" => "扩展", "tts" => "语音工作室", _ => "音频库" });
        SpeechPanel.Visibility = route == "tts" ? Visibility.Visible : Visibility.Collapsed;
        CallPanel.Visibility = route == "call" ? Visibility.Visible : Visibility.Collapsed;
        libraryPanel.Visibility = route == "audio" ? Visibility.Visible : Visibility.Collapsed;
        ExtensionPanel.Visibility = route == "extensions" ? Visibility.Visible : Visibility.Collapsed;
        PlayerBar.Visibility = Volume.Visibility = route=="audio" ? Visibility.Visible:Visibility.Collapsed;
        StudioStatus.Text = "";
        try
        {
            if (route == "extensions") { RefreshSkills(); RefreshPlugins(); }
            if (route == "audio") ListAudio();
            if (route == "call") CallState();
            if (route == "tts")
            {
                studioVoice.SelectedIndex=prefs.Voice;autoPlay.IsOn=prefs.AutoPlay;UpdateGenerate();
                StudioStatus.Text="✓  已就绪";
            }
            if (prefs.Voice is 4 or 5 && route is "call" or "tts") StudioStatus.Text = "使用 Google 语音服务，朗读文本将发给 Google。";
        }
        catch(Exception ex) { StudioStatus.Text = ex.Message; }
    }
    private void CancelPlayback()
    {
        generation?.Cancel();
        player?.Pause();
        if (player != null) player.Source = null;
        playerTimer.Stop();
    }
    private void Stop(object sender,RoutedEventArgs e)
    {
        if (ChatPanel.Visibility == Visibility.Visible) { active?.Cancel(); listening?.Cancel(); }
        CancelPlayback();
        StudioStatus.Text = "已停止";
    }
    private async void ImportText(object sender,RoutedEventArgs e)
    {
        try
        {
            if (await Pick(".txt",".md") is not { } path) return;
            if (new FileInfo(path).Length > 131072) throw new InvalidDataException("文本文件超过 128 KiB。");
            var text = await File.ReadAllTextAsync(path);
            if (text.Length > 6000) throw new InvalidDataException("朗读内容超过 6000 字。");
            SpeechText.Text = text;
        }
        catch(Exception ex) { StudioStatus.Text = ex.Message; }
    }
    private void Speak(object sender,RoutedEventArgs e) => StartSpeech(SpeechText.Text);
    private async void StartSpeech(string text)
    {
        CancelPlayback();
        using var request = new CancellationTokenSource();
        generation = request;
        if(currentRoute=="tts")UpdateGenerate();
        if (ChatPanel.Visibility == Visibility.Visible) { CancelButton.Visibility = Visibility.Visible; readRow.Visibility = Visibility.Collapsed; }
        try
        {
            StudioStatus.Text = Status.Text = "正在生成语音…";
            var path = await speech.Generate(text,prefs,CloudSecret,request.Token);
            request.Token.ThrowIfCancellationRequested();
            currentAudio=path;
            if(currentRoute=="tts")
            {
                PlayerBar.Visibility=Volume.Visibility=Visibility.Visible;
                if(!prefs.AutoPlay || (prefs.NightMute && prefs.Night(DateTimeOffset.Now)))
                {
                    StudioStatus.Text="已保存到音频库 · 可手动播放";
                    return;
                }
            }
            StudioStatus.Text = Status.Text = $"正在播放 · {speech.DeviceName}";
            await Play(path,request.Token);
            if (generation == request) StudioStatus.Text = Status.Text = "已保存到音频库";
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) { StudioStatus.Text = Status.Text = ex.Message; }
        finally
        {
            if (generation == request)
            {
                generation = null;UpdateGenerate();
                if (active == null) { CancelButton.Visibility = Visibility.Collapsed; readRow.Visibility = working ? Visibility.Collapsed : Visibility.Visible; }
            }
        }
    }
    private async Task Play(string path,CancellationToken token)
    {
        token.ThrowIfCancellationRequested();
        player ??= new MediaPlayer { AutoPlay = false };
        var tcs = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        void End(MediaPlayer p,object args) => tcs.TrySetResult();
        void Fail(MediaPlayer p,MediaPlayerFailedEventArgs args) => tcs.TrySetException(new IOException("音频播放失败。"));
        player.MediaEnded += End;
        player.MediaFailed += Fail;
        using var cancel = token.Register(() => tcs.TrySetCanceled(token));
        try
        {
            using var source = MediaSource.CreateFromUri(new Uri(path));
            player.Source = source;
            player.Volume = Volume.Value / 100;
            if (!connected) currentAudio = path;
            player.Play();
            SpeedChanged(null!,null!);
            playerTimer.Start();
            await tcs.Task;
        }
        finally
        {
            player.MediaEnded -= End;
            player.MediaFailed -= Fail;
            if (!token.IsCancellationRequested) { playerTimer.Stop(); player.Source = null; }
        }
    }
    private void PlayItem(object sender,SelectionChangedEventArgs e)
    {
        if (Library.SelectedItem is string file) Replay(Path.Combine(SpeechService.Library,file));
    }
    private async void Replay(string file)
    {
        CancelPlayback();
        using var request = new CancellationTokenSource();
        generation = request;
        try { await Play(file,request.Token); }
        catch(OperationCanceledException) { }
        catch(Exception ex) { StudioStatus.Text = ex.Message; }
        finally { if (generation == request) generation = null; }
    }
    private void Pause(object sender,RoutedEventArgs e)
    {
        if (player?.Source == null) { if (currentAudio != null) Replay(currentAudio); return; }
        if (player.PlaybackSession.PlaybackState == MediaPlaybackState.Playing) player.Pause(); else player.Play();
    }
    private void UpdatePlayback(object? sender, object e)
    {
        if(connected){TickPhrase();return;}
        if (player?.Source == null) return;
        automaticSeek = true;
        Seek.Maximum = Math.Max(1,player.PlaybackSession.NaturalDuration.TotalSeconds);
        Seek.Value = player.PlaybackSession.Position.TotalSeconds;
        automaticSeek = false;
    }
    private void SeekChanged(object sender,RangeBaseValueChangedEventArgs e)
    {
        if (!automaticSeek && player?.PlaybackSession.CanSeek == true) player.PlaybackSession.Position = TimeSpan.FromSeconds(e.NewValue);
    }
    private void SpeedChanged(object sender,SelectionChangedEventArgs e)
    {
        if (player != null && Speed.SelectedIndex >= 0) player.PlaybackSession.PlaybackRate = connected ? 1 : new[]{.75,1,1.25,1.5,2}[Speed.SelectedIndex];
    }
    private void VolumeChanged(object sender,RangeBaseValueChangedEventArgs e)
    {
        if (player != null) player.Volume = e.NewValue / 100;
        if (ready && prefs.Volume!=(int)e.NewValue) { prefs = prefs with { Volume = (int)e.NewValue };Persist(); }
    }
    private async void OpenLibrary(object sender,RoutedEventArgs e)
    {
        try { await global::Windows.System.Launcher.LaunchFolderPathAsync(SpeechService.Library); }
        catch(Exception ex) { StudioStatus.Text = ex.Message; }
    }
    private async void SaveAudio(object sender,RoutedEventArgs e)
    {
        if (currentAudio is not { } path) return;
        try
        {
            var picker = new FileSavePicker { SuggestedFileName = "VirtualChat" };
            InitPicker(picker); picker.FileTypeChoices.Add("WAV",new[] { ".wav" });
            if (await picker.PickSaveFileAsync() is { } file) File.Copy(path,file.Path,true);
        }
        catch(Exception ex) { StudioStatus.Text = ex.Message; }
    }
    private async void Dictate(object sender,RoutedEventArgs e)
    {
        if (listening != null) { listening.Cancel(); return; }
        var target = draft;
        using var request = new CancellationTokenSource();
        listening = request;
        try
        {
            Status.Text = "正在听写 · 再点麦克风取消";
            var text = await SpeechService.Listen(prefs.Recognizer,request.Token);
            if (target == draft && !request.IsCancellationRequested) { Composer.Text += text; Status.Text = "听写结束"; }
        }
        catch(OperationCanceledException) { Status.Text = "听写已取消"; }
        catch(Exception ex) { Status.Text = "请检查 Windows 离线语音包和麦克风权限。" + ex.Message; }
        finally { listening = null; }
    }
    private void ToggleCall(object sender,RoutedEventArgs e)
    {
        if (connected) { EndCall(); return; }
        if (active!=null) { StudioStatus.Text="请等待当前对话完成。"; return; }
        if (!ApiPolicy.ValidModel(config.Model) && !ApiPolicy.ValidModel(prefs.CallModel)) { StudioStatus.Text = "请先配置连接与模型。"; return; }
        connected = true;
        CallState();
        Caption.Text = "已连接 · " + new Uri(config.BaseURL).Host;
        BeginTurn(null);
        StartCapture();
        if(prefs.FloatCall)FloatingCaption();
    }
    private void CancelTurn()
    {
        FinishPhrase();turn?.Cancel();
        turn = null;
        CancelPlayback();
    }
    private void EndCall()
    {
        if (!connected) return;
        connected = false;
        CaptureStop();bubbleWindow?.Close();lastPhrase="";echoUntil=default;
        CancelTurn();
        callHistory.Clear();desktop.Choose(null);
        Caption.Text = "通话已结束";
        CallState();
        StudioStatus.Text = CallText.Text = "";
        speech.Unload();
    }
    private void ToggleMute(object sender,RoutedEventArgs e) { if (connected) {BeginTurn(null);StartCapture();} }
    private void Interrupt(object sender,RoutedEventArgs e) { if (connected) BeginTurn(null); }
    private void CallKey(object sender,KeyRoutedEventArgs e)
    {
        if (e.Key == global::Windows.System.VirtualKey.Enter) { e.Handled = true; CallSend(sender,e); }
    }
    private void CallSend(object sender,RoutedEventArgs e)
    {
        if (!connected) { StudioStatus.Text = "请先开始通话。"; return; }
        var text = CallText.Text.Trim();
        if (text.Length == 0) return;
        CallText.Text = "";
        BeginTurn(text);
    }
    private async void BeginTurn(string? text,bool fromSpeech=false)
    {
        CancelTurn();
        if(!fromSpeech)speechEndpoint=default;
        measured=false;
        using var request = new CancellationTokenSource();
        turn = request;
        var ct = request.Token;
        try
        {
            while (connected && !ct.IsCancellationRequested)
            {
                if (text == null)
                {
                    if (Muted.IsChecked == true) { StudioStatus.Text = "麦克风已静音 · 可以打字"; return; }
                    StudioStatus.Text = "正在聆听…";
                    if(prefs.Duplex)return;
                    text = await SpeechService.Listen(prefs.Recognizer,ct);
                    ct.ThrowIfCancellationRequested();
                    if (string.IsNullOrWhiteSpace(text)) { text = null; continue; }
                }
                var input = ChatMessage.Create("user",text);
                var model = ApiPolicy.ValidModel(prefs.CallModel) ? config with { Model = prefs.CallModel } : config;
                StudioStatus.Text = "正在回复…";
                var answer = new System.Text.StringBuilder();
                Caption.Text = text;
                using var pipe=CancellationTokenSource.CreateLinkedTokenSource(ct);
                var queue=System.Threading.Channels.Channel.CreateUnbounded<string>();
                async Task ReadAloud()
                {
                    try
                    {
                        await foreach(var part in queue.Reader.ReadAllAsync(pipe.Token))
                        {
                            pipe.Token.ThrowIfCancellationRequested();
                            StudioStatus.Text="正在朗读…";
                            var file=await speech.Generate(part,prefs,CloudSecret,pipe.Token,true);
                            try {pipe.Token.ThrowIfCancellationRequested();ShowPhrase(part);await Play(file,pipe.Token);}
                            finally {if(turn==request)FinishPhrase();try {File.Delete(file);} catch(IOException){}}
                        }
                    }
                    catch {pipe.Cancel(); throw;}
                }
                var reader=ReadAloud();
                var phrases=new CallPhrases();
                try
                {
                    var turns=callHistory.TakeLast(16).Append(input).ToArray();
                    var stream=prefs.CallAgent?AgentReply(model,turns,prefs.Persona+"\n请用简洁口语回复。",true,null,pipe.Token):
                        api.Reply(model,settingsStore.LoadKey(config),turns,
                        prefs.Persona + "\n使用简短、适合朗读的口语回答。",call:true,cancellation:pipe.Token);
                    await foreach(var chunk in stream)
                    {
                        pipe.Token.ThrowIfCancellationRequested();
                        answer.Append(chunk);
                        if(spoken.Length==0)Caption.Text = text + "\n\n" + answer;
                        Captions.ChangeView(null,Captions.ScrollableHeight,null,true);
                        foreach(var phrase in phrases.Push(chunk))queue.Writer.TryWrite(phrase);
                    }
                    var tail=phrases.Flush();
                    if(tail.Length>0)queue.Writer.TryWrite(tail);
                }
                catch
                {
                    pipe.Cancel();
                    if(turn==request)CancelPlayback();
                    throw;
                }
                finally
                {
                    queue.Writer.TryComplete();
                    try {await reader;}catch(OperationCanceledException) when(pipe.IsCancellationRequested){}
                }
                ct.ThrowIfCancellationRequested();
                if (answer.Length == 0) throw new InvalidDataException("没有收到回复。");
                callHistory.Add(input);
                callHistory.Add(ChatMessage.Create("assistant",answer.ToString()));
                if (callHistory.Count > 16) callHistory.RemoveRange(0,2);
                text = null;
            }
        }
        catch (OperationCanceledException) { if (!ct.IsCancellationRequested) StudioStatus.Text = "操作取消或超时，可继续通话。"; }
        catch (Exception ex)
        {
            if (!ct.IsCancellationRequested) { CaptureStop();Muted.IsChecked = true; StudioStatus.Text = $"已静音，可输入文字继续。{ex.Message}"; }
        }
        finally { if (turn == request) turn = null; }
    }
}
