using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using Microsoft.UI.Xaml.Shapes;
using System.Runtime.InteropServices;
using VirtualChat.Core;
using VirtualChat.Windows.Services;
using global::Windows.Foundation;
using Color = global::Windows.UI.Color;
using Path = System.IO.Path;


namespace VirtualChat.Windows;

public sealed partial class MainWindow
{
    private static Color Rgb(int n, byte alpha = 255) => Color.FromArgb(alpha,(byte)(n>>16),(byte)(n>>8),(byte)n);
    private static SolidColorBrush Ink(int n, byte alpha = 255) => new(Rgb(n,alpha));
    private readonly SolidColorBrush surface = Ink(0x1f1f20), rail = Ink(0x1d1d1e), line = Ink(0xffffff,32),
        accent = Ink(0xa6ca94), userColor = Ink(0xa6ca94,46), quiet = Ink(0xffffff,142),
        toolbar = Ink(0x24282b,232), hover = Ink(0xffffff,16);
    private readonly LinearGradientBrush backdropPaint = new();
    private readonly Dictionary<string,Button> routes = [];
    private readonly Dictionary<FrameworkElement,int> marks = [];
    private TextBlock conversationName = null!, partner = null!, recent = null!, bankState = null!;
    private Border side = null!, toolGroup = null!;
    private Grid historyPane = null!, titleArea = null!;
    private ColumnDefinition sideWidth = null!;
    private Button showSide = null!;
    private bool hideSide;
    private static TextBlock Label(string text,double size = 13,bool bold=false) =>
        new() { Text = text, FontSize = size, FontWeight = bold ? Microsoft.UI.Text.FontWeights.SemiBold : Microsoft.UI.Text.FontWeights.Normal,
            VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
    private static FontIcon Symbol(string glyph,double size=16) => new() { Glyph=glyph, FontSize=size, FontFamily=new FontFamily("Segoe MDL2 Assets") };
    private static StackPanel Row(double gap,params UIElement[] items)
    {
        var panel = new StackPanel { Orientation=Orientation.Horizontal, Spacing=gap, VerticalAlignment=VerticalAlignment.Center };
        foreach (var child in items) panel.Children.Add(child);
        return panel;
    }
    private static void Bare(Button b)
    {
        b.Style = Resource<Style>("SubtleButtonStyle");
        b.Background = Ink(0,0); b.BorderBrush = Ink(0,0); b.BorderThickness = new Thickness(0);
        b.Padding = new Thickness(6,2,6,2); b.MinHeight=0; b.MinWidth=0; b.CornerRadius=new CornerRadius(10);
    }
    private Button Tool(string glyph,string name,RoutedEventHandler handler)
    {
        var b = new Button { Content=Symbol(glyph,17), Width=34, Height=34 };
        Bare(b); b.Click += handler; ToolTipService.SetToolTip(b,name); AutomationProperties.SetName(b,name);
        return b;
    }
    private Button Pill(string text,RoutedEventHandler handler,bool primary=false)
    {
        var b = new Button { Content=text,FontSize=13,CornerRadius=new CornerRadius(18), MinHeight=28,
            Padding=new Thickness(14,5,14,5), Background=primary ? accent : hover, BorderBrush=line };
        if(primary) b.Foreground=Ink(0x102119);
        b.PointerEntered+=(_,_)=>Hover(b,.82);b.PointerExited+=(_,_)=>Hover(b,1);
        b.Click += handler;
        return b;
    }
    private Border Card(UIElement child,double radius=20,double inset=16) => new() { Child=child, Padding=new Thickness(inset),
        CornerRadius=new CornerRadius(radius), Background=surface, BorderBrush=line, BorderThickness=new Thickness(1) };
    private static UIElement Leaf()
    {
        // Original leaf silhouette in a 64 point drawing space.
        var fig = new PathFigure { StartPoint = new Point(2,20), IsClosed=true };
        void Curve(int a,int b,int c,int d,int x,int y) => fig.Segments.Add(new BezierSegment {
            Point1=new Point(a,b),Point2=new Point(c,d),Point3=new Point(x,y) });
        Curve(12,27,22,15,35,16); Curve(46,16,51,23,52,32); Curve(41,25,25,37,17,29);
        Curve(21,42,51,24,62,45); Curve(65,50,59,53,56,49); Curve(53,45,51,42,47,41);
        Curve(34,57,6,52,2,20);
        var geo = new PathGeometry(); geo.Figures.Add(fig);
        return new Microsoft.UI.Xaml.Shapes.Path { Data=geo, Width=64, Height=64, Fill=Ink(0xffffff) };
    }
    private static readonly string[] markNames = ["叶子","花朵","星星","闪光","小猫","爪印","爱心","月亮","太阳"];
    private static readonly string[] markSymbols = ["","✿","★","✦","🐈","🐾","♥","☾","☀"];
    private Border Mark(double size,int? index=null)
    {
        var gradient = new LinearGradientBrush { StartPoint = new Point(0,0),EndPoint = new Point(1,1) };
        gradient.GradientStops.Add(new GradientStop { Color=Rgb(0xd6e6a6),Offset=0 });
        gradient.GradientStops.Add(new GradientStop { Color=Rgb(0x47825c),Offset=1 });
        var b = new Border { Width=size, Height=size, CornerRadius=new CornerRadius(size/2), Background=gradient,
            BorderBrush=Ink(0xffffff,100), BorderThickness=new Thickness(1), Padding=new Thickness(size*.19) };
        DrawMark(b,index ?? prefs.Mark);
        if(index==null && size>=40 && size!=96) marks[b]=0;
        return b;
    }
    private static void DrawMark(Border b,int index)
    {
        var content = index>0 && index<markSymbols.Length ? (UIElement)new TextBlock { Text=markSymbols[index],FontSize=52,Foreground=Ink(0xffffff) } : Leaf();
        b.Child=new Viewbox { Child=content };
    }
    private void Recolor()
    {
        tintChange?.Stop();tintChange=null;
        bool dark = Root.ActualTheme == ElementTheme.Dark;
        surface.Color=Rgb(dark?0x1f1f20:0xfefefe,248);
        rail.Color=Rgb(dark?0x1c1c1d:0xf4f5f7,238);
        line.Color=Rgb(dark?0xffffff:0, dark?(byte)32:(byte)26);
        quiet.Color=Rgb(dark?0xffffff:0,146);
        toolbar.Color=Rgb(dark?0x23282b:0xeceff1,231);
        hover.Color=Rgb(dark?0xffffff:0,dark?(byte)18:(byte)12);
        var color = prefs.Tint ?? (dark ? 0xa6ca94 : 0x407852);
        accent.Color=Rgb(color); userColor.Color=Rgb(color,46);
        backdropPaint.GradientStops.Clear();
        backdropPaint.GradientStops.Add(new GradientStop { Offset=0,Color=Rgb(dark ? 0x31342e : 0xe5efe6) });
        backdropPaint.GradientStops.Add(new GradientStop { Offset=.72,Color=Rgb(dark ? 0x202021 : 0xf6f6f7) });
        foreach(var mark in marks.Keys) DrawMark((Border)mark,prefs.Mark);
    }
    private void RefreshNavigation()
    {
        foreach(var entry in routes)
        {
            var selected = entry.Key == currentRoute;
            entry.Value.Background=selected ? Ink(0x075ace) : Ink(0,0);
            entry.Value.Foreground=selected ? Ink(0xffffff) : Ink(Root.ActualTheme == ElementTheme.Dark ? 0xededed:0x222222);
        }
        newChat.Visibility=currentRoute is "chat" or "work"?Visibility.Visible:Visibility.Collapsed;
        historyPane.Visibility=currentRoute is "chat" or "work" ? Visibility.Visible:Visibility.Collapsed;
        recent.Text=L(working ? "最近工作":"最近对话");
        SearchBox.PlaceholderText=L(working ? "搜索工作对话":"搜索对话");
        bankState.Text=L(Directory.Exists(Path.Combine(LocalSettings.Root,"Viridis-v1")) ? "本地声库就绪" : "安装声库");
        partner.Text=working ? "工作":Character;
        toolGroup.Visibility=currentRoute is "call" or "extensions" ? Visibility.Collapsed : Visibility.Visible;
        UpdateRail();
    }
    private string Character => prefs.Name.Trim().Length>0 ? prefs.Name.Trim() : "小松绿";
    private void UpdateRail()
    {
        var hidden=hideSide || Root.ActualWidth is >0 and <705;
        sideWidth.Width=new GridLength(hidden?0:205);
        side.Visibility=hidden?Visibility.Collapsed:Visibility.Visible;
        showSide.Visibility=hidden?Visibility.Visible:Visibility.Collapsed;
        titleArea.Margin=new Thickness(hidden?95:0,0,0,0);
    }
    private void SetArtwork()
    {
        var file = prefs.Background == "" ? Path.Combine(AppContext.BaseDirectory,"Personal","official-standing.png") : prefs.Background;
        Backdrop.Source = File.Exists(file) ? new Microsoft.UI.Xaml.Media.Imaging.BitmapImage(new Uri(file)) : null;
        PlaceArtwork();
    }
    private void PlaceArtwork()
    {
        Backdrop.Width=Math.Max(1,(Root.ActualWidth-sideWidth.Width.Value)*(prefs.Fill ? 1:.67));
        Backdrop.Height=Math.Max(1,Root.ActualHeight*(prefs.Fill ? 1:.94));
        Backdrop.Stretch=prefs.Fill ? Stretch.UniformToFill : Stretch.Uniform;
        Backdrop.Opacity=Math.Clamp(prefs.Opacity,.04,.28)*(prefs.Fill?.85:1);
    }
    private void ConfigureFrame(Grid header,Grid top)
    {
        if (AppWindow.Presenter is not OverlappedPresenter presenter) return;
        presenter.SetBorderAndTitleBar(true,false);
        var area=DisplayArea.GetFromWindowId(AppWindow.Id,DisplayAreaFallback.Primary).WorkArea;
        var width=Math.Min(1050,area.Width-20);
        var height=Math.Min(765,area.Height-22);
        AppWindow.MoveAndResize(new global::Windows.Graphics.RectInt32(area.X+(area.Width-width)/2,area.Y+(area.Height-height)/2,width,height));
        void Zoom() { if(presenter.State==OverlappedPresenterState.Maximized) presenter.Restore(); else presenter.Maximize(); }
        Button Dot(int color,string name,Action action)
        {
            var b=new Button { Width=13,Height=13,Content=new Ellipse { Fill=Ink(color),Width=12,Height=12 } };
            Bare(b); b.Padding=new Thickness(0); b.Click+=(_,_)=>action();
            AutomationProperties.SetName(b,name);ToolTipService.SetToolTip(b,name);
            return b;
        }
        var dots=Row(7, Dot(0xff5f57,"关闭",Close),Dot(0xfebc2e,"最小化",()=>presenter.Minimize()),Dot(0x28c840,"缩放",Zoom));
        dots.Margin=new Thickness(21,0,0,0); dots.HorizontalAlignment=HorizontalAlignment.Left;
        dots.VerticalAlignment=VerticalAlignment.Top; dots.Height=52;
        Grid.SetColumnSpan(dots,2); Root.Children.Add(dots);
        foreach(var drag in new[]{header,top})
        {
            drag.Background=Ink(0,0);
            drag.PointerPressed+=(_,e)=>{
                if (!e.GetCurrentPoint(drag).Properties.IsLeftButtonPressed) return;
                var hwnd=WinRT.Interop.WindowNative.GetWindowHandle(this);
                ReleaseCapture();
                SendMessageW(hwnd,0x00A1,2,0);
            };
            drag.DoubleTapped+=(_,_)=>Zoom();
        }
    }
    [DllImport("user32.dll")] private static extern bool ReleaseCapture();
    [DllImport("user32.dll")] private static extern nint SendMessageW(nint hwnd,uint msg,nint wparam,nint lparam);

    private UIElement Welcome()
    {
        var list = new StackPanel { Spacing=18, HorizontalAlignment=HorizontalAlignment.Center,
            Margin=new Thickness(0,18,0,18) };
        list.Children.Add(Mark(96));
        var heading=Label(L(working?"今天，做点什么？":"今天，聊点什么？"),30,true);
        heading.HorizontalAlignment=HorizontalAlignment.Center;
        list.Children.Add(heading);
        var row=Row(10);
        row.HorizontalAlignment=HorizontalAlignment.Center;
        if (working) row.Children.Add(Pill(L("选择项目"),ChooseFolder));
        else if(string.IsNullOrWhiteSpace(config.Model)) row.Children.Add(Pill(L("配置陪聊 API"),(_,_)=>OpenSettings("连接"),true));
        else foreach(var text in new[]{"今天过得怎么样","聊聊窗边的植物"})
            row.Children.Add(Pill(text,(_,_)=>{Composer.Text=text;Composer.Focus(FocusState.Programmatic);}));
        list.Children.Add(row);
        return list;
    }
}
