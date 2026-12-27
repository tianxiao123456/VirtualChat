using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using VirtualChat.Core;

namespace VirtualChat.Windows.Services;

/// <summary>Production Windows data namespace; no automatic migration from Mac or existing voicebank.</summary>
public sealed class LocalSettings
{
    public static string Root=>Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"VirtualChat","Windows");
    private static string SettingsPath=>Path.Combine(Root,"api-settings-v1.json");
    private static string CredentialPath(string baseUrl)=>Path.Combine(Root,"credentials",ApiPolicy.Scope(baseUrl,"default")+".bin");
    public ApiSettings Load(){if(!File.Exists(SettingsPath))return new("https://api.openai.com/v1","");return JsonSerializer.Deserialize<ApiSettings>(File.ReadAllBytes(SettingsPath))??throw new InvalidDataException("API 配置无法读取，未覆盖。");}
    public string LoadKey(string baseUrl){var p=CredentialPath(baseUrl);if(!File.Exists(p))return "";var entropy=Encoding.UTF8.GetBytes(ApiPolicy.Scope(baseUrl,"default"));var clear=ProtectedData.Unprotect(File.ReadAllBytes(p),entropy,DataProtectionScope.CurrentUser);try{return Encoding.UTF8.GetString(clear);}finally{CryptographicOperations.ZeroMemory(clear);}}
    public void Save(ApiSettings value,string? newKey)
    {
        _=ApiPolicy.Endpoint(value.BaseURL);if(!ApiPolicy.ValidModel(value.Model))throw new ArgumentException("请填写模型 ID。");
        if(newKey is not null){if(newKey.Any(char.IsControl))throw new ArgumentException("API Key 无效。");var clear=Encoding.UTF8.GetBytes(newKey.Trim());try{var encrypted=ProtectedData.Protect(clear,Encoding.UTF8.GetBytes(ApiPolicy.Scope(value.BaseURL,"default")),DataProtectionScope.CurrentUser);Write(CredentialPath(value.BaseURL),encrypted);}finally{CryptographicOperations.ZeroMemory(clear);}}
        Write(SettingsPath,JsonSerializer.SerializeToUtf8Bytes(value));
    }
    private static void Write(string path,byte[] bytes){Directory.CreateDirectory(Path.GetDirectoryName(path)!);var tmp=path+"."+Guid.NewGuid().ToString("N")+".tmp";try{using(var f=new FileStream(tmp,FileMode.CreateNew,FileAccess.Write,FileShare.None)){f.Write(bytes);f.Flush(true);}File.Move(tmp,path,true);}finally{if(File.Exists(tmp))File.Delete(tmp);}}
}
