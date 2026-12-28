using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using VirtualChat.Core;
using VirtualChat.Windows.Services;
using global::Windows.Storage.Pickers;

namespace VirtualChat.Windows;

public sealed partial class MainWindow : Window
{
    private ConversationStore? chat, work, onlineWork;
    private bool RemoteWork => working && Online.IsChecked == true;
    private bool working, updating;
    private ConversationStore? Store => working ? RemoteWork ? onlineWork : work : chat;
    private readonly Dictionary<Guid, ComposerDraft> drafts = [];
    private ComposerDraft draft = new();
    private readonly LocalSettings settingsStore = new();
    private ApiSettings config = new("https://api.openai.com/v1", "");
    private readonly StreamingChat api = new();
    private CancellationTokenSource? active;
    private readonly UsageLedger usage = new(Path.Combine(LocalSettings.Root, "token-usage-v1.json"));
    private readonly DispatcherTimer usageTimer = new() { Interval = TimeSpan.FromMinutes(1) };
    private DateOnly usageDay;

    public MainWindow()
    {
        InitializeComponent();
        api.UsageReported += report =>
        {
            usage.Record(report);
            RefreshUsage();
        };
        usageTimer.Tick += (_, _) => { if (usageDay != DateOnly.FromDateTime(DateTime.Now)) RefreshUsage(); };
        usageTimer.Start();
        RefreshUsage();
        try
        {
            chat = new(Path.Combine(LocalSettings.Root, "conversations-v1.json"));
            config = settingsStore.Load();
            InitStudio();
            ShowConversation(false);
        }
        catch (Exception e) { Status.Text = e.Message; Send.IsEnabled = false; }
        Closed += (_, _) => { usageTimer.Stop(); active?.Cancel(); LeaveStudio(); playerTimer.Stop(); speech.Dispose(); player?.Dispose(); api.Dispose(); };
    }

    private void ShowUsage(object sender, RoutedEventArgs e)
    {
        UsageFlyout.Hide();
        OpenSettings("用量统计");
    }

    private void RefreshUsage()
    {
        var summary = usage.Read();
        usageDay = summary.Date;
        long today = summary.Today.Sum(r => r.Tokens);
        long total = summary.Cumulative.Sum(r => r.Tokens);
        int missing = summary.Cumulative.Sum(r => r.Missing);
        UsageBadge.Text = today switch {
            >= 1_000_000_000 => $"{today / 1e9:0.#}B",
            >= 1_000_000 => $"{today / 1e6:0.#}M",
            >= 10_000 => $"{today / 1e3:0.#}K",
            _ => today.ToString("N0")
        };
        TodayTokens.Text = $"{today:N0} Tokens";
        AllTokens.Text = $"{total:N0} Tokens";
        UsageNotice.Text = usage.StorageError ? "本地用量记录无法读写，统计可能不完整。" :
            missing > 0 ? $"有 {missing} 次请求未提供用量。" : "按本机日期统计";
        UsageDetails.Text = $"今日总用量    {TodayTokens.Text}\n{UsageSummary.Breakdown(summary.Today)}\n\n" +
            $"累积总用量    {AllTokens.Text}\n{UsageSummary.Breakdown(summary.Cumulative)}\n\n{UsageNotice.Text}";
    }

    private void Navigate(object sender, RoutedEventArgs e)
    {
        if (sender is not Button { Tag: string route }) return;
        if (route is "chat" or "work") { ShowConversation(route == "work"); return; }
        if (route == "settings") { OpenSettings(ReferenceEquals(sender, Workspace) ? "工作区" : ""); return; }
        OpenStudio(route);
    }

