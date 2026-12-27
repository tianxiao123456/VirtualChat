using System.Security.Cryptography;
using System.Text;

namespace VirtualChat.Core;

/// <summary>Single-owner atomic archive. No access to an existing Mac archive unless explicitly imported.</summary>
public sealed class ConversationStore
{
    private readonly string path;
    private byte[] lastSaved;
    private ConversationArchive archive;
    public ConversationStore(string file)
    {
        path=Path.GetFullPath(file);Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        if(File.Exists(path)){lastSaved=File.ReadAllBytes(path);archive=ArchiveCodec.Decode(lastSaved);}
        else {var c=SavedConversation.Empty();archive=new(1,c.Id,[c]);lastSaved=ArchiveCodec.Encode(archive);WriteNew(lastSaved);}
    }
    public ConversationArchive Snapshot=>ArchiveCodec.Decode(ArchiveCodec.Encode(archive));
    public SavedConversation Selected=>Snapshot.Conversations.First(x=>x.Id==archive.SelectedId);
    public IReadOnlyList<SavedConversation> Conversations=>Snapshot.Conversations.OrderByDescending(x=>x.UpdatedAt).ThenBy(x=>x.Id).ToArray();
    public Guid Create()
    {
        if(Selected.Messages.Count==0)return archive.SelectedId;
        var existing=Conversations.FirstOrDefault(c=>c.Messages.Count==0);if(existing is not null){Select(existing.Id);return existing.Id;}
        var c=SavedConversation.Empty();Commit(archive with{SelectedId=c.Id,Conversations=archive.Conversations.Append(c).ToArray()});return c.Id;
    }
    public void Select(Guid id){if(!archive.Conversations.Any(x=>x.Id==id))throw new KeyNotFoundException();if(id!=archive.SelectedId)Commit(archive with{SelectedId=id});}
    public void Rename(Guid id,string title)
    {var name=TextElements.Compact(title);if(string.IsNullOrEmpty(name)||TextElements.Count(name)>80)throw new ArgumentException("会话名称无效。");Replace(id,c=>c with{Title=name,TitleIsManual=true,UpdatedAt=DateTimeOffset.UtcNow});}
    public void UpdateMessages(Guid id,IReadOnlyList<ChatMessage> messages)
    {foreach(var m in messages)m.Validate();Replace(id,c=>{var oldMemory=(c.Memory??[]).Where(p=>p.Valid(messages)&&c.Messages.Take(p.Through).Select(Fingerprint).SequenceEqual(messages.Take(p.Through).Select(Fingerprint))).ToArray();var title=c.TitleIsManual?c.Title:AutomaticTitle(messages);return c with{Messages=messages.ToArray(),Memory=oldMemory,Title=title,UpdatedAt=DateTimeOffset.UtcNow};});}
    private static string Fingerprint(ChatMessage m)=>System.Text.Json.JsonSerializer.Serialize(m);
    public void CompactMemory(Guid id)=>Replace(id,ConversationMemory.Compact);
    public IReadOnlyList<SavedConversation> Search(string query)=>Conversations.Where(c=>c.Title.Contains(query.Trim(),StringComparison.CurrentCultureIgnoreCase)||c.Messages.Any(m=>m.Content.Contains(query.Trim(),StringComparison.CurrentCultureIgnoreCase)||m.Attachments.Any(a=>a.DisplayName.Contains(query.Trim(),StringComparison.CurrentCultureIgnoreCase)))).ToArray();
    // The UI must first request explicit confirmation; no caller may use this as a silent cleanup operation.
    public void Remove(Guid id,bool confirmed)
    {if(!confirmed)throw new InvalidOperationException("须确认删除。");if(!archive.Conversations.Any(c=>c.Id==id))throw new KeyNotFoundException();var remain=archive.Conversations.Where(c=>c.Id!=id).ToArray();if(remain.Length==0)remain=[SavedConversation.Empty()];Commit(archive with{Conversations=remain,SelectedId=archive.SelectedId==id?remain.OrderByDescending(c=>c.UpdatedAt).First().Id:archive.SelectedId});}
    private static string AutomaticTitle(IReadOnlyList<ChatMessage> messages){var m=messages.FirstOrDefault(m=>m.Role=="user"&&(!string.IsNullOrWhiteSpace(m.Content)||m.Attachments.Count>0));if(m is null)return "新对话";var text=string.IsNullOrWhiteSpace(m.Content)?m.Attachments[0].DisplayName:TextElements.Compact(m.Content);return TextElements.Count(text)>42?TextElements.Take(text,42)+"…":text;}
    private void Replace(Guid id,Func<SavedConversation,SavedConversation> change){if(!archive.Conversations.Any(c=>c.Id==id))throw new KeyNotFoundException();Commit(archive with{Conversations=archive.Conversations.Select(c=>c.Id==id?change(c):c).ToArray()});}
    private void WriteNew(byte[] bytes){var temp=path+"."+Guid.NewGuid().ToString("N")+".tmp";try{using(var fs=new FileStream(temp,FileMode.CreateNew,FileAccess.Write,FileShare.None)){fs.Write(bytes);fs.Flush(true);}File.Move(temp,path,false);}finally{if(File.Exists(temp))File.Delete(temp);}}
    private void Commit(ConversationArchive next)
    {
        var bytes=ArchiveCodec.Encode(next);if(!File.Exists(path)||!CryptographicOperations.FixedTimeEquals(SHA256.HashData(File.ReadAllBytes(path)),SHA256.HashData(lastSaved)))throw new IOException("归档已被其他实例修改，未覆盖。");
        var temp=path+"."+Guid.NewGuid().ToString("N")+".tmp";try{using(var fs=new FileStream(temp,FileMode.CreateNew,FileAccess.Write,FileShare.None)){fs.Write(bytes);fs.Flush(true);}if(!File.Exists(path)||!File.ReadAllBytes(path).AsSpan().SequenceEqual(lastSaved))throw new IOException("归档已变更。");File.Move(temp,path,true);archive=ArchiveCodec.Decode(bytes);lastSaved=bytes;}finally{if(File.Exists(temp))File.Delete(temp);}
    }
}
