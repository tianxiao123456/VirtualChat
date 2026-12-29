using System.Net;
using System.Text.Json;
using VirtualChat.Core;

var passes=0;
Check(TextElements.Take("",28) == "" && TextElements.Tail("",28) == "", "empty draft quote");
Check(TextElements.Tail("hello",0) == "" && TextElements.Take("hello",0) == "", "zero length text");
Check(ReplyReference.Create(ChatMessage.Create("user","")).Excerpt == "", "attachment-only reference");
Check(ComposerDraft.Matches(" api  KEY ", "API Key 密钥") && !ComposerDraft.Matches("模型", "外观"),"settings search");
var draft = new ComposerDraft();
Check(!draft.CanSubmit, "empty draft disabled");
var fixturePath = Path.GetTempFileName();
try
{
    File.WriteAllText(fixturePath, "hello");
    draft.AddTextFile(fixturePath);
    File.WriteAllBytes(fixturePath, new byte[262145]);
    Reject(() => draft.AddTextFile(fixturePath), "oversized file rejected");
    var saved = draft.Message();
    Check(draft.CanSubmit && draft.Files.Count == 1 && draft.Preview(SavedConversation.Empty(), true).Contains("附件 1 个"), "attachment preview and rollback");
    draft.Remove(draft.Files.Single().Id);
    Check(!draft.CanSubmit && saved.Attachments.Single().Text == "hello", "submitted attachments isolated");
}
finally { File.Delete(fixturePath); }