    private void ShowConversation(bool isWork)
    {
        if (active != null && isWork != working)
        {
            Status.Text = "请等当前回复完成后再切换工作区。";
            return;
        }
        try
        {
            if (isWork) work ??= new(Path.Combine(LocalSettings.Root, "work-notes-v1.json"));
            if (!isWork && chat == null) return;

            LeaveStudio();
            if (isWork) onlineWork ??= new(Path.Combine(LocalSettings.Root, "work-chats-v1.json"));
            working = isWork;
            SelectPage(working ? "work" : "chat");
            ChatPanel.Visibility = Visibility.Visible;
            StudioPanel.Visibility = SettingsPanel.Visibility = Visibility.Collapsed;
            Actions.Visibility = Visibility.Visible;
            WorkTools.Visibility = working ? Visibility.Visible : Visibility.Collapsed;
            ChooseModel.IsEnabled = !working || RemoteWork;
            readRow.Visibility = !working && active == null ? Visibility.Visible : Visibility.Collapsed;
            PageTitle.Text = working ? "工作区" : "会客室";
            Composer.PlaceholderText = RemoteWork ? "向工作模型提问…" : working ? "描述想完成的工作…" : "给小绿发消息…";
            string action = working && !RemoteWork ? "保存工作记录到本机" : "发送消息";
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(Send, action);
            ToolTipService.SetToolTip(Send, action);
            if (active == null)
            {
                Status.Text = RemoteWork ? "独立工作会话 · 仅发送手动附加的文件" : working ? "仅保存在本机，不执行任务" : "已就绪";
                Refresh();
            }
        }
        catch (Exception ex) { Status.Text = ex.Message; }
    }

    private void Refresh()
    {
        if (Store is not { } store) return;
        updating = true;
        try
        {
            var selected = store.Selected;
            conversationName.Text=selected.Title;
            var rows = store.Search(SearchBox.Text).Where(x => x.Messages.Count > 0).ToArray();
            History.ItemsSource = rows;
            History.SelectedItem = rows.FirstOrDefault(x => x.Id == selected.Id);
            ModelLabel.Text = working && !RemoteWork ? "仅本机" : string.IsNullOrWhiteSpace(EffectiveSettings.Model) ? "选择模型" : EffectiveSettings.Model;
            if (!drafts.TryGetValue(selected.Id, out var current)) drafts[selected.Id] = current = new();
            draft = current;
            Composer.Text = draft.Text;
            RefreshFiles();
            Messages.Children.Clear();
            foreach (var m in selected.Messages)
                AddMessage(m);
            if (selected.Messages.Count == 0) Messages.Children.Add(Welcome());
            ConversationScroll.ChangeView(null, ConversationScroll.ScrollableHeight, null, true);
        }
        finally { updating = false; }
    }

    private TextBlock AppendBubble(string role, string text)
    {
        var mine=role=="user";
        var body = new TextBlock { Text=text,TextWrapping=TextWrapping.Wrap,FontSize=14,LineHeight=20,IsTextSelectionEnabled=true };
        var group=new StackPanel { Spacing=5, MaxWidth=Math.Clamp(Root.ActualWidth-sideWidth.Width.Value-160,260,625) };
        var label=Label(mine ? "你" : Character+" · AI",11,true);
        label.Foreground=quiet;
        label.HorizontalAlignment=mine?HorizontalAlignment.Right:HorizontalAlignment.Left;
        group.Children.Add(label);
        var bubble=Card(body,18,0);bubble.Padding=new Thickness(15,10,15,10);
        bubble.Background=mine?userColor:surface;bubble.BorderThickness=new Thickness(0);
        group.Children.Add(bubble);
        if (mine)
        {
            var receipt=Label("已发送",10);receipt.Foreground=quiet;receipt.HorizontalAlignment=HorizontalAlignment.Right;
            group.Children.Add(receipt);group.HorizontalAlignment=HorizontalAlignment.Right;
            Messages.Children.Add(group);
        }
        else
        {
            var avatar=Mark(34);avatar.VerticalAlignment=VerticalAlignment.Top;
            var line=Row(11,avatar,group);line.HorizontalAlignment=HorizontalAlignment.Left;
            Messages.Children.Add(line);
        }
        return body;
    }

    private void SearchChanged(object sender, TextChangedEventArgs e) { if (!updating && active == null) Refresh(); }
    private void SelectConversation(object sender, SelectionChangedEventArgs e)
    {
        if (updating || active != null || Store == null || History.SelectedItem is not SavedConversation c) return;
        try { Store.Select(c.Id); ShowConversation(working); } catch (Exception ex) { Status.Text = ex.Message; }
    }
    private void NewConversation(object sender, RoutedEventArgs e)
    {
        if (active != null || Store == null) return;
        try { Store.Create(); ShowConversation(working); } catch (Exception ex) { Status.Text = ex.Message; }
    }

    private void DraftChanged(object sender, TextChangedEventArgs e)
    {
        if (updating || Send == null) return;
        draft.Text = Composer.Text;
        Send.IsEnabled = active == null && Store != null && draft.CanSubmit;
    }

