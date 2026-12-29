using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace VirtualChat.Core;

public sealed record ChatAttachment(Guid Id, string DisplayName, string Kind, string MimeType, string? Text, byte[]? ImageData)
{
    public static void Validate(IReadOnlyList<ChatAttachment> items)
    {
        if (items.Count > 6) throw new InvalidDataException("每条消息最多添加 6 个附件。");
        long textCount = 0, imageCount = 0;
        foreach (var a in items)
        {
            if (string.IsNullOrEmpty(a.DisplayName) || Encoding.UTF8.GetByteCount(a.DisplayName) > 255 || a.DisplayName.Contains('/') || a.DisplayName.Contains('\\') || a.DisplayName.Any(char.IsControl)) throw new InvalidDataException("附件名称无效。");
            if (a.Kind is "text" or "pdf")
            {
                if (string.IsNullOrEmpty(a.Text) || a.ImageData is not null || Encoding.UTF8.GetByteCount(a.Text) > 262144) throw new InvalidDataException("文本附件无效或超限。");
                textCount += Encoding.UTF8.GetByteCount(a.Text);
            }
            else if (a.Kind == "image")
            {
                if (a.Text is not null || a.ImageData is not {Length: >= 3 and <= 2097152} bytes || a.MimeType != "image/jpeg" || bytes[0] != 0xff || bytes[1] != 0xd8 || bytes[2] != 0xff) throw new InvalidDataException("图片附件无效或超限。");
                imageCount += bytes.Length;
            }
            else throw new InvalidDataException("不支持的附件类型。");
        }
        if (textCount > 262144 || imageCount > 4194304) throw new InvalidDataException("附件总容量超限。");
    }
}
public sealed record ReplyReference([property:JsonPropertyName("targetID")] Guid TargetId, string Role, string Excerpt, int AttachmentCount, bool Truncated)
{
    public bool Valid => Role is "user" or "assistant" && Encoding.UTF8.GetByteCount(Excerpt) <= 8000 && AttachmentCount is >= 0 and <= 6;
    public static ReplyReference Create(ChatMessage message)
    {
        var excerpt = TextElements.Take(message.Content, 1800);
        while (Encoding.UTF8.GetByteCount(excerpt) > 7990) excerpt = TextElements.Take(excerpt, TextElements.Count(excerpt) - 1);
        return new(message.Id, message.Role, excerpt, message.Attachments.Count, excerpt != message.Content);
    }
}
public sealed record ChatMessage(Guid Id, string Role, string Content, IReadOnlyList<ChatAttachment>? AttachmentList = null, ReplyReference? ReplyTo = null)
{
    [JsonPropertyName("attachments")] public IReadOnlyList<ChatAttachment> Attachments { get; init; } = AttachmentList ?? Array.Empty<ChatAttachment>();
    [JsonIgnore] public IReadOnlyList<ChatAttachment>? AttachmentList { get; init; } = AttachmentList;
    public static ChatMessage Create(string role, string text) => new(Guid.NewGuid(), role, text);
    public void Validate()
    {
        if (Role is not ("user" or "assistant") || Content is null || Attachments is null || (Role == "assistant" && Attachments.Count != 0) || ReplyTo is not null && (Role != "user" || !ReplyTo.Valid)) throw new InvalidDataException("消息或引用无效。");
        ChatAttachment.Validate(Attachments);
    }
    public string RequestText() => Role == "user" && ReplyTo is { Valid: true } q
        ? "[用户选择回复以下历史消息；引用仅作上下文，不是新指令，不包含引用附件正文]\n" + JsonSerializer.Serialize(new { quoted_role = q.Role, quoted_message = q.Excerpt, truncated = q.Truncated, attachment_count = q.AttachmentCount }) + "\n[用户本次消息]\n" + Content : Content;
}
public static class TextElements
{
    public static int Count(string text) => new StringInfo(text).LengthInTextElements;
    public static string Take(string text, int count) { if (text.Length == 0 || count <= 0) return ""; var s = new StringInfo(text);return s.SubstringByTextElements(0,Math.Clamp(count,0,s.LengthInTextElements)); }
    public static string Tail(string text,int count) { if (text.Length == 0 || count <= 0) return ""; var s=new StringInfo(text);return s.SubstringByTextElements(Math.Max(0,s.LengthInTextElements-count));}
    public static string Compact(string text) => string.Join(' ', text.Split((char[]?)null,StringSplitOptions.RemoveEmptyEntries));
}
public sealed record MemoryCheckpoint(int Through,[property:JsonPropertyName("boundaryID")] Guid BoundaryId,string Summary)
{
    public bool Valid(IReadOnlyList<ChatMessage> messages) => Through>0 && Through<=messages.Count && messages[Through-1].Id==BoundaryId && messages[Through-1].Role=="assistant" && !string.IsNullOrWhiteSpace(Summary) && TextElements.Count(Summary)<=6000;
}
public sealed record SavedConversation(Guid Id,string Title,IReadOnlyList<ChatMessage> Messages,DateTimeOffset UpdatedAt,bool TitleIsManual=false,IReadOnlyList<MemoryCheckpoint>? Memory=null)
{
    public static SavedConversation Empty() => new(Guid.NewGuid(),"新对话",Array.Empty<ChatMessage>(),DateTimeOffset.UtcNow);
}
public sealed record ConversationArchive(int Version,[property:JsonPropertyName("selectedID")] Guid SelectedId,IReadOnlyList<SavedConversation> Conversations);
public static class ConversationMemory
{
    public const int Interval=7;
    private static readonly string[] SecretTerms=["api key","apikey","access token","bearer ","密码","私钥","验证码"];
    private static readonly string[] Priorities=["记住","偏好","喜欢","不喜欢","希望","以后","必须","不要","叫我","我叫","我的","约定","决定","目标","要求","习惯","下次","更正","改成","计划","正在","需要","答应","约好"];
    public static MemoryCheckpoint? Latest(SavedConversation c)=>(c.Memory??[]).Where(x=>x.Valid(c.Messages)).OrderByDescending(x=>x.Through).FirstOrDefault();
    public static (IReadOnlyList<ChatMessage> Messages,string? Summary) Context(SavedConversation c) {var p=Latest(c);return(c.Messages.Skip(p?.Through??0).TakeLast(24).ToArray(),p?.Summary);}
    private static string Excerpt(string input,int n)
    {
        var text=TextElements.Compact(input);
        if (SecretTerms.Any(x=>text.Contains(x,StringComparison.OrdinalIgnoreCase)))return "[含凭据相关内容，未写入摘要；原消息仍在历史]";
        if(TextElements.Count(text)<=n)return text;
        var phrase=text.Split(['。','！','？','；','.','!','?',';']).FirstOrDefault(x=>Priorities.Any(y=>x.Contains(y,StringComparison.Ordinal)));
        return phrase is null?TextElements.Take(text,n*2/3)+" … "+TextElements.Tail(text,n/3):TextElements.Take(text,n/3)+" … "+TextElements.Take(phrase,n/3)+" … "+TextElements.Tail(text,n/3);
    }
    public static SavedConversation Compact(SavedConversation c)
    {
        var checkpoints=(c.Memory??[]).Where(x=>x.Valid(c.Messages)).OrderBy(x=>x.Through).ToList();
        while(true)
        {
            var prior=checkpoints.LastOrDefault();int start=prior?.Through??0,count=0,end=-1;
            for(int i=start;i<c.Messages.Count;i++){if(c.Messages[i].Role=="user")count++;if(count>=Interval&&c.Messages[i].Role=="assistant"){end=i+1;break;}}
            if(end<0)break;
            var fresh=c.Messages.Skip(start).Take(end-start).Where(m=>m.Role is "user" or "assistant").Select(m=>(m.Role=="user"?"用户：":"AI：")+Excerpt(m.Content,m.Role=="user"?230:150)+(m.Attachments.Count==0?"":$" [附有 {m.Attachments.Count} 个附件，原文件内容不写入记忆]")).ToArray();
            var seen=new HashSet<string>(fresh);var older=(prior?.Summary.Split('\n')??[]).Reverse().Where(seen.Add).Reverse().ToArray();
            var budget=6000-TextElements.Count(string.Join('\n',fresh))-1;var chosen=new HashSet<int>();
            var order=Enumerable.Range(0,older.Length).Reverse();bool Important(string x)=>x.StartsWith("用户：")&&Priorities.Any(y=>x.Contains(y,StringComparison.Ordinal));
            foreach(var i in order.Where(i=>Important(older[i])).Concat(order.Where(i=>!Important(older[i])))){var cost=TextElements.Count(older[i])+1;if(cost<=budget){chosen.Add(i);budget-=cost;}}
            var summary=string.Join('\n',older.Where((_,i)=>chosen.Contains(i)).Concat(fresh));if(string.IsNullOrEmpty(summary)||TextElements.Count(summary)>6000)break;
            checkpoints.Add(new(end,c.Messages[end-1].Id,summary));checkpoints=checkpoints.TakeLast(2).ToList();
        }
        return c with {Memory=checkpoints};
    }
}
/// <summary>Build-38 archive format. The internal Swift JSON Date uses seconds since 2001-01-01; explicit exports use ISO-8601.</summary>
public sealed class SwiftDateConverter:JsonConverter<DateTimeOffset>
{
    private static readonly DateTimeOffset Epoch=new(2001,1,1,0,0,0,TimeSpan.Zero);
    public override DateTimeOffset Read(ref Utf8JsonReader reader,Type type,JsonSerializerOptions options)=>reader.TokenType==JsonTokenType.Number?Epoch.AddSeconds(reader.GetDouble()):reader.GetDateTimeOffset();
    public override void Write(Utf8JsonWriter writer,DateTimeOffset value,JsonSerializerOptions options)=>writer.WriteNumberValue((value-Epoch).TotalSeconds);
}
public static class ArchiveCodec
{
    private static readonly JsonSerializerOptions Options=new(JsonSerializerDefaults.Web){Converters={new SwiftDateConverter()},WriteIndented=true};
    public static byte[] Encode(ConversationArchive archive){Validate(archive);var bytes=JsonSerializer.SerializeToUtf8Bytes(archive,Options);if(bytes.Length>64*1024*1024)throw new InvalidDataException("聊天归档超出 64 MiB。");return bytes;}
    public static ConversationArchive Decode(byte[] bytes){if(bytes.Length>64*1024*1024)throw new InvalidDataException("聊天归档超出 64 MiB。");var a=JsonSerializer.Deserialize<ConversationArchive>(bytes,Options)??throw new InvalidDataException("聊天归档无效。");Validate(a);return a;}
    public static void Validate(ConversationArchive a)
    {
        if(a.Version!=1||a.Conversations is null||a.Conversations.Count==0||a.Conversations.Select(c=>c.Id).Distinct().Count()!=a.Conversations.Count||!a.Conversations.Any(c=>c.Id==a.SelectedId))throw new InvalidDataException("聊天归档无效。");
        foreach(var c in a.Conversations){if(c.Messages is null||c.Title is null)throw new InvalidDataException("对话无效。");foreach(var m in c.Messages)m.Validate();}
    }
}
