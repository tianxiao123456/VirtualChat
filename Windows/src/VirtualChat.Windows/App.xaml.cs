using Microsoft.UI.Xaml;
namespace VirtualChat.Windows;
public partial class App:Application
{
    private Window? main;
    public App()=>InitializeComponent();
    protected override void OnLaunched(LaunchActivatedEventArgs args){main=new MainWindow();main.Activate();}
}
