using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using VirtualChat.Core;
using global::Windows.Graphics.Imaging;
using global::Windows.ApplicationModel.DataTransfer;
using global::Windows.Storage;
using global::Windows.Storage.Streams;

namespace VirtualChat.Windows;
public sealed partial class MainWindow
{
    private static async Task<byte[]> NormalizePicture(IRandomAccessStream input)
    {
        if(input.Size>20*1024*1024)throw new InvalidDataException("图片超过 20 MiB。");
        var decoder=await BitmapDecoder.CreateAsync(input);
        if((long)decoder.PixelWidth*decoder.PixelHeight>50000000)throw new InvalidDataException("图片尺寸过大。");
        var ratio=Math.Min(1,1536d/Math.Max(decoder.OrientedPixelWidth,decoder.OrientedPixelHeight));
        uint w=Math.Max(1,(uint)(decoder.PixelWidth*ratio)),h=Math.Max(1,(uint)(decoder.PixelHeight*ratio));
        var pixels=await decoder.GetPixelDataAsync(BitmapPixelFormat.Bgra8,BitmapAlphaMode.Ignore,
            new BitmapTransform {ScaledWidth=w,ScaledHeight=h},ExifOrientationMode.RespectExifOrientation,ColorManagementMode.ColorManageToSRgb);
        if(decoder.OrientedPixelWidth!=decoder.PixelWidth)(w,h)=(h,w);
        using var output=new InMemoryRandomAccessStream();
        var encoder=await BitmapEncoder.CreateAsync(BitmapEncoder.JpegEncoderId,output);
        encoder.SetPixelData(BitmapPixelFormat.Bgra8,BitmapAlphaMode.Ignore,w,h,96,96,pixels.DetachPixelData());
        await encoder.FlushAsync();
        if(output.Size>2097152)throw new InvalidDataException("图片转换后超过 2 MiB。");
        output.Seek(0);
        using var reader=new DataReader(output);
        var data=new byte[(int)output.Size];
        await reader.LoadAsync((uint)data.Length);reader.ReadBytes(data);
        return data;
    }
    private async Task IncludeFiles(ComposerDraft target,IEnumerable<IStorageItem> items)
    {
        var pending=new ComposerDraft();
        foreach(var item in items)
        {
            if(item is not StorageFile file)throw new InvalidDataException("请拖入文件。");
            if(file.FileType.ToLowerInvariant() is ".jpg" or ".jpeg" or ".png" or ".bmp")
            {
                using var input=await file.OpenReadAsync();
                pending.AddJpeg(Path.ChangeExtension(file.Name,".jpg"),await NormalizePicture(input));
            }
            else pending.AddTextFile(file.Path);
        }
        if(target!=draft)return;
        ChatAttachment.Validate([..draft.Files,..pending.Files]);
        foreach(var file in pending.Files)draft.AddSnapshot(file);
        RefreshFiles();
        Status.Text=working && !RemoteWork?"附件仅保存在本机":"发送后附件会提交给 "+new Uri(config.BaseURL).Host;
    }
    private void RegisterDrop(Border composer)
    {
        composer.AllowDrop=true;
        composer.DragOver+=(_,e)=>{
            if(e.DataView.Contains(StandardDataFormats.StorageItems))
            {e.AcceptedOperation=DataPackageOperation.Copy;e.Handled=true;}
        };
        composer.Drop+=async (_,e)=>{
            if(!e.DataView.Contains(StandardDataFormats.StorageItems))return;
            e.Handled=true;
            var deferral=e.GetDeferral();
            try {await IncludeFiles(draft,await e.DataView.GetStorageItemsAsync());}
            catch(Exception ex){Status.Text=ex.Message;}
            finally{deferral.Complete();}
        };
    }
}
