using System.Text;
using System.Text.Json;
using System.Net.Http.Json;
namespace VirtualChat.Core;

public static class GoogleVoice
{
    public static HttpRequestMessage Request(string text,Preferences options,string secret)
    {
        if(string.IsNullOrWhiteSpace(secret)||secret.Any(char.IsControl))throw new InvalidOperationException("请设置语音服务凭据。");
        if(Encoding.UTF8.GetByteCount(text)>5000)throw new InvalidOperationException("Google 单次朗读最多 5000 UTF-8 字节。");
        bool gemini=options.Voice==5;
        var request=new HttpRequestMessage(HttpMethod.Post,gemini?
            "https://generativelanguage.googleapis.com/v1beta/interactions":"https://texttospeech.googleapis.com/v1/text:synthesize");
        if(!gemini && options.CloudProject.Length>0)
        {
            request.Headers.Authorization=new("Bearer",secret);
            request.Headers.Add("x-goog-user-project",options.CloudProject);
        }
        else request.Headers.Add("x-goog-api-key",secret);
        if(gemini)
        {
            if(!ApiPolicy.ValidModel(options.GeminiModel) || !ApiPolicy.ValidModel(options.GeminiVoice) || Encoding.UTF8.GetByteCount(options.GeminiStyle)>1024)
                throw new ArgumentException("请检查 Gemini 模型、音色和风格。");
            var part=new Dictionary<string,object>{{"type","text"},{"text",text}};
            if(options.GeminiStyle.Length>0)part["annotations"]=new[]{new{type="speech_metadata",style=options.GeminiStyle}};
            request.Content=JsonContent.Create(new {model=options.GeminiModel,input=new[]{new {type="user_input",content=new[]{part}}},
                response_format=new{type="audio"},generation_config=new{speech_config=new[]{new{voice=options.GeminiVoice}}},stream=false,store=false});
        }
        else request.Content=JsonContent.Create(new {input=new{text},voice=new{name=options.CloudVoice,languageCode=string.Join("-",options.CloudVoice.Split('-').Take(2))},
            audioConfig=new{audioEncoding="LINEAR16",sampleRateHertz=32000}});
        return request;
    }
    public static byte[] Audio(JsonElement root,bool gemini)
    {
        byte[] data;
        if(!gemini)data=root.GetProperty("audioContent").GetBytesFromBase64();
        else
        {
            if(root.TryGetProperty("status",out var status)&&status.GetString()!="completed")throw new InvalidDataException("Gemini 合成未完成。");
            var part=root.GetProperty("steps").EnumerateArray().Where(step=>step.GetProperty("type").GetString()=="model_output")
                .SelectMany(step=>step.GetProperty("content").EnumerateArray()).Single(p=>p.GetProperty("type").GetString()=="audio");
            data=part.GetProperty("data").GetBytesFromBase64();
            if(!data.AsSpan().StartsWith("RIFF"u8))
            {
                if(data.Length==0 || data.Length%2!=0 || !part.TryGetProperty("mime_type",out var mime) || mime.GetString() is not ("audio/L16;codec=pcm;rate=24000" or "audio/pcm;rate=24000"))
                    throw new InvalidDataException("不支持的语音格式。");
                using var wav=new MemoryStream();
                using var writer=new BinaryWriter(wav);
                writer.Write("RIFF"u8);writer.Write(36+data.Length);writer.Write("WAVEfmt "u8);writer.Write(16);
                writer.Write((short)1);writer.Write((short)1);writer.Write(24000);writer.Write(48000);
                writer.Write((short)2);writer.Write((short)16);writer.Write("data"u8);writer.Write(data.Length);writer.Write(data);
                return wav.ToArray();
            }
        }
        if(data.Length<=44 || !data.AsSpan().StartsWith("RIFF"u8) || !data.AsSpan(8).StartsWith("WAVE"u8))throw new InvalidDataException("无效的 WAV 音频。");
        return data;
    }
}
