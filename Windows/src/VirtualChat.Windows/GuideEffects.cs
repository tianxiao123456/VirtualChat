using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Animation;
using VirtualChat.Windows.Services;
using global::Windows.Foundation;
using ShapePath=Microsoft.UI.Xaml.Shapes.Path;
namespace VirtualChat.Windows;

public sealed partial class MainWindow
{
    // Same 21 point grid, 175 point pointer influence and smoothstep as OnboardingDotField.
    private void PaintField(Grid parent,int page,bool dark)
    {
        var field=new Canvas{IsHitTestVisible=false,Margin=new Thickness(-30,-24,-30,-24),Opacity=page==4?1:.52};
        Grid.SetRowSpan(field,3);parent.Children.Add(field);
        int color=dark?0xffffff:0;
        var pattern=new ShapePath{Fill=Ink(color,33)};
        field.Children.Add(pattern);
        bool moving=Animate;
        int delta=moving?page*13:0;
        field.SizeChanged+=(_,_)=>{
            var mesh=new GeometryGroup();
            for(int y=-delta;y<field.ActualHeight+22;y+=21)
                for(int x=0;x<field.ActualWidth+1;x+=21)mesh.Children.Add(new EllipseGeometry{Center=new Point(x,y),RadiusX=1.2,RadiusY=1.2});
            pattern.Data=mesh;
        };
        if(!moving)return;
        if(page!=0)Enter(field,850,13,.31,.82,.28,1);
        var rings=new List<ShapePath>();
        for(int i=1;i<=9;i++)
        {
            var dots=new ShapePath{Fill=Ink(color,(byte)Math.Round(64*i/9d))};rings.Add(dots);field.Children.Add(dots);
        }
        var timer=new DispatcherTimer{Interval=TimeSpan.FromMilliseconds(32)};
        Point cursor=new(),origin=new(),aim=new();double weight=0,from=0,to=0;long start=0;
        void Move(Point point,double target)
        {
            origin=weight<.001?point:cursor;aim=point;from=weight;to=target;start=Environment.TickCount64;
            if(!timer.IsEnabled)timer.Start();
        }
        parent.PointerMoved+=(_,e)=>Move(e.GetCurrentPoint(field).Position,1);
        parent.PointerExited+=(_,_)=>Move(cursor,0);
        parent.Unloaded+=(_,_)=>timer.Stop();
        timer.Tick+=(_,_)=>{
            var t=Math.Clamp((Environment.TickCount64-start)/180d,0,1);
            double mix=1-Math.Pow(1-t,3);
            cursor=new Point(origin.X+(aim.X-origin.X)*mix,origin.Y+(aim.Y-origin.Y)*mix);
            weight=from+(to-from)*mix;
            var layers=rings.Select(_=>new GeometryGroup()).ToArray();
            int left=(int)cursor.X/21*21,top=((int)cursor.Y+delta)/21*21-delta;
            for(int x=left-168;x<=left+168;x+=21)
                for(int y=top-168;y<=top+168;y+=21)
                {
                    double dx=x-cursor.X,dy=y-cursor.Y;
                    var v=Math.Max(0,1-Math.Sqrt(dx*dx+dy*dy)/175);
                    var eased=v*v*(3-2*v)*weight;
                    if(eased<.04)continue;
                    double r=1.2+3.4*eased;
                    layers[Math.Clamp((int)Math.Round(eased*9)-1,0,8)].Children.Add(new EllipseGeometry{Center=new Point(x,y),RadiusX=r,RadiusY=r});
                }
            for(int i=0;i<rings.Count;i++)rings[i].Data=layers[i];
            if(t>=1)timer.Stop();
        };
    }
    private async void FinishGuide()
    {
        if(guide==null || !guide.IsHitTestVisible)return;
        var previous=guide;previous.IsHitTestVisible=false;
        if(Animate)
        {
            foreach(var child in previous.Children.OfType<FrameworkElement>())
            {
                bool content=child is ScrollViewer,field=child is Canvas;
                Enter(child,field?850:content?780:650,-Root.ActualHeight*(field?1.04:content?1.45:.83),
                    field?.31:content?.19:.23,field?.82:1,field?.28:content?.22:.32,1,true);
            }
            await Task.Delay(850);
        }
        if(previous==guide)Introduction(5);
    }
}
