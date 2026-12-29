namespace VirtualChat.Core;

public sealed record Utterance(byte[] Dry,byte[] Clean,DateTimeOffset End);
public sealed class SpeechGate
{
    // 20 ms / 16 kHz mono, 240 ms lookback, 420 ms hangover, 16 s upper bound.
    readonly Queue<(float[] Clean,float[] Dry)> pre=new();
    readonly MemoryStream dry=new(),clean=new();
    int voiced,quiet;
    double floor=.0015;
    public Utterance? Accept(float[] enhanced,float[] original,DateTimeOffset now)
    {
        if(enhanced.Length!=320 || original.Length!=320)throw new ArgumentException("Expected 20 ms frames.");
        var energy=Math.Sqrt(enhanced.Average(v=>(double)v*v));
        bool speech=energy>Math.Max(.006,floor*3);
        if(dry.Length==0)
        {
            if(!speech)floor=.96*floor+.04*Math.Min(energy,.015);
            pre.Enqueue((enhanced,original));
            if(pre.Count>12)pre.Dequeue();
            voiced=speech?voiced+1:Math.Max(0,voiced-1);
            if(voiced<4)return null;
            while(pre.TryDequeue(out var pair))Append(pair.Clean,pair.Dry);
        }
        else Append(enhanced,original);
        quiet=speech?0:quiet+1;
        if(quiet<21 && dry.Length<512000)return null;
        var segment=new Utterance(dry.ToArray(),clean.ToArray(),now.AddMilliseconds(-20*quiet));
        dry.SetLength(0);clean.SetLength(0);voiced=quiet=0;
        return segment;
    }
    void Append(float[] a,float[] b){Write(clean,a);Write(dry,b);}
    static void Write(MemoryStream into,float[] input)
    {
        foreach(float sample in input)
        {
            var x=(short)Math.Clamp(sample*32768,-32768,32767);
            into.WriteByte((byte)x);into.WriteByte((byte)(x>>8));
        }
    }
    public static bool Echo(string utterance,string playing)
    {
        static string Words(string text)=>string.Concat(text.Where(char.IsLetterOrDigit)).ToLowerInvariant();
        string a=Words(utterance),b=Words(playing);
        if(a.Length==0)return true;
        if(b.Length==0)return false;
        return b.Contains(a) || (a.Length>4 && Enumerable.Range(0,a.Length-1).Count(i=>b.Contains(a.Substring(i,2)))>=.75*(a.Length-1));
    }
}
