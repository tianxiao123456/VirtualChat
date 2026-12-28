using System.Diagnostics;
using System.Xml.Linq;
using VirtualChat.Core;
namespace VirtualChat.Windows.Services;

internal static class IsolatedTools
{
    public static string Sandbox=>Path.Combine(Environment.SystemDirectory,"WindowsSandbox.exe");
    public static string Exe(string program)=>program switch{
        "python3"=>"python.exe","node"=>"node.exe","blender"=>"blender.exe","clang"=>"clang.exe","swift"=>"swift.exe",
        _=>throw new InvalidDataException("禁止的程序。")};
    private static XElement Map(string host,string guest,bool readOnly)=>new("MappedFolder",
        new XElement("HostFolder",host),new XElement("SandboxFolder",guest),new XElement("ReadOnly",readOnly?"true":"false"));
    public static async Task<string> Run(string program,string runtime,string ext,string flag,string source,CancellationToken ct)
    {
        if(!File.Exists(Sandbox))throw new InvalidOperationException("未找到 Windows Sandbox。");
        var dir=Directory.CreateTempSubdirectory("VirtualChatSandbox-");
        var input=dir.CreateSubdirectory("input").FullName;
        var output=dir.CreateSubdirectory("output").FullName;
        try
        {
            var file="source"+ext;
            File.WriteAllText(Path.Combine(input,file),source);
            // Only fixed switches and filenames enter the guest command. No model-supplied shell text.
            string args=program=="blender"?"--background --factory-startup --disable-autoexec --python-exit-code 1 --python":
                program=="python3"?"-I -B":flag;
            string command=$"""
            @echo off
            cd /d C:\VCInput
            C:\VCTool\{Exe(program)} {args} {file} >C:\VCResult\stdout.txt 2>&1
            echo %errorlevel% >C:\VCResult\exit.txt
            shutdown.exe /s /t 0
            """;
            File.WriteAllText(Path.Combine(input,"run.cmd"),command.ReplaceLineEndings("\r\n"),System.Text.Encoding.ASCII);
            var config=new XElement("Configuration",new XElement("Networking","Disable"),new XElement("ClipboardRedirection","Disable"),
                new XElement("AudioInput","Disable"),new XElement("VideoInput","Disable"),new XElement("VGpu","Disable"),
                new XElement("MappedFolders",Map(input,@"C:\VCInput",true),Map(runtime,@"C:\VCTool",true),Map(output,@"C:\VCResult",false)),
                new XElement("LogonCommand",new XElement("Command",@"cmd.exe /d /c C:\VCInput\run.cmd")));
            var path=Path.Combine(dir.FullName,"run.wsb");config.Save(path);
            var info=new ProcessStartInfo(Sandbox){UseShellExecute=false};info.ArgumentList.Add(path);
            using var process=Process.Start(info)??throw new InvalidOperationException("无法启动 Windows Sandbox。");
            using var timeout=CancellationTokenSource.CreateLinkedTokenSource(ct);timeout.CancelAfter(TimeSpan.FromMinutes(3));
            try
            {
                while(!File.Exists(Path.Combine(output,"exit.txt")))await Task.Delay(400,timeout.Token);
                var code=Read(output,"exit.txt").Trim();
                if(!int.TryParse(code,out var exit))throw new IOException("无效的退出状态。");
                return $"沙箱退出码 {exit}\n"+Read(output,"stdout.txt");
            }
            finally {if(!process.HasExited)process.Kill(true);}
        }
        finally {try{dir.Delete(true);}catch(IOException){}catch(UnauthorizedAccessException){}}
    }
    private static string Read(string root,string file)
    {
        var path=ToolStep.Resolve(root,file);
        using var stream=File.OpenRead(path);
        if(stream.Length>65536)throw new IOException("命令输出超过 64 KiB。");
        byte[] bytes=new byte[stream.Length];stream.ReadExactly(bytes);return System.Text.Encoding.UTF8.GetString(bytes);
    }
    public static async Task<string> Git(string root,ToolStep step,CancellationToken ct)
    {
        var binary=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),"Git","cmd","git.exe");
        if(!File.Exists(binary))throw new InvalidOperationException("需要在 Program Files 安装 Git for Windows。");
        if(!Directory.Exists(Path.Combine(root,".git")) || File.GetAttributes(Path.Combine(root,".git")).HasFlag(FileAttributes.ReparsePoint))
            throw new InvalidOperationException("请选择普通 Git 工作树根目录。");
        var info=new ProcessStartInfo(binary){UseShellExecute=false,CreateNoWindow=true,RedirectStandardOutput=true,RedirectStandardError=true,WorkingDirectory=root};
        info.Environment["GIT_TERMINAL_PROMPT"]="0";info.Environment["GIT_OPTIONAL_LOCKS"]="0";
        info.Environment["GIT_CONFIG_NOSYSTEM"]="1";info.Environment["GIT_CONFIG_GLOBAL"]="NUL";info.Environment["GIT_NO_LAZY_FETCH"]="1";
        foreach(var arg in new[]{"--no-pager","-c","core.fsmonitor=false","-c","core.hooksPath=NUL","-c","submodule.recurse=false"})
            info.ArgumentList.Add(arg);
        bool status=step.Name=="git_status";
        if(!status && step.Name!="git_diff")throw new InvalidOperationException();
        foreach(var arg in status?new[]{"status","--short","--branch","--ignore-submodules=all"}:
            new[]{"diff","--no-ext-diff","--no-textconv","--ignore-submodules=all","--no-color"})
            info.ArgumentList.Add(arg);
        if(!status && step.Get("scope")=="staged")info.ArgumentList.Add("--cached");
        info.ArgumentList.Add("--");
        using var job=Process.Start(info)??throw new IOException("Git 启动失败。");
        using var limit=CancellationTokenSource.CreateLinkedTokenSource(ct);limit.CancelAfter(TimeSpan.FromSeconds(15));
        using var stop=limit.Token.Register(()=>{try{if(!job.HasExited)job.Kill(true);}catch(InvalidOperationException){}});
        async Task<string> ReadPipe(StreamReader reader)
        {
            var data=new char[64001];int n=await reader.ReadBlockAsync(data,limit.Token);
            if(n>64000){limit.Cancel();throw new IOException("Git 输出过长。");}return new string(data,0,n);
        }
        var outputs=await Task.WhenAll(ReadPipe(job.StandardOutput),ReadPipe(job.StandardError));
        await job.WaitForExitAsync(limit.Token);
        if(job.ExitCode!=0)throw new IOException(outputs[1]);
        return outputs[0];
    }
}
