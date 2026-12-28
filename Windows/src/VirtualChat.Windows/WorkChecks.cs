using VirtualChat.Core;
using VirtualChat.Windows.Services;
using System.Diagnostics;
using System.Text.Json;
namespace VirtualChat.Windows;

public sealed partial class MainWindow
{
    private async Task CheckWork(Action<bool,string> check,string log)
    {
        var root=Directory.CreateDirectory(Path.Combine(LocalSettings.Root,"WorkFixture")).FullName;
        var binary=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"Git","cmd","git.exe");
        if(File.Exists(binary))
        {
            using var init=Process.Start(new ProcessStartInfo(binary,"init --quiet"){WorkingDirectory=root,UseShellExecute=false,CreateNoWindow=true})!;
            await init.WaitForExitAsync();
            File.WriteAllText(Path.Combine(root,"example.txt"),"test");
            string result=await IsolatedTools.Git(root,new ToolStep("git_status",default),default);
            check(result.Contains("example.txt"),"workspace git status");
        }
        else File.AppendAllText(log,"SKIP Git runtime unavailable\n");
        if(!File.Exists(IsolatedTools.Sandbox))File.AppendAllText(log,"SKIP Windows Sandbox unavailable\n");
        check((await Task.Run(SelectedWindow.Choices)).All(t=>t.Pid!=Environment.ProcessId),"target window excludes self");
        if(Environment.GetCommandLineArgs().Contains("--integrations"))
        {
            try
            {
                await BrowseTool(new ToolStep("browser_start",default),default);
                var core=browserView!.CoreWebView2;
                var loaded=new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                core.NavigationCompleted+=(_,e)=>loaded.TrySetResult();
                core.NavigateToString("<html><body><button onclick=\"this.innerText='Pressed'\">Demo</button></body></html>");
                await loaded.Task.WaitAsync(TimeSpan.FromSeconds(10));
                var shot=await BrowseTool(new ToolStep("browser_snapshot",default),default);
                check(shot.Contains("Demo") && webNodes.Count==1,"WebView2 snapshot");
                var click=new ToolStep("browser_click",JsonSerializer.SerializeToElement(new{element=webNodes.Keys.First()}));
                await BrowseTool(click,default);
                check((await BrowseTool(new ToolStep("browser_snapshot",default),default)).Contains("Pressed"),"WebView2 button");
            }
            finally{previewWindow?.Close();}
        }
    }
}
