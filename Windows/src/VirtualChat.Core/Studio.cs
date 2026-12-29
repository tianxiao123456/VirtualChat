using System.IO.Compression;
using System.Security.Cryptography;
using System.Text;

namespace VirtualChat.Core;

public sealed record Preferences
{
    public string Persona { get; init; } = "你是受小松绿公开角色启发的非官方 AI 伙伴，不是真人。用自然、温和的中文聊天，不编造真人私事。";
    public string Memory { get; init; } = "";
    public string Language {get;init;}="zh-Hans";
    public bool WorkAgent {get;init;}
    public bool CallAgent {get;init;}
    public bool Denoise {get;init;}=true;
    public bool Recheck {get;init;}=true;
    public bool Duplex {get;init;}=true;
    public bool FloatCall {get;init;}
    public bool ReduceMotion {get;init;}
    public bool Introduced {get;init;}
    public bool AutoMemory { get; init; }=true;
    public Dictionary<Guid,int> ClearedThrough {get;init;}=[];
    public RecallRecord[] ImportedRecall {get;init;}=[];
    public string[] RecallScopes {get;init;}=[];
    public bool Summary { get; init; } = true;
    public string WorkModel { get; init; } = "";
    public string CallModel { get; init; } = "";
    public int Theme { get; init; } = 2;
    public string[] Shortcuts {get;init;}=["Ctrl+Enter","Ctrl+N","Ctrl+,","Ctrl+Shift+M","Ctrl+.","Ctrl+Shift+O","Ctrl+Shift+B","Ctrl+Alt+L","Ctrl+Alt+M"];
    public string Name { get; init; } = "小松绿";
    public bool Fill { get; init; }
    public double Opacity { get; init; } = .17;
    public int Mark { get; init; }
    public int? Tint { get; init; }
    public Plugin[] Plugins { get; init; } = [];
    public string[] Favorites { get; init; } = [];
    public bool AutoPlay { get; init; } = true;
    public bool NightMute { get; init; }
    public string Profile { get; init; } = "";
    public string TimeZone { get; init; } = "";
    public int LocalMinutes(DateTimeOffset now)
    {
        var local = string.IsNullOrEmpty(TimeZone) ? now.ToLocalTime() : TimeZoneInfo.ConvertTime(now,TimeZoneInfo.FindSystemTimeZoneById(TimeZone));
        return local.Hour * 60 + local.Minute;
    }
    public bool Night(DateTimeOffset now) => LocalMinutes(now) is < 450 or >= 1080;
    public bool ReadReplies { get; init; }
    public int Voice { get; init; }
    public int Device { get; init; }
    public string Runtime { get; init; } = "";
    public string Reference { get; init; } = "";
    public string Transcript { get; init; } = "";
    public string Checkpoint { get; init; } = "";
    public string Weights { get; init; } = "";
    public string GeminiModel {get;init;}="gemini-3.8-flash-lite-tts";
    public string GeminiVoice {get;init;}="Kore";
    public string GeminiStyle {get;init;}="";
    public string CloudProject {get;init;}="";
    public string RvcRoot {get;init;}="";
    public string RvcModel {get;init;}="";
    public string CloudVoice { get; init; } = "zh-CN-Standard-A";
    public int Volume { get; init; } = 85;
    public string Recognizer { get; init; } = "";
    public string Background { get; init; } = "";
    public int ThemeAt(int hour) => Theme == 3 ? hour is >= 7 and < 18 ? 1 : 2 : Theme;
}

public static class Studio
{
    public static string Export(SavedConversation c, bool json)
    {
        var rows = c.Messages.Select(m => new { m.Role, m.Content, Files = m.Attachments.Select(a => a.DisplayName).ToArray() });
        return json ? System.Text.Json.JsonSerializer.Serialize(new { c.Title, Messages = rows },
            new System.Text.Json.JsonSerializerOptions { WriteIndented = true })
            : "# " + c.Title + "\n\n" + string.Join("\n\n", rows.Select(m =>
                "## " + (m.Role == "user" ? "我" : "VirtualChat") + "\n\n" + m.Content +
                (m.Files.Length == 0 ? "" : "\n\n附件 · " + string.Join(", ", m.Files))));
    }

    public static IEnumerable<string> Segments(string text, int max = 400)
    {
        if (max < 2) throw new ArgumentOutOfRangeException(nameof(max));
        var block = new StringBuilder();
        foreach (var rune in text.EnumerateRunes())
        {
            var s = rune.ToString();
            if (block.Length + s.Length > max) { yield return block.ToString(); block.Clear(); }
            block.Append(s);
            if (block.Length > max / 2 && "。！？；\n.!?".Contains(s))
            { yield return block.ToString(); block.Clear(); }
        }
        if (block.Length > 0) yield return block.ToString();
    }

    public static async Task InstallVoice(string archive, string root, CancellationToken cancel)
    {
        const string digest = "DFBF2152CF394A0ABA041AF09B65F8565AC6F4EBD6E59F6F285E2AE93F7B763D";
        string[] files = ["GPT_weights_v2/viridis-e4.ckpt", "SoVITS_weights_v2/viridis_e4_s688.pth",
                          "GPT_weights_v2/viridis-e6.ckpt", "SoVITS_weights_v2/viridis_e6_s1032.pth"];
        await using var input = File.OpenRead(archive);
        if (input.Length != 445186381 || Convert.ToHexString(await SHA256.HashDataAsync(input, cancel)) != digest)
            throw new InvalidDataException("声库 ZIP 校验失败，请选择原始 e4/e6 压缩包。");
        input.Position = 0;
        using var zip = new ZipArchive(input, ZipArchiveMode.Read);
        var temp = Directory.CreateDirectory(Path.Combine(root, Guid.NewGuid().ToString("N")));
        try
        {
            foreach (var path in files)
            {
                var entry = zip.GetEntry(path) ?? throw new InvalidDataException("声库缺少文件");
                var target = Path.Combine(temp.FullName, path);
                Directory.CreateDirectory(Path.GetDirectoryName(target)!);
                await using var src = entry.Open();
                await using var dst = File.Create(target);
                await src.CopyToAsync(dst, cancel);
            }
            Directory.Move(temp.FullName, Path.Combine(root, "Viridis-v1"));
        }
        finally { if (Directory.Exists(temp.FullName)) temp.Delete(true); }
    }
}
