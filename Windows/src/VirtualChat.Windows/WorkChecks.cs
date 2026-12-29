using VirtualChat.Core;
using VirtualChat.Windows.Services;
using System.Diagnostics;
using System.Text.Json;
namespace VirtualChat.Windows;

public sealed partial class MainWindow
{
    private static async Task DesktopCheck(Action<bool,string> check)
    {
        using var child=Process.Start(new ProcessStartInfo(Environment.ProcessPath!,"--smoke --automation-fixture"){UseShellExecute=false})!;
        try
        {
            using var timeout=new CancellationTokenSource(TimeSpan.FromSeconds(14));
            while(true)
            {
                child.Refresh();
                if(child.HasExited)throw new IOException("UI fixture exited");
                if(child.MainWindowTitle=="VirtualChat automation fixture")break;
                await Task.Delay(100,timeout.Token);
            }
            var driver=new SelectedWindow();
            driver.Choose(SelectedWindow.Choices().Single(x=>x.Pid==child.Id));
            async Task<string> Find(string label)
            {
                while(true)
                {
                    var result=await Task.Run(driver.Snapshot,timeout.Token);
                    var line=result.Split('\n').FirstOrDefault(x=>x.Contains(label));
                    if(line!=null)return line.Split(' ')[0];
                    await Task.Delay(160,timeout.Token);
                }
            }
            var edit=await Find("FixtureText");
            await Task.Run(()=>driver.Act(edit,driver.Describe(edit),"ControlSample"));
            var button=await Find("FixtureButton");
            await Task.Run(()=>driver.Act(button,driver.Describe(button),null));
            do {await Task.Delay(100,timeout.Token);child.Refresh();} while(child.MainWindowTitle!="VirtualChat fixture passed");
            check(true,"UI Automation window selection, edit and invoke");
        }
        finally{if(!child.HasExited)child.Kill();}
    }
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
            await DesktopCheck(check);
            try
            {
                await BrowseTool(new ToolStep("browser_start",default),default);
                var core=browserView!.CoreWebView2;
                const string fixture="https://fixture.virtualchat.test/";
                var pages=Directory.CreateDirectory(Path.Combine(LocalSettings.Root,"TestPage")).FullName;
                File.WriteAllText(Path.Combine(pages,"index.html"),"""
                    <!doctype html><html><body><button onclick="this.innerText='Pressed'">Demo</button></body></html>
                    """);
                core.SetVirtualHostNameToFolderMapping("fixture.virtualchat.test",pages,Microsoft.Web.WebView2.Core.CoreWebView2HostResourceAccessKind.DenyCors);
                var loaded=new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
                core.NavigationCompleted+=(_,e)=>{
                    if(!core.Source.StartsWith(fixture))return;
                    if(e.IsSuccess)loaded.TrySetResult();else loaded.TrySetException(new IOException("Fixture navigation failed "+e.WebErrorStatus));};
                await BrowseTool(new ToolStep("browser_navigate",JsonSerializer.SerializeToElement(new{url=fixture+"index.html"})),default);
                await loaded.Task.WaitAsync(TimeSpan.FromSeconds(10));
                var shot=await BrowseTool(new ToolStep("browser_snapshot",default),default);
                File.AppendAllText(log,$"Browser fixture {browserView.ActualWidth}x{browserView.ActualHeight}, {shot.Length} chars, {webNodes.Count} nodes\n");
                check(shot.Contains("Demo") && webNodes.Count==1,"WebView2 snapshot");
                var click=new ToolStep("browser_click",JsonSerializer.SerializeToElement(new{element=webNodes.Keys.First()}));
                await BrowseTool(click,default);
                check((await BrowseTool(new ToolStep("browser_snapshot",default),default)).Contains("Pressed"),"WebView2 button");
            }
            finally{previewWindow?.Close();}
        }
    }
}
