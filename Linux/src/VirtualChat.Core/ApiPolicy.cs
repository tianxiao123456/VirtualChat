using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace VirtualChat.Core;

/// <summary>Portable port of the build-38 endpoint and call-routing rules.</summary>
public static partial class ApiPolicy
{
    public const string AnthropicVersion = "2026-10-21";
    public static Uri Endpoint(string raw)
    {
        var value = raw.Trim();
        if (!value.Contains("://", StringComparison.Ordinal) || value.Any(char.IsWhiteSpace) || value.Contains('\\') || value.Contains('%') ||
            !Uri.TryCreate(value, UriKind.Absolute, out var url) || string.IsNullOrEmpty(url.Host) ||
            url.UserInfo.Length != 0 || url.Query.Length != 0 || url.Fragment.Length != 0 ||
            !(url.Scheme == Uri.UriSchemeHttps || (url.Scheme == Uri.UriSchemeHttp &&
                (url.HostNameType == UriHostNameType.IPv6 ? url.Host.Trim('[', ']') == "::1" : url.Host is "localhost" or "127.0.0.1"))) || url.Port < 1)
            throw new ArgumentException("API 地址须为 HTTPS 或本机 HTTP，且不能包含凭据、查询或片段。", nameof(raw));
        // Uri canonicalizes some uncommon literal IP addresses and dot paths; reject ambiguous
        // authority or path spellings before any credential is associated with a destination.
        var authority = value[(value.IndexOf("://", StringComparison.Ordinal) + 3)..].Split('/')[0];
        if (url.Scheme == Uri.UriSchemeHttp && !Regex.IsMatch(authority, @"^(localhost|127\.0\.0\.1|\[::1\])(?::[0-9]{1,5})?$", RegexOptions.IgnoreCase|RegexOptions.CultureInvariant))
            throw new ArgumentException("本地 HTTP 地址无效。", nameof(raw));
        if (value.Split('/').Any(p => p is "." or "..")) throw new ArgumentException("API 路径无效。", nameof(raw));
        var path = url.AbsolutePath.TrimEnd('/');
        if (IsAnthropicOfficial(url) && path is "" or "/v1" or "/v1/messages") path = "/v1/messages";
        else if (!path.EndsWith("/chat/completions", StringComparison.Ordinal)) path += "/chat/completions";
        return new UriBuilder(url) { Path = path }.Uri;
    }
    public static bool IsAnthropicOfficial(Uri url) => url.Scheme == "https" && url.IdnHost == "api.anthropic.com" && url.Port == 443;
    public static bool IsNativeAnthropic(Uri url) => IsAnthropicOfficial(url) && url.AbsolutePath == "/v1/messages";
    public static bool ValidModel(string? model) => model is not null && model.Trim() is {Length: > 0} value &&
        new StringInfo(value).LengthInTextElements <= 256 && !value.Any(char.IsControl);
    public static string? CheckedEffort(string? effort) => effort switch
    {
        null or "auto" => null,
        "low" or "medium" or "high" => effort,
        _ => throw new ArgumentException("推理强度无效。", nameof(effort))
    };
    public static string Scope(string baseUrl, string account)
    {
        if (string.IsNullOrEmpty(account)) return "";
        return Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(account + "\0" + Endpoint(baseUrl).AbsoluteUri)));
    }
    private static readonly HashSet<string> Incompatible = new("tts audio video image images embedding embeddings rerank asr realtime live transcribe speech ocr robotics voice edit translate translation safety moderation search legal".Split(' '), StringComparer.Ordinal);
    private static HashSet<string> Tokens(string id) => Regex.Split(id.ToLowerInvariant(), @"[^\p{L}\p{N}]+").ToHashSet(StringComparer.Ordinal);
    public static bool IsFlash(string id)
    {
        var parts = Tokens(id);
        return ValidModel(id) && (parts.Contains("flash") || parts.Contains("glm") && parts.Contains("flashx")) && !parts.Overlaps(Incompatible);
    }
    public static string AutomaticCallModel(string current, IEnumerable<string> detected)
    {
        var flash = detected.Select(x => x.Trim()).Where(IsFlash).Distinct(StringComparer.Ordinal).ToArray();
        var stable = flash.Where(x => !Tokens(x).Overlaps(new[] {"preview", "exp", "experimental", "thinking"})).ToArray();
        var ranked = stable.Length == 0 ? flash : stable;
        if (ranked.Contains(current, StringComparer.Ordinal)) return current;
        var regular = ranked.Where(x => !Tokens(x).Contains("flashx")).ToArray();
        return (regular.Length == 0 ? ranked : regular).OrderByDescending(x => x, ModelComparer.Instance).FirstOrDefault() ?? current;
    }
    private sealed class ModelComparer : IComparer<string>
    {
        public static readonly ModelComparer Instance = new();
        public int Compare(string? x, string? y) => CultureInfo.InvariantCulture.CompareInfo.Compare(x, y, CompareOptions.IgnoreCase | CompareOptions.NumericOrdering);
    }
    public static Dictionary<string,object>? FlashOptions(Uri url, string model)
    {
        if (url.Scheme != "https" || url.Port != 443 || !IsFlash(model)) return null;
        var id = model.ToLowerInvariant();
        bool Prefix(params string[] values) => values.Any(x => id.StartsWith(x, StringComparison.Ordinal));
        return url.IdnHost switch
        {
            "open.bigmodel.cn" or "api.z.ai" when Prefix("glm-5.3-flash", "glm-5.4-flash") => new() { ["reasoning_effort"] = "low" },
            "open.bigmodel.cn" or "api.z.ai" when Prefix("glm-4.5-flash", "glm-4.7-flash") => new() { ["thinking"] = new { type = "disabled" } },
            "generativelanguage.googleapis.com" when Prefix("gemini-2.5-flash") => new() { ["reasoning_effort"] = "none" },
            "generativelanguage.googleapis.com" when Prefix("gemini-3-flash", "gemini-3.1-flash-lite") => new() { ["reasoning_effort"] = "minimal" },
            "api.deepseek.com" when Prefix("deepseek-v4-flash") => new() { ["thinking"] = new { type = "disabled" } },
            "dashscope.aliyuncs.com" or "dashscope-intl.aliyuncs.com" or "dashscope-us.aliyuncs.com" or "cn-hongkong.dashscope.aliyuncs.com" when Prefix("qwen") => new() { ["enable_thinking"] = false },
            _ => null
        };
    }
    // Selecting a model must not itself mutate the current model or account. The caller
    // applies only a confirmed, scoped choice when no call is active.
    public record CallChoice(string Scope, string EffectiveModel, string? ManualModel)
    {
        public bool CanConfirm(string liveScope, string liveAuto, bool callActive) => !callActive && Scope.Length == 64 && Scope == liveScope && ValidModel(EffectiveModel) && (ManualModel is null ? EffectiveModel == liveAuto : ManualModel == EffectiveModel);
    }
}
