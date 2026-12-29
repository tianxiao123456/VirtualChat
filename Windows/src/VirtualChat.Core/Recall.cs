using System.Text.RegularExpressions;
using System.Text;
using System.Text.Json;
using UglyToad.PdfPig;
using UglyToad.PdfPig.DocumentLayoutAnalysis.TextExtractor;

namespace VirtualChat.Core;

public record Recollection(Guid Source,DateTimeOffset Date,int Priority,int Index,string Text);
public static partial class Recall
{
    static readonly string[] categories=["助手曾报告的结果","用户陈述","目标与计划","项目与进行中事项","决定与约定","自我描述","偏好与约束","更新与更正"];
    static readonly string[] hints=[
        "已完成 已确认 通过测试 已保存 已修复 已合并 结论 待确认 未完成 仍需 建议 不建议",
        "", "计划 打算 目标 想要 想做 下次 明天 需要 准备 试着",
        "项目 仓库 版本 正在 进度 接下来 待办 完成 问题 修复 功能 开发 文件 模型 素材 继续",
        "确定 决定 就按 确认 约好 同意 约定 选择 保留 采用 最终",
        "我叫 叫我 我的名字 我住 我的生日 我是 我使用 我用 我的设备 我的工作 我的职业 我的专业 我在",
        "喜欢 偏好 讨厌 不喜欢 希望 尽量 默认 一直 每次 必须 不要 要求 习惯 风格 优先 记住 以后 prefer",
        "更正 之前说错 改成 改为 不是 其实 不再 取消 以后改 更新为"];
    static readonly Regex Sensitive=new(@"api[ _-]?key|access[ _-]?token|bearer |secret[ _-]?key|password|密码|私钥|验证码|访问令牌|密钥|authorization|token=|-----begin |sk-|ghp_|github_pat_|[a-z0-9_-]{32}|[0-9]{11}",RegexOptions.IgnoreCase|RegexOptions.CultureInvariant|RegexOptions.NonBacktracking);
    static readonly string[][] keywords=hints.Select(s=>s.Split(' ')).ToArray();
    public static IEnumerable<Recollection> Extract(SavedConversation conversation,int start)
    {
        var results=new List<Recollection>();
        var seen=new HashSet<string>();
        for(int i=Math.Max(0,start);i<conversation.Messages.Count;i++)
        {
            var m=conversation.Messages[i];
            if(m.Role is not ("user" or "assistant") || Sensitive.IsMatch(m.Content))continue;
            foreach(var phrase in m.Content.Split("。！？；;!?\n\r".ToCharArray(),33).Take(32))
            {
                var value=TextElements.Compact(phrase);
                if(TextElements.Count(value)<3 || value.ToLowerInvariant() is "okay" or "没问题")continue;
                bool Match(int n)=>keywords[n].Any(x=>value.Contains(x,StringComparison.OrdinalIgnoreCase));
                int priority=m.Role=="assistant"?(Match(0)?0:-1):Enumerable.Range(2,6).Reverse().FirstOrDefault(Match,1);
                if(priority<0)continue;
                for(int j=0;j<5 && value.Length>0;j++)
                {
                    var part=TextElements.Take(value,420);value=value[part.Length..];
                    if(seen.Add(m.Role+part))results.Add(new(conversation.Id,conversation.UpdatedAt,priority,i,part));
                }
            }
        }
        return results.OrderByDescending(x=>x.Priority).ThenByDescending(x=>x.Index).Take(120);
    }
    public static string Context(IEnumerable<SavedConversation> chats,Preferences p,Guid? excluding)
    {
        if(!p.AutoMemory)return "";
        var groups=Records(chats.Where(x=>x.Id!=excluding),p).OrderByDescending(x=>x.UpdatedAt)
            .Select(r=>r.Entries.OrderByDescending(e=>Array.IndexOf(categories,e.Category)).ThenByDescending(e=>e.Order)
                .Select(e=>(record:r,entry:e)).ToArray()).ToArray();
        var seen=new HashSet<(string,string)>();var buffer=new StringBuilder();
        foreach(var (record,e) in groups.SelectMany(g=>g.Take(2))
            .Concat(groups.SelectMany(g=>g.Skip(2)).OrderByDescending(x=>Array.IndexOf(categories,x.entry.Category))))
        {
            if(!seen.Add((e.Role,e.Text)) || Sensitive.IsMatch(e.Text))continue;
            var origin=record.SourceID==null?"导入，未验证":e.Role=="assistant"?"助手报告，未核实":"用户陈述";
            var line=$"[{Epoch.AddSeconds(record.UpdatedAt):yyyy-MM-dd}｜{e.Category}｜{origin}] {e.Text}";
            if(buffer.Length+line.Length+1<=18000)buffer.Append(line).Append('\n');
        }
        return buffer.ToString();
    }
}

public static class Imports
{
    public const string Text="txt log md markdown json jsonl csv tsv yaml yml toml xml html css js jsx ts tsx py swift cs c h cpp hpp m mm rs go java kt sh sql rb ini conf r vue svelte";
    public const string Images="jpg jpeg png heic heif webp tif tiff gif bmp";
    public static void ValidateSource(string path)
    {
        var file=new FileInfo(path);
        if(!file.Exists || file.Name.StartsWith('.') || (file.Attributes&(FileAttributes.Hidden|FileAttributes.ReparsePoint|FileAttributes.System))!=0
            || file.Length is 0 or >12582912 || Path.GetFullPath(path).StartsWith(@"\\"))
            throw new InvalidDataException("只支持本机非隐藏普通文件，源文件最大 12 MiB。");
    }
    public static ChatAttachment Pdf(string path)
    {
        ValidateSource(path);
        using var stream=File.OpenRead(path);
        Span<byte> header=stackalloc byte[5];
        if(stream.Read(header)!=5 || !header.SequenceEqual("%PDF-"u8))throw new InvalidDataException("无效 PDF。");
        stream.Position=0;
        using var pdf=PdfDocument.Open(stream);
        if(pdf.IsEncrypted || pdf.NumberOfPages is <1 or >24)throw new InvalidDataException("只支持未加密、最多 24 页的 PDF。");
        var buffer=new StringBuilder();int bytes=0;
        foreach(var page in pdf.GetPages())
        {
            var content=ContentOrderTextExtractor.GetText(page);
            bytes+=Encoding.UTF8.GetByteCount(content)+1;
            if(bytes>262144)throw new InvalidDataException("PDF 文本超过 256 KiB。");
            buffer.Append(content).Append('\n');
        }
        string text=buffer.ToString().Trim();
        if(text.Length==0)throw new InvalidDataException("PDF 没有可提取的文字。");
        return new(Guid.NewGuid(),Path.GetFileName(path),"pdf","application/pdf",text,null);
    }
}
