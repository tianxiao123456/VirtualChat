using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using VirtualChat.Core;
using VirtualChat.Windows.Services;
using Windows.Storage.Pickers;

namespace VirtualChat.Windows;

public sealed partial class MainWindow : Window
{
    private ConversationStore? chat, work;
    private bool working, updating;
    private ConversationStore? Store => working ? work : chat;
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
            ShowConversation(false);
        }
        catch (Exception e) { Status.Text = e.Message; Send.IsEnabled = false; }
        Closed += (_, _) => { usageTimer.Stop(); active?.Cancel(); api.Dispose(); };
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
        SettingsPanel.Visibility = ChatPanel.Visibility = Visibility.Collapsed;
        PendingPanel.Visibility = Visibility.Visible;
        PendingTitle.Text = PageTitle.Text = route switch {
            "call" => "语音通话", "extensions" => "扩展", "tts" => "文字转语音", "audio" => "音频库", _ => "VirtualChat"
        };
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
            working = isWork;
            ChatPanel.Visibility = Visibility.Visible;
            PendingPanel.Visibility = SettingsPanel.Visibility = Visibility.Collapsed;
            Workspace.Visibility = working ? Visibility.Visible : Visibility.Collapsed;
            ChooseModel.IsEnabled = !working;
            PageTitle.Text = working ? "工作区" : "会客室";
            Composer.PlaceholderText = working ? "记录工作想法…" : "给 VirtualChat 发消息…";
            string action = working ? "保存工作记录到本机" : "发送消息";
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(Send, action);
            ToolTipService.SetToolTip(Send, action);
            if (active == null)
            {
                Status.Text = working ? "仅保存在本机，不执行任务" : "已就绪";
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
            var rows = store.Search(SearchBox.Text).Where(x => x.Messages.Count > 0).ToArray();
            History.ItemsSource = rows;
            History.SelectedItem = rows.FirstOrDefault(x => x.Id == selected.Id);
            ModelLabel.Text = working ? "仅本机" : string.IsNullOrWhiteSpace(config.Model) ? "选择模型" : config.Model;
            if (!drafts.TryGetValue(selected.Id, out var current)) drafts[selected.Id] = current = new();
            draft = current;
            Composer.Text = draft.Text;
            RefreshFiles();
            Messages.Children.Clear();
            foreach (var m in selected.Messages)
                AppendBubble(m.Role, string.Join("\n", m.Attachments.Select(a => "📎 " + a.DisplayName).Append(m.Content)));
            ConversationScroll.ChangeView(null, ConversationScroll.ScrollableHeight, null, true);
        }
        finally { updating = false; }
    }

    private TextBlock AppendBubble(string role, string text)
    {
        var body = new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, FontSize = 16, IsTextSelectionEnabled = true };
        Messages.Children.Add(new Border {
            Child = body, Padding = new Thickness(14,10,14,10), CornerRadius = new CornerRadius(17), MaxWidth = 650,
            HorizontalAlignment = role == "user" ? HorizontalAlignment.Right : HorizontalAlignment.Left,
            Background = (Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"]
        });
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
            foreach (string ext in new[] { ".txt", ".md", ".json", ".csv", ".log" }) picker.FileTypeFilter.Add(ext);
            var file = await picker.PickSingleFileAsync();
            if (file == null || target != draft) return;
            draft.AddTextFile(file.Path);
            RefreshFiles();
            Status.Text = working ? "附件仅保存在本机" : "发送后附件正文将提交给 " + new Uri(config.BaseURL).Host;
        }
        catch (Exception ex) { Status.Text = ex.Message; }
    }

    private async void Preview(object sender, RoutedEventArgs e)
    {
        if (Store == null) return;
        var dialog = new ContentDialog {
            XamlRoot = Root.XamlRoot, Title = "上下文预览", CloseButtonText = "完成",
            Content = draft.Preview(Store.Selected, working, UseSummary.IsOn)
        };
        await dialog.ShowAsync();
    }

    private async void SendMessage(object sender, RoutedEventArgs e)
    {
        if (Store is not { } store || active != null || !draft.CanSubmit) return;
        if (!working && !ApiPolicy.ValidModel(config.Model)) { Status.Text = "请先配置 API 模型。"; return; }
        using var token = new CancellationTokenSource();
        active = token;
        Send.IsEnabled = false;
        try
        {
            var selected = store.Selected;
            var next = selected.Messages.Append(draft.Message()).ToArray();
            store.UpdateMessages(selected.Id, next);
            drafts.Remove(selected.Id);
            Refresh();
            if (working) { Status.Text = "工作记录已保存到本机"; return; }
            Status.Text = "正在等待 AI 回复…";
            var display = AppendBubble("assistant", "");
            var context = ConversationMemory.Context(store.Selected);
            var answer = new System.Text.StringBuilder();
            await foreach (var chunk in api.Reply(config, settingsStore.LoadKey(config.BaseURL), context.Messages,
                "你是 VirtualChat 助手。以自然、简明的方式回应用户。",
                conversationMemory: UseSummary.IsOn ? context.Summary : null, cancellation: token.Token))
            { answer.Append(chunk); display.Text = answer.ToString(); }
            if (answer.Length == 0) throw new InvalidOperationException("API 无正文回复。");
            store.UpdateMessages(selected.Id, next.Append(ChatMessage.Create("assistant", answer.ToString())).ToArray());
            store.CompactMemory(selected.Id);
            Status.Text = "已就绪";
            Refresh();
        }
        catch (OperationCanceledException) { Status.Text = "已取消"; }
        catch (Exception ex) { Status.Text = ex.Message; }
        finally { active = null; Send.IsEnabled = draft.CanSubmit; }
    }

    private void ModelSettings(object sender, RoutedEventArgs e) { OpenSettings("模型"); ModelId.Focus(FocusState.Programmatic); }
    private void Memory(object sender, RoutedEventArgs e) => OpenSettings("记忆");
    private void OpenSettings(string query)
    {
        if (SettingsPanel.Visibility != Visibility.Visible)
        {
            BaseUrl.Text = config.BaseURL;
            ModelId.Text = config.Model;
            ApiKey.Password = "";
            SettingsStatus.Text = "";
        }
        ChatPanel.Visibility = PendingPanel.Visibility = Visibility.Collapsed;
        SettingsPanel.Visibility = Visibility.Visible;
        PageTitle.Text = "设置";
        SettingsQuery.Text = query;
        Summary.Text = chat == null ? "" : ConversationMemory.Latest(chat.Selected)?.Summary ?? "当前陪聊会话暂无摘要。";
    }

    private void FilterSettings(object sender, TextChangedEventArgs e)
    {
        if (NoSettings == null || WorkspaceGroup == null || UsageGroup == null) return;
        Visibility Match(string labels) => ComposerDraft.Matches(SettingsQuery.Text, labels) ? Visibility.Visible : Visibility.Collapsed;
        ConnectionGroup.Visibility = Match("连接与模型 API 服务 Base URL 模型 ID Key 密钥 地址 model");
        UsageGroup.Visibility = Match("用量统计 今日总用量 累积总用量 Token 消耗 API 服务商 模型 明细 usage");
        AppearanceGroup.Visibility = Match("外观 夜间模式 深色 主题 dark theme");
        MemoryGroup.Visibility = Match("陪聊 会话摘要 长期记忆 memory");
        WorkspaceGroup.Visibility = Match("工作区 本地记录 workspace");
        NoSettings.Visibility = new[] { ConnectionGroup, UsageGroup, AppearanceGroup, MemoryGroup, WorkspaceGroup }
            .Any(g => g.Visibility == Visibility.Visible) ? Visibility.Collapsed : Visibility.Visible;
    }

    private void SaveSettings(object sender, RoutedEventArgs e)
    {
        if (active != null) { SettingsStatus.Text = "请等待当前回复完成。"; return; }
        try
        {
            var value = new ApiSettings(BaseUrl.Text, ModelId.Text.Trim());
            settingsStore.Save(value, string.IsNullOrEmpty(ApiKey.Password) ? null : ApiKey.Password);
            config = value; ApiKey.Password = ""; SettingsStatus.Text = "已保存。"; Refresh();
        }
        catch (Exception ex) { SettingsStatus.Text = ex.Message; }
    }
    private void ThemeChanged(object sender, RoutedEventArgs e)
    {
        if (sender is ToggleSwitch toggle) Root.RequestedTheme = toggle.IsOn ? ElementTheme.Dark : ElementTheme.Light;
    }
}
