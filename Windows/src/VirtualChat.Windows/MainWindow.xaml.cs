using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using VirtualChat.Core;
using VirtualChat.Windows.Services;

namespace VirtualChat.Windows;

public sealed partial class MainWindow:Window
{
    private ConversationStore? store;
    private readonly LocalSettings settingsStore=new();
    private ApiSettings config=new("https://api.openai.com/v1","");
    private readonly StreamingChat api=new();
    private CancellationTokenSource? active;
    private bool updating;
    public MainWindow(){InitializeComponent();try{store=new(Path.Combine(LocalSettings.Root,"conversations-v1.json"));config=settingsStore.Load();Refresh();}catch(Exception e){Status.Text=e.Message;Send.IsEnabled=false;}Closed+=(_,_)=>{active?.Cancel();api.Dispose();};}
    private void Navigate(object sender,RoutedEventArgs e)
    {if(sender is not Button b||b.Tag is not string route)return;ChatPanel.Visibility=route=="chat"?Visibility.Visible:Visibility.Collapsed;SettingsPanel.Visibility=route=="settings"?Visibility.Visible:Visibility.Collapsed;PendingPanel.Visibility=route is "chat" or "settings"?Visibility.Collapsed:Visibility.Visible;PageTitle.Text=route switch{"chat"=>"会客室","settings"=>"设置","call"=>"语音通话","work"=>"工作区","extensions"=>"扩展","tts"=>"文字转语音","audio"=>"音频库",_=>"VirtualChat"};PendingTitle.Text=PageTitle.Text;if(route=="settings"){BaseUrl.Text=config.BaseURL;ModelId.Text=config.Model;ApiKey.Password="";}}
    private void Refresh(){if(store is null)return;updating=true;try{var rows=store.Search(SearchBox.Text).Where(x=>x.Messages.Count>0).ToArray();History.ItemsSource=rows;History.SelectedItem=rows.FirstOrDefault(x=>x.Id==store.Selected.Id);ModelLabel.Text=config.Model;Messages.Children.Clear();foreach(var m in store.Selected.Messages)AppendBubble(m.Role,m.Content);ConversationScroll.ChangeView(null,ConversationScroll.ScrollableHeight,null,true);}finally{updating=false;}}
    private TextBlock AppendBubble(string role,string text)
    {var body=new TextBlock{Text=text,TextWrapping=TextWrapping.Wrap,FontSize=16,IsTextSelectionEnabled=true};var bubble=new Border{Child=body,Padding=new Thickness(14,10,14,10),CornerRadius=new CornerRadius(17),MaxWidth=650,HorizontalAlignment=role=="user"?HorizontalAlignment.Right:HorizontalAlignment.Left,Background=(Brush)Application.Current.Resources["CardBackgroundFillColorDefaultBrush"]};Messages.Children.Add(bubble);return body;}
    private void SearchChanged(object sender,TextChangedEventArgs e){if(!updating&&active is null)Refresh();}
    private void SelectConversation(object sender,SelectionChangedEventArgs e){if(updating||active is not null||store is null||History.SelectedItem is not SavedConversation c)return;try{store.Select(c.Id);Refresh();}catch(Exception ex){Status.Text=ex.Message;}}
    private void NewConversation(object sender,RoutedEventArgs e){if(active is not null||store is null)return;try{store.Create();Composer.Text="";ChatPanel.Visibility=Visibility.Visible;SettingsPanel.Visibility=PendingPanel.Visibility=Visibility.Collapsed;PageTitle.Text="会客室";Refresh();}catch(Exception ex){Status.Text=ex.Message;}}
    private async void SendMessage(object sender,RoutedEventArgs e)
    {if(store is null||active is not null||string.IsNullOrWhiteSpace(Composer.Text))return;if(!ApiPolicy.ValidModel(config.Model)){Status.Text="请先配置 API 模型。";return;}var id=store.Selected.Id;var text=Composer.Text;var previous=store.Selected.Messages;var next=previous.Append(ChatMessage.Create("user",text)).ToArray();var token=new CancellationTokenSource();active=token;Send.IsEnabled=false;try{store.UpdateMessages(id,next);Composer.Text="";Refresh();Status.Text="正在等待 AI 回复…";var display=AppendBubble("assistant","");var context=ConversationMemory.Context(store.Selected);var answer=new System.Text.StringBuilder();await foreach(var chunk in api.Reply(config,settingsStore.LoadKey(config.BaseURL),context.Messages,"你是 VirtualChat 助手。以自然、简明的方式回应用户。",conversationMemory:context.Summary,cancellation:token.Token)){answer.Append(chunk);display.Text=answer.ToString();}if(answer.Length==0)throw new InvalidOperationException("API 无正文回复。");store.UpdateMessages(id,next.Append(ChatMessage.Create("assistant",answer.ToString())).ToArray());store.CompactMemory(id);Status.Text="已就绪";Refresh();}catch(OperationCanceledException){Status.Text="已取消";}catch(Exception ex){Status.Text=ex.Message;}finally{active=null;token.Dispose();Send.IsEnabled=true;}}
    private void SaveSettings(object sender,RoutedEventArgs e){if(active is not null)return;try{var value=new ApiSettings(BaseUrl.Text,ModelId.Text.Trim());settingsStore.Save(value,string.IsNullOrEmpty(ApiKey.Password)?null:ApiKey.Password);config=value;ApiKey.Password="";SettingsStatus.Text="已保存。";Refresh();}catch(Exception ex){SettingsStatus.Text=ex.Message;}}
    private void ThemeChanged(object sender,RoutedEventArgs e){if(sender is ToggleSwitch toggle)Root.RequestedTheme=toggle.IsOn?ElementTheme.Dark:ElementTheme.Light;}
}
