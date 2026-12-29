using System.Speech.AudioFormat;
using System.Speech.Recognition;
using System.Threading.Channels;
using NAudio.Wave;
using VirtualChat.Core;
namespace VirtualChat.Windows.Services;

internal static class LiveCapture
{
    public static async Task Run(Preferences options,Action<string,DateTimeOffset> receive,CancellationToken ct)
    {
        using var input=new WaveInEvent {WaveFormat=new WaveFormat(16000,16,1),BufferMilliseconds=20,NumberOfBuffers=5};
        using var recognizer=string.IsNullOrEmpty(options.Recognizer)?new SpeechRecognitionEngine():
            new SpeechRecognitionEngine(System.Globalization.CultureInfo.GetCultureInfo(options.Recognizer));
        recognizer.LoadGrammar(new DictationGrammar());
        using var dsp=new CaptureFilter(options.Denoise);
        var channel=Channel.CreateBounded<byte[]>(new BoundedChannelOptions(120){FullMode=BoundedChannelFullMode.DropOldest});
        var utterances=Channel.CreateBounded<Utterance>(new BoundedChannelOptions(3){FullMode=BoundedChannelFullMode.DropOldest});
        input.DataAvailable+=(_,eventArgs)=>channel.Writer.TryWrite(eventArgs.Buffer.AsSpan(0,eventArgs.BytesRecorded).ToArray());
        input.RecordingStopped+=(_,e)=>channel.Writer.TryComplete(e.Exception??new IOException("麦克风已断开。"));
        input.StartRecording();
        using var session=CancellationTokenSource.CreateLinkedTokenSource(ct);
        var producer=Task.Run(async ()=>{
            try
            {
                var gate=new SpeechGate();int index=0;float[] frame=new float[320];
                await foreach(var data in channel.Reader.ReadAllAsync(session.Token))
                    for(int i=0;i+1<data.Length;i+=2)
                    {
                        frame[index++]=BitConverter.ToInt16(data,i)/32768f;
                        if(index!=320)continue;
                        var (clean,dry)=dsp.Filter(frame);frame=new float[320];index=0;
                        if(gate.Accept(clean,dry,DateTimeOffset.UtcNow) is {} unit)utterances.Writer.TryWrite(unit);
                    }
            }
            catch(Exception ex){utterances.Writer.TryComplete(ex);}
            finally{utterances.Writer.TryComplete();}
        });
        try
        {
            await foreach(var unit in utterances.Reader.ReadAllAsync(ct))
            {
                var value=await Task.Run(()=>{
                    RecognitionResult? Recognize(byte[] pcm)
                    {
                        using var buffer=new MemoryStream(pcm,false);
                        recognizer.SetInputToAudioStream(buffer,new SpeechAudioFormatInfo(16000,AudioBitsPerSample.Sixteen,AudioChannel.Mono));
                        try{return recognizer.Recognize(TimeSpan.FromSeconds(3));}
                        finally{recognizer.SetInputToNull();}
                    }
                    var best=Recognize(unit.Dry);
                    ct.ThrowIfCancellationRequested();
                    if(options.Recheck && options.Denoise && (best?.Confidence??0)<.80)
                    {
                        var second=Recognize(unit.Clean);
                        if((second?.Confidence??0)>(best?.Confidence??0))best=second;
                    }
                    return best is {Confidence:>=.35f}?best.Text:"";
                },ct);
                ct.ThrowIfCancellationRequested();
                if(!string.IsNullOrWhiteSpace(value))receive(value,unit.End);
            }
        }
        finally
        {
            session.Cancel();channel.Writer.TryComplete();
            try{input.StopRecording();}finally{await producer;}
        }
    }
}