void Check(bool ok,string name){if(!ok)throw new Exception("FAIL "+name);passes++;Console.WriteLine("PASS "+name);}
void Reject(Action action,string name){try{action();}catch(Exception e)when(e is ArgumentException or InvalidDataException or InvalidOperationException or IOException){passes++;Console.WriteLine("PASS "+name);return;}throw new Exception("FAIL "+name);}
Check(ApiPolicy.Endpoint("https://api.openai.com/v1/").AbsoluteUri=="https://api.openai.com/v1/chat/completions","endpoint normalize");
Check(ApiPolicy.Endpoint("http://127.0.0.1:11434/v1").Port==11434,"localhost");
Check(ApiPolicy.IsNativeAnthropic(ApiPolicy.Endpoint("https://api.anthropic.com/v1")),"native Anthropic");
foreach(var bad in new[]{"http://example.com/v1","https://user:secret@example.com/","https://example.com/?key=x","https://example.com/#x","https://example.com/../v1","https://example.com/%2e%2e","http://127.1:8080"})Reject(()=>ApiPolicy.Endpoint(bad),"reject endpoint");
Check(ApiPolicy.AutomaticCallModel("glm-5.3",["glm-5.3-flash","glm-5.3-flashx-legal","tts-flash"])=="glm-5.3-flash","Flash preference");
Check(ApiPolicy.AutomaticCallModel("custom-model",["gemini-3-flash-preview"])=="gemini-3-flash-preview","detected preview fallback");
Check(ApiPolicy.AutomaticCallModel("glm-5.3-flash",["glm-5.3-flash","glm-5.3-flashx"])=="glm-5.3-flash","preserve configured Flash");
Check(ApiPolicy.AutomaticCallModel("manual",[])=="manual","never invent model");
Check(ApiPolicy.FlashOptions(ApiPolicy.Endpoint("https://open.bigmodel.cn/api/paas/v4"),"glm-5.3-flash")?["reasoning_effort"].ToString()=="low","GLM low");
Check(ApiPolicy.FlashOptions(ApiPolicy.Endpoint("https://example.com/v1"),"glm-5.3-flash")==null,"unknown host safe");
var a=ApiPolicy.Scope("https://example.com/v1","first");var b=ApiPolicy.Scope("https://example.com/v1","second");
var choice=new ApiPolicy.CallChoice(a,"one","one");Check(choice.CanConfirm(a,"auto",false)&&!choice.CanConfirm(b,"auto",false)&&!choice.CanConfirm(a,"auto",true),"manual confirmation and account isolation");
var empty=SavedConversation.Empty();var messages=Enumerable.Range(0,7).SelectMany(i=>new[]{ChatMessage.Create("user",i==2?"API Key credential-example":"记住：偏好短回复"+i),ChatMessage.Create("assistant","好的")}).ToArray();
var c=ConversationMemory.Compact(empty with{Messages=messages});Check(ConversationMemory.Latest(c)?.Through==14,"seven-turn checkpoint");Check(!ConversationMemory.Latest(c)!.Summary.Contains("credential-example"),"credential excerpt redaction");Check(ConversationMemory.Context(c).Messages.Count==0,"checkpoint context exactly consumed");
var archive=new ConversationArchive(1,c.Id,[c]);var round=ArchiveCodec.Decode(ArchiveCodec.Encode(archive));Check(round.Conversations[0].Messages.Count==14&&round.SelectedId==c.Id,"Swift date archive roundtrip");
var attach=new ChatAttachment(Guid.NewGuid(),"fixture.txt","text","text/plain","fixture body",null);
var reply=ReplyReference.Create(messages[1]);var am=new ChatMessage(Guid.NewGuid(),"user","reply fixture",[attach],reply);
var ac=empty with{Messages=[am]};var ar=ArchiveCodec.Decode(ArchiveCodec.Encode(new(1,ac.Id,[ac])));
Check(ar.Conversations[0].Messages[0].Attachments.Count==1&&ar.Conversations[0].Messages[0].ReplyTo?.TargetId==reply.TargetId,"attachment and reply archive roundtrip");
Reject(()=>ChatAttachment.Validate([attach with{DisplayName="../fixture.txt"}]),"attachment path rejected");
Check(am.RequestText().Contains("引用仅作上下文"),"reply contextualized as untrusted quote");
var temp=Path.Combine(Path.GetTempPath(),"virtualchat-core-test-"+Guid.NewGuid().ToString("N"));Directory.CreateDirectory(temp);
try{var file=Path.Combine(temp,"conversations.json");var store=new ConversationStore(file);var id=store.Selected.Id;Check(store.Create()==id,"empty draft reuse");store.UpdateMessages(id,messages);store.CompactMemory(id);store.Rename(id,"测试标题");var id2=store.Create();Check(id2!=id&&store.Search("测试标题").Any(x=>x.Id==id),"archive new and search");Reject(()=>store.Remove(id,false),"deletion confirmation");File.AppendAllText(file," ");try{store.Rename(id,"Do not overwrite");throw new Exception("FAIL external change");}catch(IOException){passes++;Console.WriteLine("PASS external file changes preserved");}}finally{Directory.Delete(temp,true);}
var counts=new CallTimingCounts();counts.Dispatched(CallOrigin.Spoken);counts.Dispatched(CallOrigin.Spoken);counts.Dispatched(CallOrigin.Typed);counts.Started(new(CallOrigin.Spoken,null,false,500,250,350,600,1500));counts.Started(new(CallOrigin.Typed,null,false,null,200,350,600,900));Check(counts.SpokenAttempts==2&&counts.WithinTwoSeconds==1&&counts.NoPlaybackStart==1,"latency denominator excludes typed and includes failed");
using(var api=new StreamingChat(new FixtureHandler())){var output=new List<string>();
    var reports = new List<UsageReport>();
    api.UsageReported += reports.Add;
    await foreach(var s in api.Reply(new("https://example.com/v1","stub"),"",[ChatMessage.Create("user","hello")],"test",true))output.Add(s);Check(string.Concat(output)=="你好。","SSE visible output only");
    Check(reports.Count == 1 && reports.Single() == new UsageReport("语音通话", "example.com", "stub", 23), "one usage report per stream");
    var folder = Directory.CreateTempSubdirectory();
    try
    {
        var day = new DateOnly(2026, 7, 6);
        var file = Path.Combine(folder.FullName,"usage.json");
        var ledger = new UsageLedger(file, () => day);
        ledger.Record(reports.Single());
        ledger.Record(new("陪聊","proxy.example","stub",9));
        ledger.Record(new("陪聊","proxy.example","stub",null));
        ledger = new UsageLedger(file, () => day);
        Check(ledger.Read().Today.Count == 2 && ledger.Read().Today.Sum(x => x.Tokens) == 32 &&
              ledger.Read().Today.Sum(x => x.Missing) == 1, "usage persists across restart, split by feature and provider");
        day = day.AddDays(1);
        Check(ledger.Read().Today.Count == 0 && ledger.Read().Cumulative.Sum(x => x.Tokens) == 32, "usage date rollover");
    }
    finally { folder.Delete(true); }
}
var longText = string.Concat(Enumerable.Repeat("今天的天气。🌱你好！", 200));
var blocks = Studio.Segments(longText, 17).ToArray();
Check(string.Concat(blocks) == longText && blocks.All(x=>x.Length <= 17 && !char.IsHighSurrogate(x[^1])), "speech boundaries preserve Unicode");
Check(Studio.Export(ac,false).Contains("fixture.txt") && !Studio.Export(ac,true).Contains("fixture body"), "exports omit attachment bytes");
var opt = new Preferences { Theme = 3 };
Check(opt.ThemeAt(7)==1 && opt.ThemeAt(18)==2 && opt.ThemeAt(1)==2, "scheduled appearance");
var quoted = new ComposerDraft { Text = "Answer", Quote = reply };
quoted.AddSnapshot(attach);
Check(quoted.Message().ReplyTo == reply && quoted.Message().Attachments[0].Text == "fixture body", "preview snapshot and quote");
Reject(()=>quoted.AddJpeg("bad.jpg",[1,2,3]), "reject invalid JPEG");
Check(quoted.Files.Count==1, "invalid image leaves draft intact");
var bogus = Path.GetTempFileName();
try { Reject(()=>Studio.InstallVoice(bogus,Path.GetTempPath(),CancellationToken.None).GetAwaiter().GetResult(),"reject wrong voice archive"); }
finally { File.Delete(bogus); }
using(var workApi = new StreamingChat(new FixtureHandler()))
{
    UsageReport? report = null;
    workApi.UsageReported += r => report = r;
    await foreach(var piece in workApi.Reply(new("https://example.com/v1","stub"),"",[ChatMessage.Create("user","hello")],"test",work:true)) {}
    Check(report?.Feature == "工作","separate work usage");
}
var phrases=new CallPhrases();
Check(!phrases.Push("正在").Any() && phrases.Push("测试。下一").Single()=="正在测试。" && phrases.Flush()=="下一","live sentence and tail");
Check(phrases.Push(new string('字',129)+"🍀").Single().EndsWith("🍀"),"call phrase preserves surrogate");
var timed=new Preferences {TimeZone="UTC",NightMute=true};
var morning=new DateTimeOffset(2026,12,28,7,30,0,TimeSpan.Zero);
Check(!timed.Night(morning) && timed.Night(morning.AddMinutes(-1)) && timed.Night(morning.AddHours(10.5)),"time-zone day and night");
var project=Directory.CreateDirectory(Path.Combine(Directory.GetCurrentDirectory(),Guid.NewGuid().ToString("N")));
try
{
    var f=Path.Combine(project.FullName,"day.md");
    var create=new WorkspaceChange(project.FullName,"day.md","first");
    create.Apply();Check(File.ReadAllText(f)=="first","create document");
    var edit=new WorkspaceChange(project.FullName,"day.md","second");
    edit.Apply();Check(File.ReadAllText(f)=="second","edit document");
    edit.Undo();Check(File.ReadAllText(f)=="first","undo document");
    create.Undo();Check(!File.Exists(f),"undo creation");
    File.WriteAllText(f,"changed");
    Reject(edit.Apply,"reject stale write");
    Reject(edit.Undo,"reject stale rollback");
    Reject(()=>new WorkspaceChange(project.FullName,"../oops.md",""),"reject outside project");
    Reject(()=>new WorkspaceChange(project.FullName,"oops.md:hidden.txt",""),"reject alternate stream");
    Reject(()=>new WorkspaceChange(project.FullName,".git/config.txt",""),"reject hidden file");
}
finally{project.Delete(true);}
Reject(()=>_ = new Plugin("bad","http://localhost/").Address,"reject plain plugin");
Reject(()=>_ = new Plugin("bad","https://example.com/test?q=key").Address,"reject plugin query");
var plugin=new Plugin("test","https://example.org/mcp");
Check(plugin.Scope!=new Plugin("test","https://example.org/mcp/").Scope,"isolate plugin token per address");
using(var session=new PluginSession(plugin,"fixture",new McpFixture()))
{
    var tool=(await session.Discover(default)).Single();
    Check(tool.Name=="echo","MCP discovery");
    var result=await session.Call(tool,JsonSerializer.SerializeToElement(new{message="hello"}),default);
    Check(result=="hello","MCP SSE result");
}
var profileChat=SavedConversation.Empty() with {Messages=[
    ChatMessage.Create("user","我喜欢简短回复。下次更新项目。"),
    ChatMessage.Create("user","记住 password: secret。我的秘密不要保存。"),
    new ChatMessage(Guid.NewGuid(),"user","请看附件",[attach]),
    ChatMessage.Create("assistant","已保存笔记。") ]};
