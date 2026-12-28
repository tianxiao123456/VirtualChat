namespace VirtualChat.Core;

public enum CallOrigin { Spoken, Typed, Supplement, Interruption }
public record CallLatencySample(CallOrigin Origin,int? QueueWaitMs,bool? Cached,int? EndpointMs,int? FirstDeltaMs,int? FirstClauseMs,int? WaveformMs,int DispatchToDeviceStartMs)
{
    public int? SpeechEndToDeviceStartMs=>Origin==CallOrigin.Spoken&&EndpointMs is int n?n+DispatchToDeviceStartMs:null;
}
public sealed class CallLatencyTrace(CallOrigin origin,TimeProvider clock,int? endpointMs=null,int? queueWaitMs=null)
{
    private readonly long began=clock.GetTimestamp();
    private long? delta,clause,wave;private bool? cached;
    public void NoteVisibleDelta(string text){if(delta is null&&text.Any(char.IsLetterOrDigit))delta=clock.GetTimestamp();}
    public void NoteClause()=>clause??=clock.GetTimestamp();
    public void NoteWave()=>wave??=clock.GetTimestamp();
    public void NoteRender(bool cacheHit)=>cached??=cacheHit;
    private int Ms(long from,long to)=>(int)Math.Round(Math.Clamp(clock.GetElapsedTime(from,to).TotalMilliseconds,0,600000));
    public CallLatencySample Finish()=>new(origin,origin==CallOrigin.Supplement?queueWaitMs:null,cached,origin==CallOrigin.Spoken?endpointMs:null,delta is long d?Ms(began,d):null,clause is long c?Ms(began,c):null,wave is long w&&clause is long q?Ms(q,w):null,Ms(began,clock.GetTimestamp()));
}
public sealed class CallTimingCounts
{
    private readonly Dictionary<CallOrigin,int> attempts=[];private readonly Queue<CallLatencySample> recent=[];
    public int SpokenAttempts=>attempts.GetValueOrDefault(CallOrigin.Spoken);
    public int SpokenStarted{get;private set;}public int Measured{get;private set;}public int WithinTwoSeconds{get;private set;}
    public int UnknownEndpoint=>SpokenStarted-Measured;
    public int NoPlaybackStart=>Math.Max(0,SpokenAttempts-SpokenStarted);
    public IReadOnlyList<CallLatencySample> Recent=>recent.ToArray();
    public void Dispatched(CallOrigin origin)=>attempts[origin]=attempts.GetValueOrDefault(origin)+1;
    public void Started(CallLatencySample sample){if(sample.Origin==CallOrigin.Spoken){SpokenStarted++;if(sample.SpeechEndToDeviceStartMs is int n){Measured++;if(n<=2000)WithinTwoSeconds++;}}recent.Enqueue(sample);while(recent.Count>20)recent.Dequeue();}
}

public sealed class CallPhrases
{
    private readonly System.Text.StringBuilder pending=new();
    public IEnumerable<string> Push(string delta)
    {
        foreach(char c in delta)
        {
            pending.Append(c);
            if ("。！？；!?\n".Contains(c) || (pending.Length>=24 && "，,：:".Contains(c)) ||
                (pending.Length>=130 && !char.IsHighSurrogate(c)))
            {
                var part=Flush();
                if(part.Length>0)yield return part;
            }
        }
    }
    public string Flush()
    {
        string part=pending.ToString().Trim();
        pending.Clear();
        return part;
    }
}
