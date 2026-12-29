using System.Text;

namespace VirtualChat.Core;

// A draft belongs to one conversation and is never automatically submitted.
public sealed class ComposerDraft
{
    public string Text { get; set; } = "";
    private readonly List<ChatAttachment> files = [];
    public IReadOnlyList<ChatAttachment> Files => files;
    public bool CanSubmit => files.Count > 0 || !string.IsNullOrWhiteSpace(Text);

    public void AddTextFile(string path)
    {
        const int limit = 262144;
        using var stream = File.OpenRead(path);
        if (!stream.CanSeek || stream.Length > limit) throw new InvalidDataException("请选择不超过 256 KiB 的 UTF-8 文本文件。");
        var bytes = new byte[limit + 1];
        int count = stream.ReadAtLeast(bytes, bytes.Length, throwOnEndOfStream: false);
        if (count > limit) throw new InvalidDataException("文件超过 256 KiB。");
        string text = new UTF8Encoding(false, true).GetString(bytes, 0, count).TrimStart('\uFEFF');
        if (text.Contains('\0')) throw new InvalidDataException("仅支持 UTF-8 文本文件。");
        var item = new ChatAttachment(Guid.NewGuid(), Path.GetFileName(path), "text", "text/plain", text, null);
        ChatAttachment.Validate([..files, item]);
        files.Add(item);
    }

    public void AddSnapshot(ChatAttachment item)
    {
        ChatAttachment.Validate([.. files, item]);
        files.Add(item);
    }
    public ReplyReference? Quote { get; set; }
    public void AddJpeg(string name, byte[] jpeg)
    {
        var item = new ChatAttachment(Guid.NewGuid(), name, "image", "image/jpeg", null, jpeg);
        ChatAttachment.Validate([.. files, item]);
        files.Add(item);
    }

    public void Remove(Guid id) => files.RemoveAll(a => a.Id == id);
    public ChatMessage Message() => new(Guid.NewGuid(), "user", Text.Trim(), [..files], Quote);

    public string Preview(SavedConversation conversation, bool local, bool includeSummary = true)
    {
        var context = ConversationMemory.Context(conversation);
        var history = local ? conversation.Messages : context.Messages.TakeLast(CanSubmit ? 23 : 24).ToArray();
        var content = CanSubmit ? history.Append(Message()) : history;
        var attachments = content.SelectMany(m => m.Attachments).ToArray();
        int characters = content.Sum(m => m.RequestText().Length) + attachments.Sum(a => a.Text?.Length ?? 0);
        string scope = local ? "仅保存在本机" : "对话与草稿（不含系统提示）";
        string summary = local || !includeSummary ? "" : $"\n会话摘要 · {context.Summary?.Length ?? 0} 字符";
        return $"{scope}\n历史 {history.Count} 条 · 草稿 {Text.Length} 字符\n正文及附件 {characters} 字符 · 附件 {attachments.Length} 个{summary}";
    }

    public static bool Matches(string query, string labels) =>
        query.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)
            .All(term => labels.Contains(term, StringComparison.OrdinalIgnoreCase));
}