    private void RefreshFiles()
    {
        Quote.Visibility = draft.Quote == null ? Visibility.Collapsed : Visibility.Visible;
        Quote.Content = "↩ " + TextElements.Take(draft.Quote?.Excerpt ?? "", 28) + "   ×";
        Attachments.Children.Clear();
        foreach (var file in draft.Files)
        {
            var chip = new Button { Content = file.DisplayName + "  ×", CornerRadius = new CornerRadius(10) };
            ToolTipService.SetToolTip(chip, "移除附件 " + file.DisplayName);
            chip.Click += (_, _) => { draft.Remove(file.Id); RefreshFiles(); };
            Attachments.Children.Add(chip);
        }
        Attachments.Visibility = draft.Files.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        Send.IsEnabled = active == null && draft.CanSubmit;
    }

    private async void Attach(object sender, RoutedEventArgs e)
    {
        var target = draft;
        try
        {
            var picker = new FileOpenPicker();
            WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
            foreach (string ext in new[] { ".txt", ".md", ".json", ".csv", ".log", ".cs", ".py", ".js", ".swift", ".jpeg", ".jpg" }) picker.FileTypeFilter.Add(ext);
            var file = await picker.PickSingleFileAsync();
            if (file == null || target != draft) return;
            if (file.FileType.ToLowerInvariant() is ".jpg" or ".jpeg")
            {
                if (new FileInfo(file.Path).Length > 2097152) throw new InvalidDataException("图片超过 2 MiB。");
                draft.AddJpeg(file.Name, File.ReadAllBytes(file.Path));
            }
            else draft.AddTextFile(file.Path);
            RefreshFiles();
            Status.Text = working && !RemoteWork ? "附件仅保存在本机" : "发送后附件正文将提交给 " + new Uri(config.BaseURL).Host;
        }
        catch (Exception ex) { Status.Text = ex.Message; }
    }

    private async void Preview(object sender, RoutedEventArgs e)
    {
        if (Store == null) return;
        var dialog = new ContentDialog {
            XamlRoot = Root.XamlRoot, Title = "上下文预览", CloseButtonText = "完成",
            Content = draft.Preview(Store.Selected, working && !RemoteWork, prefs.Summary) + (working ? "" : $"\n人设 {prefs.Persona.Length} 字符 · 偏好 {prefs.Memory.Length} 字符")
        };
        await dialog.ShowAsync();
    }

    private ApiSettings EffectiveSettings => RemoteWork && ApiPolicy.ValidModel(prefs.WorkModel) ? config with { Model = prefs.WorkModel } : config;
    private async void SendMessage(object sender, RoutedEventArgs e) => await Submit(false);
    private async void Retry(object sender, RoutedEventArgs e) => await Submit(true);
    private async Task Submit(bool retry)
    {
        if (Store is not { } store || active != null || (!retry && !draft.CanSubmit)) return;
        var local = working && !RemoteWork;
        if (!local && !ApiPolicy.ValidModel(EffectiveSettings.Model)) { Status.Text = "请先配置 API 模型。"; return; }
        using var token = new CancellationTokenSource();
        active = token;
        Send.IsEnabled = Online.IsEnabled = false;
        readRow.Visibility = Visibility.Collapsed;
        CancelButton.Visibility = Visibility.Visible;
        try
        {
            var selected = store.Selected;
            var next = selected.Messages.ToList();
            if (retry)
            {
                if (next.LastOrDefault()?.Role == "assistant") next.RemoveAt(next.Count - 1);
                if (local || next.LastOrDefault()?.Role != "user") { Status.Text = "没有可重试的请求。"; return; }
            }
            else
            {
                next.Add(draft.Message());
                store.UpdateMessages(selected.Id, next);
                drafts.Remove(selected.Id);
                Refresh();
            }
            if (local) { Status.Text = "工作记录已保存到本机"; return; }
            Status.Text = "正在等待 AI 回复…";
            var display = AppendBubble("assistant", "");
            var input = store.Selected with { Messages = next };
            var context = prefs.Summary ? ConversationMemory.Context(input) : (Messages: (IReadOnlyList<ChatMessage>)next.TakeLast(24).ToArray(), Summary: (string?)null);
            var answer = new System.Text.StringBuilder();
            await foreach (var chunk in api.Reply(EffectiveSettings, settingsStore.LoadKey(config), context.Messages,
                working ? "你是工作助手。只能参考用户提供的附件。不要声称操作过设备或执行过命令。" : prefs.Persona,
                conversationMemory: context.Summary, userMemory: working ? null : (prefs.Profile+"\n"+prefs.Memory).Trim(), cancellation: token.Token, work: working))
            {
                answer.Append(chunk);
                display.Text = answer.ToString();
                ConversationScroll.ChangeView(null, ConversationScroll.ScrollableHeight, null, true);
            }
            token.Token.ThrowIfCancellationRequested();
            if (answer.Length == 0) throw new InvalidOperationException("API 无正文回复。");
            next.Add(ChatMessage.Create("assistant", answer.ToString()));
            store.UpdateMessages(selected.Id, next);
            store.CompactMemory(selected.Id);
            Status.Text = "已就绪";
            if (!working && prefs.ReadReplies && !(prefs.NightMute && prefs.Night(DateTimeOffset.Now)) && ChatPanel.Visibility == Visibility.Visible) StartSpeech(answer.ToString());
        }
        catch (OperationCanceledException) { Status.Text = "已取消"; }
        catch (Exception ex) { Status.Text = ex.Message; }
        finally
        {
            active = null;
            Online.IsEnabled = true;
            CancelButton.Visibility = generation == null ? Visibility.Collapsed : Visibility.Visible;
            readRow.Visibility = working || generation != null ? Visibility.Collapsed : Visibility.Visible;
            try { Refresh(); } catch (Exception ex) { Status.Text = ex.Message; }
        }
    }

