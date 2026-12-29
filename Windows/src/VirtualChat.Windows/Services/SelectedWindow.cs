using System.Diagnostics;
using System.Windows.Automation;
using System.Runtime.InteropServices;
using System.Text;
using VirtualChat.Core;
namespace VirtualChat.Windows.Services;

internal sealed record DesktopTarget(int Pid,nint Handle,DateTime Start,string Label);
internal sealed class SelectedWindow
{
    private readonly Dictionary<string,AutomationElement> controls=[];
    private DesktopTarget? target;
    internal string Label=>target?.Label??"请先选择窗口";
    [DllImport("user32.dll")]static extern bool IsWindowVisible(nint handle);
    internal static DesktopTarget[] Choices()
    {
        var found=new List<DesktopTarget>();
        foreach(var p in Process.GetProcesses())
        using(p)
        {
            try
            {
                if(p.Id==Environment.ProcessId||p.MainWindowHandle==0||!IsWindowVisible(p.MainWindowHandle)||p.MainWindowTitle.Length==0)continue;
                found.Add(new(p.Id,p.MainWindowHandle,p.StartTime,p.ProcessName+" · "+TextElements.Take(p.MainWindowTitle,65)));
            }catch(System.ComponentModel.Win32Exception){}catch(InvalidOperationException){}
        }
        return found.OrderBy(x=>x.Label).ToArray();
    }
    internal void Choose(DesktopTarget? window){target=window;controls.Clear();}
    private AutomationElement Root()
    {
        var current=target??throw new InvalidOperationException("请先选择目标窗口。");
        using var process=Process.GetProcessById(current.Pid);
        if(process.StartTime!=current.Start || process.MainWindowHandle!=current.Handle || !IsWindowVisible(current.Handle))
            throw new InvalidOperationException("目标窗口已变化，请重新选择。");
        return AutomationElement.FromHandle(current.Handle);
    }
    internal string Snapshot()
    {
        var root=Root();controls.Clear();
        var nodes=new Queue<AutomationElement>();nodes.Enqueue(root);
        var result=new StringBuilder();int visited=0;
        while(nodes.TryDequeue(out var node)&&visited++<500 && controls.Count<100)
        {
            var info=node.Current;
            if(info.IsPassword || info.ProcessId!=target!.Pid)continue;
            if(!info.IsOffscreen && info.IsEnabled && !string.IsNullOrWhiteSpace(info.Name) && (info.ControlType==ControlType.Edit || info.ControlType==ControlType.Button || info.ControlType==ControlType.MenuItem || info.ControlType==ControlType.Hyperlink))
            {
                string id=Guid.NewGuid().ToString("N")[..10];controls[id]=node;
                result.AppendLine($"{id} {info.LocalizedControlType} {TextElements.Take(info.Name,100)}");
            }
            var walker=TreeWalker.ControlViewWalker;
            for(var child=walker.GetFirstChild(node);child!=null && nodes.Count<500;child=walker.GetNextSibling(child))nodes.Enqueue(child);
        }
        return result.ToString();
    }
    internal string Describe(string id)
    {
        if(!controls.TryGetValue(id,out var control))throw new InvalidOperationException("快照已过期。");
        var props=control.Current;
        if(props.IsOffscreen || props.IsPassword || !props.IsEnabled || props.ProcessId!=target?.Pid)throw new InvalidOperationException("控件不可操作。");
        return props.LocalizedControlType+" · "+props.Name;
    }
    internal string Act(string id,string expected,string? text)
    {
        var root=Root();
        if(Describe(id)!=expected)throw new InvalidOperationException("控件已更改。");
        var control=controls[id];controls.Clear();
        var ancestor=control;
        for(int depth=0;depth<60 && ancestor!=null && !Automation.Compare(root,ancestor);depth++)
            ancestor=TreeWalker.ControlViewWalker.GetParent(ancestor);
        if(ancestor==null || !Automation.Compare(root,ancestor))throw new InvalidOperationException("该控件不在已选窗口内。");
        if(text==null && control.TryGetCurrentPattern(InvokePattern.Pattern,out var action))((InvokePattern)action).Invoke();
        else if(text!=null && control.Current.ControlType==ControlType.Edit &&
            control.TryGetCurrentPattern(ValuePattern.Pattern,out var value) && !((ValuePattern)value).Current.IsReadOnly)((ValuePattern)value).SetValue(text);
        else throw new InvalidOperationException("该控件不支持此操作。");
        return "已调用控件。请重新获取快照确认结果。";
    }
}
