using System.Runtime.InteropServices;
using VirtualChat.Core;

namespace VirtualChat.Linux;

internal static class Program
{
    static int Main(string[] args)
    {
        if (!OperatingSystem.IsLinux()) { Console.Error.WriteLine("Linux is required."); return 2; }
        if (args is ["--smoke"] or ["--gui-smoke"])
        {
            string temp = Directory.CreateTempSubdirectory("virtualchat-test-").FullName;
            try
            {
                var path = Path.Combine(temp, "sessions.json");
                var fixture = new ConversationStore(path);
                if (args[0] == "--gui-smoke") return Desktop.Run(fixture, path, true);
                AddLocal(fixture, "本地草稿");
                if (new ConversationStore(path).Selected.Messages.Single().Content != "本地草稿") return 1;
                Console.WriteLine("PASS offline archive roundtrip"); return 0;
            }
            catch(Exception e) { Console.Error.WriteLine(e.Message); return 1; }
            finally { Directory.Delete(temp, recursive:true); }
        }
        if (args.Length != 0) { Console.Error.WriteLine("Usage: VirtualChat.Linux [--smoke|--gui-smoke]"); return 2; }
        try
        {
            if (!Desktop.Init()) return 2;
            var data = Environment.GetEnvironmentVariable("XDG_DATA_HOME");
            if (string.IsNullOrEmpty(data) || !Path.IsPathFullyQualified(data))
                data = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "share");
            var dir = Path.Combine(data, "virtualchat-linux");
            Directory.CreateDirectory(dir, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
            if (new DirectoryInfo(dir).LinkTarget != null) throw new IOException("数据目录不能使用符号链接。");
            File.SetUnixFileMode(dir, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
            var path = Path.Combine(dir, "sessions.json");
            if (new FileInfo(path).LinkTarget != null) throw new IOException("归档不能使用符号链接。");
            return Desktop.Run(new ConversationStore(path), path, false, initialized:true);
        }
        catch (Exception e) { Console.Error.WriteLine(e.Message); return 1; }
    }

    internal static void AddLocal(ConversationStore store, string text)
    {
        if (string.IsNullOrWhiteSpace(text)) return;
        var c = store.Selected;
        store.UpdateMessages(c.Id, c.Messages.Append(ChatMessage.Create("user", text.Trim())).ToArray());
    }
}
