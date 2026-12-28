using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using System.Text.Json;
using VirtualChat.Core;
using VirtualChat.Windows.Services;
using global::Windows.Foundation;

namespace VirtualChat.Windows;
public sealed partial class MainWindow
{
    private static readonly Dictionary<string,Dictionary<string,string>> lexicon=JsonSerializer.Deserialize<Dictionary<string,Dictionary<string,string>>>(
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory,"Interface.json")))!;
    private static readonly string[] codes=["zh-Hans","zh-Hant","en","ja","fr","ko","de"];
    private static readonly string[] names=["简体中文","繁體中文","English","日本語","Français","한국어","Deutsch"];
    private readonly ComboBox languagesMenu=new() { ItemsSource=names, Header="界面语言", HorizontalAlignment=HorizontalAlignment.Stretch };
    private readonly List<Action> relabel=[];
    private string L(string input)=>lexicon.TryGetValue(prefs.Language,out var table)?table.GetValueOrDefault(input,input):input;
    private void CaptureLabels(UIElement? node)
    {
        // Run once, before loading user content. Never translate drafts, history or file names.
        void Watch(string original,Action<string> set)
        {
            if(lexicon["en"].ContainsKey(original))relabel.Add(()=>set(L(original)));
        }
        switch(node)
        {
            case Panel panel: foreach(var child in panel.Children) CaptureLabels(child);break;
            case Border border:CaptureLabels(border.Child);break;
            case TextBlock block:Watch(block.Text,s=>block.Text=s);break;
            case TextBox field:
                Watch(field.PlaceholderText,s=>field.PlaceholderText=s);
                if(field.Header is string fieldTitle) Watch(fieldTitle,s=>field.Header=s);break;
            case PasswordBox pass when pass.Header is string label:Watch(label,s=>pass.Header=s);break;
            case ComboBox box when box.Header is string label:Watch(label,s=>box.Header=s);break;
            case ToggleSwitch toggle when toggle.Header is string label:Watch(label,s=>toggle.Header=s);break;
            case ContentControl control when control.Content is string caption:Watch(caption,s=>control.Content=s);break;
            case ContentControl control when control.Content is UIElement nested:CaptureLabels(nested);break;
        }
    }
    private void Localize()
    {
        foreach(var update in relabel)update();
        Root.Language=prefs.Language;
        RefreshNavigation();
    }
    private bool Animate=>!prefs.ReduceMotion && new global::Windows.UI.ViewManagement.UISettings().AnimationsEnabled;
    private readonly CheckBox reduceMotion=new() {Content="减少动态效果"};
    private void Enter(FrameworkElement view,int ms=380,double dy=14,double x1=.22,double y1=.82,double x2=.24,double y2=1,bool exit=false)
    {
        if(!Animate)return;
        var transform=new TranslateTransform();view.RenderTransform=transform;
        var storyboard=new Storyboard();
        void Track(DependencyObject obj,string prop,double from,double to)
        {
            var tween=new DoubleAnimationUsingKeyFrames { EnableDependentAnimation=true };
            tween.KeyFrames.Add(new DiscreteDoubleKeyFrame { Value=from, KeyTime=KeyTime.FromTimeSpan(TimeSpan.Zero) });
            tween.KeyFrames.Add(new SplineDoubleKeyFrame {Value=to,KeyTime=KeyTime.FromTimeSpan(TimeSpan.FromMilliseconds(ms)),
                KeySpline=new KeySpline {ControlPoint1=new Point(x1,y1),ControlPoint2=new Point(x2,y2)}});
            Storyboard.SetTarget(tween,obj);Storyboard.SetTargetProperty(tween,prop);
            storyboard.Children.Add(tween);
        }
        double opacity=view.Opacity;
        Track(transform,"Y",exit?0:dy,exit?dy:0);Track(view,"Opacity",exit?opacity:0,exit?0:opacity);
        storyboard.FillBehavior=exit?FillBehavior.HoldEnd:FillBehavior.Stop;
        storyboard.Begin();
    }
    private void Hover(Button button,double value)
    {
        if(!Animate){button.Opacity=1;return;}
        var motion=new DoubleAnimation {To=value,Duration=TimeSpan.FromMilliseconds(160),
            EasingFunction=new SineEase {EasingMode=EasingMode.EaseInOut}};
        Storyboard.SetTarget(motion,button);Storyboard.SetTargetProperty(motion,"Opacity");
        var board=new Storyboard();board.Children.Add(motion);board.Begin();
    }
    private void AnimatePage(string route)
    {
        if(currentRoute==route || !ready || Root.XamlRoot==null)return;
        Enter(route is "chat" or "work"?ChatPanel:StudioPanel);
    }
}