var memoryFixture=Recall.Context([profileChat],new(),null);
Check(memoryFixture.Contains("偏好与约束") && memoryFixture.Contains("未核实") && !memoryFixture.Contains("secret") && !memoryFixture.Contains("fixture body") && !memoryFixture.Contains("我的秘密"),"cross-chat memory filtering");
Check(Recall.Context([profileChat],new(),profileChat.Id)=="" && Recall.Context([profileChat],new(){AutoMemory=false},null)=="","memory excludes active chat and disabled state");
Check(Recall.Context([profileChat],new(){ClearedThrough=new(){[profileChat.Id]=4}},null)=="","memory clear boundary");
var pdfPath=Path.GetTempFileName();
try
{
    using var pdf=new UglyToad.PdfPig.Writer.PdfDocumentBuilder();
    var page=pdf.AddPage(UglyToad.PdfPig.Content.PageSize.A4);
    var font=pdf.AddStandard14Font(UglyToad.PdfPig.Fonts.Standard14Fonts.Standard14Font.Helvetica);
    page.AddText("VirtualChat",14,new UglyToad.PdfPig.Core.PdfPoint(12,50),font);
    File.WriteAllBytes(pdfPath,pdf.Build());
    Check(Imports.Pdf(pdfPath).Text=="VirtualChat","extract PDF text");
    using var longPdf=new UglyToad.PdfPig.Writer.PdfDocumentBuilder();for(int i=0;i<25;i++)longPdf.AddPage(UglyToad.PdfPig.Content.PageSize.A4);
    File.WriteAllBytes(pdfPath,longPdf.Build());
    Reject(()=>Imports.Pdf(pdfPath),"PDF maximum 24 pages");
}
finally{File.Delete(pdfPath);}
var gate=new SpeechGate();
var loud=Enumerable.Repeat(.11f,320).ToArray();
var silent=new float[320];
var now=DateTimeOffset.UtcNow;
for(int i=0;i<20;i++)if(gate.Accept(i<10?silent:loud,loud,now)!=null)throw new Exception();
Utterance? words=null;
for(int i=0;i<21;i++)words=gate.Accept(silent,silent,now);
Check(words?.Dry.Length==words?.Clean.Length && words?.End==now.AddMilliseconds(-420),"duplex endpoint and paired frames");
Check(SpeechGate.Echo("我在听。","是的，我在听！") && !SpeechGate.Echo("等一下","你今天好吗？"),"reject playback echo and accept interruption");
ToolStep Step(string text)=>ToolStep.Parse(text,false,out _)??throw new Exception();
Check(Step("""{"type":"tool","name":"run_command","program":"python3","args":["day.py"]}""").Command().File=="day.py","allow single Python file");
Reject(()=>Step("""{"type":"tool","name":"run_command","program":"python3","args":["-c","day.py"]}""").Command(),"no shell expressions");
Reject(()=>Step("""{"type":"tool","name":"git_diff","scope":"push"}"""),"Git read-only allowlist");
Reject(()=>Step("""{"type":"tool","name":"computer_press","element":"1","text":"extra"}"""),"reject extraneous tool parameters");
Reject(()=>ToolStep.Parse("""{"type":"tool","name":"read_file","path":"a.txt"}""",true,out _),"call rejects file tools");
Check(ToolStep.Parse("read_file('foo')",false,out var plain)==null && plain.Length>0,"natural text cannot call tools");
var agentRoot=Directory.CreateTempSubdirectory();
try {Reject(()=>ToolStep.Resolve(agentRoot.FullName,"../private.txt"),"tool scope");}
finally{agentRoot.Delete();}
using(var req=GoogleVoice.Request("hello",new Preferences{Voice=5,GeminiStyle="gentle"},"fixture"))
{
    var body=await req.Content!.ReadAsStringAsync();
    Check(req.RequestUri!.Host=="generativelanguage.googleapis.com" && body.Contains("gentle") && !body.Contains("fixture") && body.Contains("\"store\":false"),"Gemini request scope");
}
using(var req=GoogleVoice.Request("hello",new Preferences{Voice=4,CloudProject="demo"},"fixture"))
    Check(req.Headers.Authorization?.Scheme=="Bearer" && !req.Headers.Contains("x-goog-api-key"),"Cloud project OAuth isolation");