    private void ModelSettings(object sender, RoutedEventArgs e) { OpenSettings("模型"); ModelId.Focus(FocusState.Programmatic); }
    private void Memory(object sender, RoutedEventArgs e) => OpenSettings("记忆");
    private void OpenSettings(string query)
    {
        LeaveStudio();
        Actions.Visibility = Visibility.Collapsed;
        if (SettingsPanel.Visibility != Visibility.Visible)
        {
            FillConnection(config);
            ApiKey.Password = "";
            SettingsStatus.Text = "";
        }
        ChatPanel.Visibility = StudioPanel.Visibility = Visibility.Collapsed;
        SettingsPanel.Visibility = Visibility.Visible;
        SelectPage("settings");
        PageTitle.Text = "设置";
        SettingsQuery.Text = query;
        ApplyFilter(query);
        SettingsPanel.ChangeView(null,0,null,true);
        Summary.Text = chat == null ? "" : ConversationMemory.Latest(chat.Selected)?.Summary ?? "当前陪聊会话暂无摘要。";
    }

    private void ApplyFilter(string query)
    {
        if (NoSettings == null || WorkspaceGroup == null || UsageGroup == null) return;
        Visibility Match(string labels) => ComposerDraft.Matches(query, labels) ? Visibility.Visible : Visibility.Collapsed;
        ConnectionGroup.Visibility = Match("连接与模型 API 服务 Base URL 模型 ID Key 密钥 地址 model");
        UsageGroup.Visibility = Match("用量统计 今日总用量 累积总用量 Token 消耗 API 服务商 模型 明细 usage");
        AppearanceGroup.Visibility = Match("外观 夜间模式 深色 主题 dark theme");
        MemoryGroup.Visibility = Match("陪聊 会话摘要 长期记忆 memory");
        VoiceGroup.Visibility = Match("声音 声库 语音 通话 CPU GPU CUDA TTS Google 参考 听写");
        WorkspaceGroup.Visibility = Match("工作区 本地记录 workspace");
        NoSettings.Visibility = new[] { ConnectionGroup, UsageGroup, AppearanceGroup, MemoryGroup, VoiceGroup, WorkspaceGroup }
            .Any(g => g.Visibility == Visibility.Visible) ? Visibility.Collapsed : Visibility.Visible;
    }

    private void SaveSettings(object sender, RoutedEventArgs e)
    {
        if (active != null) { SettingsStatus.Text = "请等待当前回复完成。"; return; }
        try
        {
            var value = Connection();
            settingsStore.Save(value, ApiKey.Password);
            config = value;
            prefs = prefs with { WorkModel = WorkModel.Text.Trim(), CallModel = CallModel.Text.Trim() };
            settingsStore.Save(prefs);
            ApiKey.Password = "";
            ListProfiles();
            SettingsStatus.Text = "已保存。";
            Refresh();
        }
        catch (Exception ex) { SettingsStatus.Text = ex.Message; }
    }
}
