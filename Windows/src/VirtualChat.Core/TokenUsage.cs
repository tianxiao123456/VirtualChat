using System.Text.Json;

namespace VirtualChat.Core;

// Only the service authority, model and counters cross the transport boundary.
public sealed record UsageReport(string Feature, string Provider, string Model, long? Tokens);
public sealed record UsageRow(string Feature, string Provider, string Model, long Tokens, int Missing);
public sealed record UsageSummary(DateOnly Date, List<UsageRow> Today, List<UsageRow> Cumulative)
{
    public static string Breakdown(List<UsageRow> rows)
    {
        if (rows.Count == 0) return "暂无用量记录";
        var groups = rows.OrderBy(r => r.Feature).ThenBy(r => r.Provider).ThenBy(r => r.Model).GroupBy(r => r.Feature);
        return string.Join("\n", groups.Select(g =>
            $"{g.Key}    {g.Sum(r => r.Tokens):N0} Tokens\n" +
            string.Join("\n", g.Select(r => $"    {r.Provider} · {r.Model}    {r.Tokens:N0} Tokens" +
                (r.Missing > 0 ? $"   未提供用量：{r.Missing} 次" : "")))));
    }
}

public sealed class UsageLedger
{
    private readonly string file;
    private readonly Func<DateOnly> today;
    private UsageSummary state;
    public bool StorageError { get; private set; }
    private bool unreadable;

    public UsageLedger(string file, Func<DateOnly>? today = null)
    {
        this.file = file;
        this.today = today ?? (() => DateOnly.FromDateTime(DateTime.Now));
        state = new(this.today(), [], []);
        try
        {
            if (File.Exists(file))
            {
                var loaded = JsonSerializer.Deserialize<UsageSummary>(File.ReadAllBytes(file));
                if (loaded is not { Today: not null, Cumulative: not null }) throw new JsonException();
                state = loaded;
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
        {
            StorageError = unreadable = true;
        }
    }

    public UsageSummary Read()
    {
        var day = today();
        if (state.Date != day) state = new(day, [], state.Cumulative);
        return state;
    }

    public void Record(UsageReport report)
    {
        void Add(List<UsageRow> rows)
        {
            int index = rows.FindIndex(r => r.Feature == report.Feature && r.Provider == report.Provider && r.Model == report.Model);
            var current = index < 0 ? new UsageRow(report.Feature, report.Provider, report.Model, 0, 0) : rows[index];
            var next = current with {
                Tokens = current.Tokens + (report.Tokens ?? 0),
                Missing = current.Missing + (report.Tokens == null ? 1 : 0)
            };
            if (index < 0) rows.Add(next); else rows[index] = next;
        }
        var current = Read();
        Add(current.Today);
        Add(current.Cumulative);
        if (unreadable) return;
        var tmp = file + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(file))!);
            File.WriteAllBytes(tmp, JsonSerializer.SerializeToUtf8Bytes(current));
            File.Move(tmp, file, true);
            StorageError = false;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            StorageError = true;
            try { File.Delete(tmp); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
        }
    }
}

// Dispose is called once by the async iterator, including after a cancelled stream.
internal sealed class ResponseUsage(Uri url, string model, bool call, Action<UsageReport>? publish, bool work = false) : IDisposable
{
    private long? total, input, output;
    private long read, written;
    private bool awaitingDelta;

    public void Observe(JsonElement body)
    {
        if (body.ValueKind != JsonValueKind.Object) return;
        string? type = body.TryGetProperty("type", out var t) && t.ValueKind == JsonValueKind.String ? t.GetString() : null;
        if (type == "message_start" && body.TryGetProperty("message", out var start)) body = start;
        if (body.ValueKind != JsonValueKind.Object || !body.TryGetProperty("usage", out var usage) ||
            usage.ValueKind != JsonValueKind.Object) return;

        long? Count(string key) => usage.TryGetProperty(key, out var item) && item.ValueKind == JsonValueKind.Number &&
            item.TryGetInt64(out var n) && n is >= 0 and <= 1_000_000_000 ? n : null;
        if (type == "message_start") awaitingDelta = true;
        if (type == "message_delta") awaitingDelta = false;
        total = Count("total_tokens") ?? total;
        input = Count("prompt_tokens") ?? Count("input_tokens") ?? input;
        output = Count("completion_tokens") ?? Count("output_tokens") ?? output;
        if (usage.TryGetProperty("input_tokens", out _))
        {
            read = Count("cache_read_input_tokens") ?? read;
            written = Count("cache_creation_input_tokens") ?? written;
        }
    }

    public void Dispose() => publish?.Invoke(new(call ? "语音通话" : work ? "工作" : "陪聊", url.Authority, model,
        awaitingDelta ? null : total ?? (input + output + read + written)));
}
