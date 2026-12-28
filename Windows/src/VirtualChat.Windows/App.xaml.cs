using Microsoft.UI.Xaml;
using VirtualChat.Windows.Services;
namespace VirtualChat.Windows;

public partial class App : Application
{
    private MainWindow? main;
    public App() => InitializeComponent();
    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        if (LocalSettings.Smoke && Environment.GetCommandLineArgs().Contains("--automation-fixture"))
        {
            var field=new Microsoft.UI.Xaml.Controls.TextBox { Header="FixtureText" };
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(field,"FixtureText");
            var button=new Microsoft.UI.Xaml.Controls.Button { Content="FixtureButton" };
            var window=new Window {Title="VirtualChat automation fixture",Content=new Microsoft.UI.Xaml.Controls.StackPanel {Children={field,button}}};
            button.Click+=(_,_)=>{if(field.Text=="ControlSample")window.Title="VirtualChat fixture passed";};
            window.Activate();
            var stop=new DispatcherTimer { Interval=TimeSpan.FromSeconds(30) };stop.Tick+=(_,_)=>{stop.Stop();window.Close();};stop.Start();
            return;
        }
        if (LocalSettings.Smoke) UnhandledException += (_, e) => Fail(e.Exception);
        try
        {
            main = new MainWindow();
            main.Activate();
        }
        catch (Exception e) when (LocalSettings.Smoke) { Fail(e); return; }
        if (LocalSettings.Smoke) main.DispatcherQueue.TryEnqueue(async () =>
        {
            try { await main.RunSmoke(); main.Close(); }
            catch (Exception e) { Fail(e); }
        });
    }
    static void Fail(Exception e)
    {
        File.AppendAllText(Path.Combine(Path.GetTempPath(), $"VirtualChat-{Environment.ProcessId}.log"),e.ToString());
        Environment.Exit(1);
    }
}