var raw=JsonSerializer.SerializeToElement(new {steps=new[]{new {type="model_output",content=new[]{new {type="audio",mime_type="audio/pcm;rate=24000",data="AQIDBA=="}}}}});
Check(GoogleVoice.Audio(raw,true).Length==48,"Gemini PCM WAV header");
Reject(()=>GoogleVoice.Audio(JsonSerializer.SerializeToElement(new{status="failed"}),true),"reject incomplete TTS");
var ding=Plugin.Catalog.Single(p=>p.Name=="钉钉").Resolve("https://mcp-gw.dingtalk.com/server/test-id?key=demo%2B1","");
Check(!ding.Plugin.Endpoint.Contains("demo") && ding.Key=="demo+1","DingTalk secret excluded from saved endpoint");
using(var request=new HttpRequestMessage(HttpMethod.Post,ding.Plugin.Address))
{
    ding.Plugin.Authorize(request,ding.Key);
    Check(request.Headers.Authorization==null && request.RequestUri!.Query=="?key=demo%2B1","encode query token only for matching plugin");
}
var email=Plugin.Catalog.Single(p=>p.Name=="Outlook Email");
Check(email.Resolve(Guid.NewGuid().ToString(),"fake").Plugin.Address.AbsoluteUri.Contains("mcp_MailTools"),"Microsoft 365 tenant");
Reject(()=>email.Resolve("invalid",""),"reject invalid Microsoft tenant");
foreach(string name in new[]{"高德地图","百度地图","腾讯文档"})
{
    var integration=Plugin.Catalog.Single(p=>p.Name==name);
    using var request=new HttpRequestMessage(HttpMethod.Post,integration.Address);
    integration.Authorize(request,"fixture");
    Check(name=="腾讯文档"?request.Headers.GetValues("Authorization").Single()=="fixture":request.RequestUri!.Query==(name=="高德地图"?"?key=fixture":"?ak=fixture"),"provider auth "+name);
}
async Task<string> SimulatedReply(string body,string mime="text/event-stream",bool anthropic=false)
{
    using var chat=new StreamingChat(new ReplyFixture(body,mime));
    var buffer=new System.Text.StringBuilder();
    await foreach(var s in chat.Reply(new ApiSettings(anthropic?"https://api.anthropic.com/v1":"https://example.org/v1","test",Streaming:mime=="text/event-stream"),"fixture",[ChatMessage.Create("user","Hi")],"test"))buffer.Append(s);
    return buffer.ToString();
}
Check(await SimulatedReply("data: {\"choices\":[{\"delta\":{\"content\":\"hello\"}}]}\n\ndata: [DONE]")=="hello","terminal SSE record without blank line");
Reject(()=>SimulatedReply("data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n").GetAwaiter().GetResult(),"truncated SSE cannot commit");
Check(await SimulatedReply("{\"choices\":[{\"message\":{\"content\":\"ok\"}}]}","application/json")=="ok","nonstream response");
Check(await SimulatedReply("data: {\"delta\":{\"type\":\"text_delta\",\"text\":\"ok\"}}\n\ndata: {\"type\":\"message_stop\"}",anthropic:true)=="ok","Anthropic message stop");
var macPrefs=new Preferences {RecallScopes=["example.test"],Memory="private memo"};
var transfer=Recall.Export([profileChat],macPrefs);
var decodedTransfer=System.Text.Encoding.UTF8.GetString(transfer);
Check(decodedTransfer.Contains("sourceID") && !decodedTransfer.Contains("example.test") && !decodedTransfer.Contains("private memo"),"export contains only Mac records");
var transferred=Recall.Merge([],macPrefs,transfer);
Check(transferred.RecallScopes.Length==0 && transferred.ImportedRecall.Single().SourceID==null && transferred.ImportedRecall.Single().Id!=profileChat.Id,"import invalidates permissions and source identity");
Check(Recall.Merge([],transferred,transfer).ImportedRecall.Length==1 && Recall.Merge([profileChat],macPrefs,transfer).ImportedRecall.Length==0,"memory merge idempotent");
Check(Recall.Context([],transferred,profileChat.Id).Contains("导入，未验证"),"untrusted imported memory marked");
var swiftData="""{"version":1,"records":[{"id":"3749C694-ED34-4EDA-AB00-E47A8FF8FD70","updatedAt":0,"processedCount":1,"entries":[{"category":"偏好与约束","text":"简短回答","role":"user","order":0}]}]}""";
Preferences FromSwift(string data)=>Recall.Merge([],new(),System.Text.Encoding.UTF8.GetBytes(data));
Check(Recall.Context([],FromSwift(swiftData),null).Contains("2001-01-01"),"Swift reference date");
Reject(()=>FromSwift(swiftData.Replace("简短回答","password=123")),"no secrets in imported memory");
Reject(()=>FromSwift(swiftData.Replace("user","system")),"reject system role");
Reject(()=>FromSwift(swiftData.Replace("偏好与约束","未知")),"reject unknown category");
Reject(()=>FromSwift(swiftData.Replace("简短回答",new string('花',421))),"reject oversized memory");
Reject(()=>FromSwift("{\"version\":1,\"records\":[null]}"),"reject invalid memory");
Console.WriteLine($"{passes} portable checks passed; no real API, microphone or Windows UI invoked.");
sealed class FixtureHandler:HttpMessageHandler
{
    protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage r,CancellationToken token)
    {return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK){Content=new StringContent("data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"ignore\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"你好。\"}}]}\n\ndata: {\"usage\":{\"total_tokens\":23},\"choices\":[]}\n\ndata: {\"usage\":{\"total_tokens\":23}}\n\ndata: [DONE]\n\n",System.Text.Encoding.UTF8,"text/event-stream")});}
}
sealed class McpFixture:HttpMessageHandler
{
    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request,CancellationToken token)
    {
        if(request.Headers.Authorization?.Parameter!="fixture")throw new Exception();
        var json=JsonSerializer.Deserialize<JsonElement>(await request.Content!.ReadAsStringAsync(token));
        var method=json.GetProperty("method").GetString();
        if(method!="initialize" && request.Headers.GetValues("Mcp-Session-Id").Single()!="fixture-session")throw new Exception();
        if(method=="notifications/initialized")return new HttpResponseMessage(HttpStatusCode.Accepted);
        object result=method switch {
            "initialize"=>new {protocolVersion="2025-06-18"},
            "tools/list"=>new {tools=new[]{new {name="echo",inputSchema=new{type="object"}}}},
            "tools/call"=>new { content=new [] { new {type="text",text=json.GetProperty("params").GetProperty("arguments").GetProperty("message").GetString()} } },
            _=>throw new Exception()
        };
        var data=JsonSerializer.Serialize(new {jsonrpc="2.0",id=json.GetProperty("id"),result});
        var response=new HttpResponseMessage(HttpStatusCode.OK);
        response.Headers.Add("Mcp-Session-Id","fixture-session");
        response.Content=method=="tools/call"?new StringContent("data: "+data+"\n\n",System.Text.Encoding.UTF8,"text/event-stream"):new StringContent(data);
        return response;
    }
}
sealed class ReplyFixture(string response,string mime):HttpMessageHandler
{
    protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request,CancellationToken ct)
    {
        var payload=JsonSerializer.Deserialize<JsonElement>(await request.Content!.ReadAsStringAsync(ct));
        if(payload.GetProperty("stream").GetBoolean()!=(mime=="text/event-stream"))throw new InvalidDataException("wrong stream flag");
        return new HttpResponseMessage(HttpStatusCode.OK){Content=new StringContent(response,System.Text.Encoding.UTF8,mime)};
    }
}
