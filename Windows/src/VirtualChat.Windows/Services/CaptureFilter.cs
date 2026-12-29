using System.Runtime.InteropServices;
namespace VirtualChat.Windows.Services;

// Both outputs refer to the same input sample. Only the enhanced output drives VAD.
internal sealed class CaptureFilter : IDisposable
{
    const string Lib="vc_input_dsp.dll";
    static readonly object startup=new();
    [DllImport(Lib),DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)] static extern nint vc_input_dsp_create();
    [DllImport(Lib),DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)] static extern void vc_input_dsp_destroy(nint state);
    [DllImport(Lib),DefaultDllImportSearchPaths(DllImportSearchPath.AssemblyDirectory)] static extern void vc_input_dsp_process_pair(nint state,float[] source,[Out]float[] clean,[Out]float[] dry,uint count);
    private nint state;
    public CaptureFilter(bool enabled=true)
    {
        if(enabled)lock(startup)state=vc_input_dsp_create();
        if(enabled && state==0)throw new InvalidOperationException("RNNoise 初始化失败。");
    }
    public (float[] Clean,float[] Dry) Filter(float[] stream)
    {
        if(state==0)return (stream,stream);
        float[] clean=new float[stream.Length],dry=new float[stream.Length];
        vc_input_dsp_process_pair(state,stream,clean,dry,(uint)stream.Length);
        return (clean,dry);
    }
    public void Dispose(){if(state!=0){vc_input_dsp_destroy(state);state=0;}}
}
