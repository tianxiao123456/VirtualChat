using System.Text;

namespace VirtualChat.Core;

public sealed class WorkspaceChange
{
    public string FileName {get;}
    private readonly byte[]? before;
    private readonly byte[] after;
    private static readonly UTF8Encoding Utf8=new(false,true);
    public string Original=>before==null?"":Utf8.GetString(before).TrimStart('\uFEFF');
    public bool IsNew=>before==null;
    public WorkspaceChange(string project,string relative,string text)
    {
        var parts=relative.Replace('\\','/').Split('/');
        if(parts.Any(name=>string.IsNullOrWhiteSpace(name)||name.StartsWith('.')||name.EndsWith('.')||name.Trim()!=name ||
            name.Contains(':') || name.IndexOfAny(Path.GetInvalidFileNameChars())!=-1))
            throw new ArgumentException("请填写项目内相对路径，不能包含隐藏目录或特殊字符。");
        var ext=Path.GetExtension(relative).ToLowerInvariant();
        if(ext is not (".txt" or ".md" or ".json" or ".csv" or ".css" or ".html" or ".cs" or ".swift" or ".py" or ".ts" or ".js"))
            throw new InvalidDataException("仅支持文本、文档和常用源代码。");
        FileName=Path.GetFullPath(Path.Combine(project,Path.Combine(parts)));
        CheckPath();
        if(File.Exists(FileName))
        {
            before=Read();
            if(Original.Contains('\0'))throw new InvalidDataException("仅支持 UTF-8 文件。");
        }
        after=Utf8.GetBytes(text);
        if(after.Length>262144||text.Contains('\0'))throw new InvalidDataException("仅支持 256 KiB 以内的 UTF-8 文本。");
    }
    private void CheckPath()
    {
        for(var d=Directory.GetParent(FileName);d!=null;d=d.Parent)
            if(!d.Exists || d.Attributes.HasFlag(FileAttributes.ReparsePoint))throw new IOException("目录不存在或为链接。");
        var f=new FileInfo(FileName);
        if(f.LinkTarget!=null || (f.Exists && (f.Attributes&(FileAttributes.Hidden|FileAttributes.ReparsePoint|FileAttributes.System))!=0))
            throw new IOException("不支持链接、系统或隐藏文件。");
    }
    private byte[] Read()
    {
        using var stream=File.OpenRead(FileName);
        if(stream.Length>262144)throw new IOException("文件超过 256 KiB。");
        byte[] bytes=new byte[stream.Length];stream.ReadExactly(bytes);return bytes;
    }
    public void Apply()=>Replace(before,after);
    public void Undo()=>Replace(after,before);
    private void Replace(byte[]? expected,byte[]? next)
    {
        CheckPath();
        if(expected==null ? File.Exists(FileName) : !File.Exists(FileName)||!Read().SequenceEqual(expected))
            throw new IOException("文件已在别处更改，请重新预览。");
        if(next==null){File.Delete(FileName);return;}
        var tmp=FileName+"."+Guid.NewGuid().ToString("N")+".tmp";
        try
        {
            using(var stream=new FileStream(tmp,FileMode.CreateNew,FileAccess.Write,FileShare.None))stream.Write(next);
            File.Move(tmp,FileName,expected!=null);
        }
        finally {if(File.Exists(tmp))File.Delete(tmp);}
    }
}
