using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using VirtualChat.Core;

namespace VirtualChat.Windows.Services;

public sealed class LocalSettings
{
    public static bool Smoke => Environment.GetCommandLineArgs().Contains("--smoke");
    public static string Root { get; } = Smoke ? Directory.CreateTempSubdirectory("VirtualChatCheck").FullName :
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"VirtualChat","Windows");
    static string PathFor(string file) => Path.Combine(Root, file + ".json");
    static T Read<T>(string file, T fallback) => !File.Exists(PathFor(file)) ? fallback :
        JsonSerializer.Deserialize<T>(File.ReadAllBytes(PathFor(file))) ?? throw new InvalidDataException("无法读取本地设置。");
    public ApiSettings Load() => Read("api-settings-v1", new ApiSettings("https://api.openai.com/v1",""));
    public Preferences Options() => Read("studio-v1", new Preferences());
    public void Save(Preferences value) => Write(PathFor("studio-v1"), JsonSerializer.SerializeToUtf8Bytes(value));
    public ApiSettings[] Profiles() => Read("profiles-v1", Array.Empty<ApiSettings>());
    static string CredentialPath(string scope) => Path.Combine(Root,"credentials",scope+".bin");
    public string LoadKey(ApiSettings value) => Secret(ApiPolicy.Scope(value.BaseURL, value.Account));
    public string Secret(string scope)
    {
        var file = CredentialPath(scope);
        if (!File.Exists(file)) return "";
        var bytes = ProtectedData.Unprotect(File.ReadAllBytes(file),Encoding.UTF8.GetBytes(scope),DataProtectionScope.CurrentUser);
        try { return Encoding.UTF8.GetString(bytes); }
        finally { CryptographicOperations.ZeroMemory(bytes); }
    }
    public void RemovePluginKey(Plugin p)=>File.Delete(CredentialPath(p.Scope));
    public void StoreKey(string scope, string newKey)
    {
        if (newKey.Length == 0) return;
        if (newKey.Any(char.IsControl)) throw new ArgumentException("密钥无效。");
        var clear = Encoding.UTF8.GetBytes(newKey.Trim());
        try { Write(CredentialPath(scope), ProtectedData.Protect(clear,Encoding.UTF8.GetBytes(scope),DataProtectionScope.CurrentUser)); }
        finally { CryptographicOperations.ZeroMemory(clear); }
    }
    public void Save(ApiSettings value, string newKey)
    {
        if (!ApiPolicy.ValidModel(value.Model) || string.IsNullOrWhiteSpace(value.Account)) throw new ArgumentException("请填写账户名称和模型 ID。");
        var scope = ApiPolicy.Scope(value.BaseURL, value.Account);
        var profiles = Profiles().Where(x => ApiPolicy.Scope(x.BaseURL, x.Account) != scope).Prepend(value).ToArray();
        StoreKey(scope, newKey);
        Write(PathFor("profiles-v1"),JsonSerializer.SerializeToUtf8Bytes(profiles));
        Write(PathFor("api-settings-v1"),JsonSerializer.SerializeToUtf8Bytes(value));
    }
    static void Write(string path, byte[] bytes)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var tmp=path+"."+Guid.NewGuid().ToString("N")+".tmp";
        try
        {
            using (var f=new FileStream(tmp,FileMode.CreateNew,FileAccess.Write,FileShare.None)) { f.Write(bytes); f.Flush(true); }
            File.Move(tmp,path,true);
        }
        finally { if(File.Exists(tmp)) File.Delete(tmp); }
    }
}
