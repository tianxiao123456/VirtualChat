using Microsoft.UI.Xaml;
using VirtualChat.Windows.Services;
namespace VirtualChat.Windows;

public partial class App : Application
{
    private MainWindow? main;
    public App() => InitializeComponent();
    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        if (LocalSettings.Smoke) UnhandledException += (_, e) => Fail(e.Exception);
        main = new MainWindow();
        main.Activate();
        if (LocalSettings.Smoke) main.DispatcherQueue.TryEnqueue(async () =>
        {
            try { await main.RunSmoke(); main.Close(); }
            catch (Exception e) { Fail(e); }
        });
    }
    static void Fail(Exception e)
    {
        File.WriteAllText(Path.Combine(Path.GetTempPath(), $"VirtualChat-{Environment.ProcessId}.log"),e.ToString());
        Environment.Exit(1);
    }
}
