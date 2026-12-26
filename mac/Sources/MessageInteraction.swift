import SwiftUI
import AppKit

/// A stable invisible hit-area keeps the rail available while pointer moves
/// from bubble to icon. No layout movement on hover; only the rail animates.
struct MessageHoverGroup<Content:View,Actions:View>:View {
    let mine:Bool
    let receipt:Bool
    @ViewBuilder let content:Content
    @ViewBuilder let actions:Actions
    @State private var hovered=false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    init(mine:Bool,receipt:Bool,@ViewBuilder content:()->Content,@ViewBuilder actions:()->Actions){
        self.mine=mine;self.receipt=receipt;self.content=content();self.actions=actions()
    }
    var body:some View {
        VStack(alignment:mine ? .trailing:.leading,spacing:2){
            content
            HStack(spacing:6){
                HStack(spacing:4){actions}
                    .foregroundStyle(.secondary)
                    .frame(height:22)
                    .offset(y:hovered || reduceMotion ? 0:9)
                    .opacity(hovered ? 1:0)
                    .allowsHitTesting(hovered)
                    .accessibilityHidden(!hovered)
                if receipt {
                    Text("已读").font(.system(size:10,weight:.regular)).foregroundStyle(.secondary)
                        .padding(.trailing,3).help("API 已确认接收消息")
                }
            }.frame(height:22)

        }.contentShape(Rectangle())
        .background(MessageHoverTracker{value in
            guard value != hovered else{return}
            withAnimation(reduceMotion ? nil:.timingCurve(0.22,1,0.36,1,duration:0.23)){hovered=value}
        })
        .onHover{value in
            guard value != hovered else{return}
            withAnimation(reduceMotion ? nil:.timingCurve(0.22,1,0.36,1,duration:0.23)){hovered=value}
        }
    }
}
private struct MessageHoverTracker:NSViewRepresentable{
    let changed:(Bool)->Void
    class Tracker:NSView{
        var changed:(Bool)->Void={_ in}
        private var area:NSTrackingArea?
        override func updateTrackingAreas(){
            super.updateTrackingAreas()
            if let area{removeTrackingArea(area)}
            let next=NSTrackingArea(rect:.zero,options:[.activeAlways,.mouseEnteredAndExited,.mouseMoved,.inVisibleRect],owner:self,userInfo:nil)
            addTrackingArea(next);area=next
        }
        override func hitTest(_ point:NSPoint)->NSView?{nil}
        override func mouseEntered(with event:NSEvent){changed(true)}
        override func mouseMoved(with event:NSEvent){changed(true)}
        override func mouseExited(with event:NSEvent){changed(false)}
    }
    func makeNSView(context:Context)->Tracker{let view=Tracker();view.changed=changed;return view}
    func updateNSView(_ view:Tracker,context:Context){view.changed=changed}
}
struct MessageRailButton:View {
    let icon:String
    let label:String
    var disabled=false
    var shortcut:KeyboardShortcut?=nil
    let action:()->Void
    @State private var hovering=false
    var body:some View {
        Button(action:action){Image(systemName:icon).font(.system(size:12,weight:.medium))
                .foregroundStyle(hovering ? Color.primary:Color.secondary)
                .frame(width:24,height:22).contentShape(Rectangle())}
            .buttonStyle(.plain).disabled(disabled).keyboardShortcut(shortcut).accessibilityLabel(Text(LocalizedStringKey(label)))
            .help(Text(LocalizedStringKey(label))).onHover{hovering=$0}
    }
}
struct MessageReplyQuote:View {
    let reference:ChatReplyReference
    var body:some View {
        HStack(alignment:.top,spacing:7){
            RoundedRectangle(cornerRadius:1.5).fill(Color.secondary.opacity(0.35)).frame(width:2)
            VStack(alignment:.leading,spacing:2){
                Text(reference.role=="user" ? "你":"助手").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Text(verbatim:reference.displayExcerpt+(reference.truncated ? "…":""))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }.fixedSize(horizontal:false,vertical:true).padding(.vertical,2)
            .accessibilityLabel("引用消息")
    }
}
struct MessageReplyComposer:View {
    let reference:ChatReplyReference
    let onCancel:()->Void
    var body:some View {
        HStack(alignment:.center,spacing:10){
            Image(systemName:"arrowshape.turn.up.left").font(.caption).foregroundStyle(.secondary)
            MessageReplyQuote(reference:reference)
            Spacer(minLength:0)
            MessageRailButton(icon:"xmark",label:"取消引用",action:onCancel)
        }.padding(.horizontal,10).padding(.vertical,4)
            .background(.quaternary,in:RoundedRectangle(cornerRadius:10))
    }
}
struct MessageWaitingLine:View {
    let text:String
    var shortcut:KeyboardShortcut?=nil
    let onCancel:()->Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body:some View {
        HStack(spacing:6){
            Image(systemName:"ellipsis").font(.system(size:11,weight:.medium))
                .symbolEffect(.pulse,options:.repeating,isActive:!reduceMotion)
            Text(LocalizedStringKey(text)).font(.system(size:12,weight:.regular)).lineLimit(1)
            MessageRailButton(icon:"stop.fill",label:"停止",shortcut:shortcut,action:onCancel)
            Spacer(minLength:0)
        }.foregroundStyle(.secondary).accessibilityElement(children:.combine)
    }
}

struct MessageRateMenu:View {
    let rate:Float
    let disabled:Bool
    let onChange:(Float)->Void
    var body:some View {
        Menu {
            ForEach(MessageAudioIndex.rates,id:\.self){value in
                Button {onChange(value)} label:{
                    if rate==value {Label(String(format:"%g×",value),systemImage:"checkmark")}
                    else {Text(String(format:"%g×",value))}
                }
            }
        } label:{Text(String(format:"%g×",rate)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary).fixedSize().padding(.horizontal,2)}
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(disabled)
            .accessibilityLabel("倍速").help("调整试听倍速，不改变导出音频")
    }
}
