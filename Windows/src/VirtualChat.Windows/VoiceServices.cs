using Microsoft.UI.Xaml.Controls;
namespace VirtualChat.Windows;
public sealed partial class MainWindow
{
    readonly TextBox geminiModel=new(){Header="Gemini TTS 模型 ID"};
    readonly TextBox geminiVoice=new(){Header="Gemini 音色"};
    readonly TextBox geminiStyle=new(){Header="朗读风格",MaxLength=1024};
    readonly PasswordBox geminiKey=new(){Header="Gemini API Key"};
    readonly TextBox cloudProject=new(){Header="Google Cloud 项目 ID · 使用 OAuth 时填写"};
    readonly PasswordBox oauthToken=new(){Header="Google Cloud 临时 OAuth 令牌"};
    readonly TextBlock rvcInfo=new(){TextWrapping=Microsoft.UI.Xaml.TextWrapping.Wrap};
    private void BuildRvc()
    {
        var env=Pill("选择 RVC 环境",PickOption);env.Tag="rvc-root";
        var model=Pill("选择 RVC 权重",PickOption);model.Tag="rvc-model";
        VoiceGroup.Children.Add(Row(8,env,model));VoiceGroup.Children.Add(rvcInfo);
    }
}
