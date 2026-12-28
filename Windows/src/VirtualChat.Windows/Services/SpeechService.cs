using System.Diagnostics;
using System.Net.Http;
using System.Net.Http.Json;
using System.Speech.Recognition;
using System.Speech.Synthesis;
using System.Text;
using System.Text.Json;
using VirtualChat.Core;

namespace VirtualChat.Windows.Services;

internal sealed class SpeechService : IDisposable
{
    private Process? worker;
    private Preferences? loaded;
    private readonly SemaphoreSlim gate = new(1);
    private readonly HttpClient http = new(new HttpClientHandler { AllowAutoRedirect = false }) { MaxResponseContentBufferSize = 32 << 20 };
    public static string Library => Directory.CreateDirectory(Path.Combine(LocalSettings.Root,"Audio")).FullName;
    public string DeviceName { get; private set; } = "";

    public static async Task<string> Listen(string culture, CancellationToken token)
    {
        using var engine = string.IsNullOrEmpty(culture) ? new SpeechRecognitionEngine() :
            new SpeechRecognitionEngine(System.Globalization.CultureInfo.GetCultureInfo(culture));
        engine.LoadGrammar(new DictationGrammar());
        engine.SetInputToDefaultAudioDevice();
        engine.InitialSilenceTimeout = TimeSpan.FromSeconds(10);
        engine.EndSilenceTimeout = TimeSpan.FromMilliseconds(700);
        var done = new TaskCompletionSource<string>(TaskCreationOptions.RunContinuationsAsynchronously);
        engine.RecognizeCompleted += (_, e) =>
        {
            if (e.Error != null) done.TrySetException(e.Error);
            else if (e.Cancelled) done.TrySetCanceled();
            else done.TrySetResult(e.Result is { Confidence: >= 0.35f } r ? r.Text : "");
        };
        engine.RecognizeAsync(RecognizeMode.Single);
        using var registration = token.Register(() => engine.RecognizeAsyncCancel());
        return await done.Task;
    }

    public async Task<string> Generate(string text, Preferences options, string googleKey, CancellationToken ct, bool temporary=false)
    {
        if (string.IsNullOrWhiteSpace(text) || text.Length > 6000) throw new ArgumentException("请输入 1–6000 字。");
        var path = Path.Combine(temporary ? Path.GetTempPath() : Library, $"VirtualChat-{DateTime.Now:yyyyMMdd-HHmmss}-{Guid.NewGuid():N}.wav");
        var temp = path + ".part";
        await gate.WaitAsync(ct);
        try
        {
            DeviceName = "Windows";
            if (options.Voice is 0 or 6)
            {
                await Task.Run(() =>
                {
                    using var synth = new SpeechSynthesizer();
                    synth.SetOutputToWaveFile(temp);
                    synth.Speak(text);
                }, ct);
            }
            else if (options.Voice is 4 or 5)
            {
                using var request=GoogleVoice.Request(text,options,googleKey);
                using var response=await http.SendAsync(request,ct);
                if(!response.IsSuccessStatusCode)throw new InvalidOperationException($"Google TTS · HTTP {(int)response.StatusCode}");
                using var body=JsonDocument.Parse(await response.Content.ReadAsByteArrayAsync(ct));
                await File.WriteAllBytesAsync(temp,GoogleVoice.Audio(body.RootElement,options.Voice==5),ct);
                DeviceName=options.Voice==5?"Gemini":"Google Cloud";
            }
            else await Synthesize(text, temp, options, ct);
            ct.ThrowIfCancellationRequested();
            if(options.Voice==6)
            {
                await ConvertVoice(temp,options,ct);DeviceName="RVC";
            }
            ct.ThrowIfCancellationRequested();
            if (new FileInfo(temp).Length <= 44) throw new InvalidDataException("未生成有效音频。");
            File.Move(temp,path);
            return path;
        }
        finally { gate.Release(); try { File.Delete(temp); } catch (IOException) {} }
    }

