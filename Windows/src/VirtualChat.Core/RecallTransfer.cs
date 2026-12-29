using System.Text.Json;
using System.Text.Json.Serialization;

namespace VirtualChat.Core;

public sealed record RecallEntry(string Category,string Text,string Role,int Order);
public sealed record RecallRecord(Guid Id,double UpdatedAt,int ProcessedCount,RecallEntry[] Entries,
    [property:JsonPropertyName("sourceID")] Guid? SourceID=null,Guid? Boundary=null);

public static partial class Recall
{
    private sealed record Archive(int Version,RecallRecord[] Records);
    private static readonly DateTimeOffset Epoch=new(2001,1,1,0,0,0,TimeSpan.Zero);
    private static readonly JsonSerializerOptions Format=new()
    {
        PropertyNamingPolicy=JsonNamingPolicy.CamelCase,
        RespectRequiredConstructorParameters=true, RespectNullableAnnotations=true,
        DefaultIgnoreCondition=JsonIgnoreCondition.WhenWritingNull,
        Encoder=System.Text.Encodings.Web.JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };
    public const int Limit=16*1024*1024;
    private static RecallRecord[] Records(IEnumerable<SavedConversation> chats,Preferences p)
    {
        var local=chats.Select(c=>new RecallRecord(c.Id,(c.UpdatedAt-Epoch).TotalSeconds,c.Messages.Count,
            Extract(c,p.ClearedThrough.GetValueOrDefault(c.Id)).OrderBy(x=>x.Index)
            .Select(x=>new RecallEntry(categories[x.Priority],x.Text,x.Priority==0?"assistant":"user",x.Index)).ToArray(),
            c.Id,c.Messages.LastOrDefault()?.Id));
        return local.Concat(p.ImportedRecall).Where(x=>x.Entries.Length!=0).ToArray();
    }
    private static void Validate(Archive value)
    {
        if(value.Version!=1 || value.Records.Length>1500)throw new InvalidDataException("需要版本 1 记忆文件，最多 1500 组。");
        foreach(var record in value.Records)
        {
            if(record==null || record.Entries.Length>120 || record.ProcessedCount<0 ||
                !double.IsFinite(record.UpdatedAt) || record.UpdatedAt is < -63113904000 or > 252423993598 ||
                record.Entries.Any(e=>e==null || e.Order<0 || !categories.Contains(e.Category) ||
                e.Role is not ("user" or "assistant") || string.IsNullOrWhiteSpace(e.Text) ||
                TextElements.Count(e.Text)>420 || Sensitive.IsMatch(e.Text)))
                throw new InvalidDataException("记忆包含敏感内容、无效字段或超长条目。");
        }
    }
    public static byte[] Export(IEnumerable<SavedConversation> chats,Preferences p)
    {
        var archive=new Archive(1,Records(chats,p));
        Validate(archive);
        var bytes=JsonSerializer.SerializeToUtf8Bytes(archive,Format);
        if(bytes.Length>Limit)throw new InvalidDataException("记忆文件超过 16 MiB。");
        return bytes;
    }
    public static Preferences Merge(IEnumerable<SavedConversation> chats,Preferences p,byte[] bytes)
    {
        if(bytes.Length>Limit)throw new InvalidDataException("记忆文件超过 16 MiB。");
        Archive value;
        try { value=JsonSerializer.Deserialize<Archive>(bytes,Format)??throw new JsonException(); }
        catch(JsonException ex){throw new InvalidDataException("长期记忆 JSON 格式无效。",ex);}
        Validate(value);
        var known=Records(chats,p).Select(x=>JsonSerializer.Serialize(x.Entries,Format)).ToHashSet();
        var imported=p.ImportedRecall.ToList();
        foreach(var r in value.Records)
            if(r.Entries.Length>0 && known.Add(JsonSerializer.Serialize(r.Entries,Format)))
                imported.Add(new(Guid.NewGuid(),r.UpdatedAt,0,r.Entries));
        var merged=p with {ImportedRecall=imported.ToArray(),RecallScopes=[]};
        Export(chats,merged);
        return merged;
    }
}