    private static async Task ConvertVoice(string temp,Preferences p,CancellationToken ct)
    {
        var python=Path.Combine(p.RvcRoot,"rvc-env","Scripts","python.exe");
        if(!File.Exists(python))python=Path.Combine(p.RvcRoot,"runtime","python.exe");
        if(!Path.IsPathFullyQualified(p.RvcRoot)||!File.Exists(python)||!File.Exists(Path.Combine(p.RvcRoot,"RVC","infer","cli.py"))||
            !Path.IsPathFullyQualified(p.RvcModel)||!File.Exists(p.RvcModel))
            throw new InvalidOperationException("请先配置已信任的 RVC 环境和 .pth。");
        var input=temp+".input.wav";var output=temp+".output.wav";
        File.Move(temp,input);
        try
        {
            var info=new ProcessStartInfo(python){WorkingDirectory=p.RvcRoot,UseShellExecute=false,CreateNoWindow=true};
            foreach(var arg in new[]{"-I",Path.Combine(AppContext.BaseDirectory,"rvc.py"),p.RvcRoot,p.RvcModel,input,output})info.ArgumentList.Add(arg);
            using var job=Process.Start(info)??throw new IOException("无法启动 RVC。");
            using var timeout=CancellationTokenSource.CreateLinkedTokenSource(ct);timeout.CancelAfter(TimeSpan.FromMinutes(5));
            try{await job.WaitForExitAsync(timeout.Token);}
            catch{if(!job.HasExited)job.Kill(true);await job.WaitForExitAsync();throw;}
            if(job.ExitCode!=0 || !File.Exists(output))throw new IOException("RVC 本地转换失败。");
            using(var audio=new NAudio.Wave.WaveFileReader(output))
                if(audio.WaveFormat.Channels!=1 || audio.WaveFormat.SampleRate!=32000 || audio.Length<6400)throw new IOException("RVC 音频格式无效。");
            File.Move(output,temp);
        }
        finally {File.Delete(input);File.Delete(output);}
    }

    private async Task Synthesize(string text, string output, Preferences p, CancellationToken cancel)
    {
        var bank = Path.Combine(LocalSettings.Root,"Viridis-v1");
        var gpt = p.Voice == 3 ? p.Checkpoint : Path.Combine(bank,"GPT_weights_v2",p.Voice == 1 ? "viridis-e4.ckpt" : "viridis-e6.ckpt");
        var sovits = p.Voice == 3 ? p.Weights : Path.Combine(bank,"SoVITS_weights_v2",p.Voice == 1 ? "viridis_e4_s688.pth" : "viridis_e6_s1032.pth");
        var python = Path.Combine(p.Runtime,"runtime","python.exe");
        if (!Path.IsPathFullyQualified(p.Runtime) || !File.Exists(python) || !File.Exists(gpt) || !File.Exists(sovits) ||
            !File.Exists(p.Reference) || string.IsNullOrWhiteSpace(p.Transcript))
            throw new InvalidOperationException("请在设置中选择可信 GPT-SoVITS 整合包、声库、参考 WAV 及台词。");
        if (loaded != p || worker is not { HasExited:false })
        {
            Unload();
            var info = new ProcessStartInfo(python) { WorkingDirectory = p.Runtime, CreateNoWindow = true,
                UseShellExecute = false, RedirectStandardInput = true, RedirectStandardOutput = true,
                StandardInputEncoding = new UTF8Encoding(false) };
            info.ArgumentList.Add("-u");
            info.ArgumentList.Add(Path.Combine(AppContext.BaseDirectory,"voice_worker.py"));
            info.Environment["PYTHONUTF8"] = "1";
            info.Environment["HF_HUB_OFFLINE"] = "1";
            info.Environment["PATH"] = Path.GetDirectoryName(python) + ";" + p.Runtime + ";" + Environment.GetEnvironmentVariable("PATH");
            worker = Process.Start(info) ?? throw new InvalidOperationException("启动声库失败。");
            loaded = p;
        }
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        timeout.CancelAfter(TimeSpan.FromMinutes(8));
        try
        {
            var json = JsonSerializer.Serialize(new { parts = Studio.Segments(text).Where(s=>!string.IsNullOrWhiteSpace(s)),
                output, gpt, sovits, reference = p.Reference, prompt = p.Transcript, device = p.Device });
            await worker.StandardInput.WriteLineAsync(json.AsMemory(),timeout.Token);
            var status = await worker.StandardOutput.ReadLineAsync(timeout.Token);
            if (status is not ("OK cpu" or "OK cuda")) throw new InvalidOperationException("本地合成失败，请核对基础模型、3–10 秒参考音频及 CUDA 环境。");
            DeviceName = status[3..].ToUpperInvariant();
        }
        catch { Unload(); throw; }
    }
    public void Unload()
    {
        try { if (worker is { HasExited:false }) worker.Kill(true); }
        catch (InvalidOperationException) { }
        finally { worker?.Dispose(); worker = null; loaded = null; }
    }
    public void Dispose() { Unload(); http.Dispose(); }
}
