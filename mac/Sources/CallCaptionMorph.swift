import SwiftUI
import AppKit

/// Reveal only the visible transcript. The call model already owns the
/// complete text, so presentation never delays a request or changes history.
enum CallInputTiming {
    static func count(elapsed:Double,total:Int)->Int {
        guard total>0,elapsed.isFinite,elapsed>=0 else{return 0}
        let step=min(0.055,1.4/Double(total))
        if elapsed>=step*Double(total-1){return total}
        return 1+Int(elapsed/step)
    }
}

struct CallInputCaption:View {
    let label:LocalizedStringKey
    let text:String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed=0

    var body:some View {
        let n=reduceMotion ? text.count:revealed
        // Transparent suffix reserves the final line breaks and width.
        HStack(alignment:.firstTextBaseline,spacing:4) {
            Text(label).fixedSize()
            (Text(verbatim:String(text.prefix(n))) + Text(verbatim:String(text.dropFirst(n))).foregroundColor(.clear))
                .lineLimit(2)
        }
        .font(.caption).foregroundStyle(.secondary).frame(maxWidth:360)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(Text(label) + Text(verbatim:" "+text))
        .task(id:reduceMotion){
            guard !reduceMotion else{revealed=text.count;return}
            let start=ContinuousClock.now,total=text.count
            while !Task.isCancelled && revealed<total {
                let delta=start.duration(to:.now).components
                let elapsed=Double(delta.seconds)+Double(delta.attoseconds)/1e18
                let next=CallInputTiming.count(elapsed:elapsed,total:total)
                if next != revealed{revealed=next}
                if next==total{return}
                do{try await Task.sleep(for:.milliseconds(16))}catch{return}
            }
        }
    }
}

/// Estimate reveal timing from the actual WAV duration. The local voicebank
/// does not provide word alignment, so this is a paced grapheme preview, not
/// a claim of phoneme-accurate subtitles.
enum CallCaptionTiming {
    static func window(duration:TimeInterval?,count:Int)->TimeInterval {
        guard let duration,duration.isFinite,duration>0 else {
            return max(0.22,min(30,Double(count)*0.095))
        }
        return max(0.001,duration*0.95)
    }
    static func visibleCount(elapsed:TimeInterval,duration:TimeInterval?,count:Int)->Int {
        guard count>0,elapsed.isFinite,elapsed>=0 else{return 0}
        let end=window(duration:duration,count:count)
        let first=min(0.035,end*0.12)
        guard elapsed>=first else{return 0}
        if count==1 || elapsed>=end{return count}
        let fraction=max(0,min(1,(elapsed-first)/max(0.001,end-first)))
        return min(count,1+Int((fraction*Double(count-1)).rounded(.down)))
    }
}

/// Preview geometry is computed on the visible prefix alone. Its center is
/// independent of text length, including while SwiftUI interpolates frames.
struct CallCaptionLayout {
    let frame:CGRect
    let radius:CGFloat
    let fontSize:CGFloat
    let overflow:Bool
    static func measure(text:String,playback:Bool,available:CGSize,pointSize:CGFloat=23)->Self {
        let maximumWidth=max(44,min(550,available.width-36))
        let maximumHeight=max(34,min(224,available.height-10))
        let empty=playback && text.isEmpty
        if empty {
            let side=min(44,maximumWidth,maximumHeight)
            let rect=CGRect(x:(available.width-side)/2,y:(available.height-side)/2,width:side,height:side)
            return .init(frame:rect,radius:side/2,fontSize:20,overflow:false)
        }
        // A trailing dot is part of the text presentation, so reserve its
        // approximate width when deciding when the capsule should wrap.
        let string=(text+(playback ? " ●":"")) as NSString
        var fontSize:CGFloat=playback ? pointSize:14
        let horizontal:CGFloat=playback ? 20:16
        let vertical:CGFloat=playback ? 13:9
        var width:CGFloat=0
        var contentHeight:CGFloat=0
        while true {
            let attributes:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:fontSize,weight:playback ? .medium:.regular)]
            let options:NSString.DrawingOptions=[.usesLineFragmentOrigin,.usesFontLeading]
            let natural=string.boundingRect(with:CGSize(width:10000,height:10000),options:options,attributes:attributes).width
            width=min(maximumWidth,max(playback ? 62:118,ceil(natural)+horizontal*2+4))
            contentHeight=ceil(string.boundingRect(with:CGSize(width:max(1,width-horizontal*2),height:10000),options:options,attributes:attributes).height)
            if contentHeight+vertical*2<=maximumHeight || fontSize<=16 || !playback{break}
            fontSize-=1
        }
        let height=min(maximumHeight,max(playback ? 48:42,contentHeight+vertical*2+4))
        let multiline=contentHeight>fontSize*1.65
        let radius=multiline ? min(24,height/2):height/2
        let rect=CGRect(x:(available.width-width)/2,y:(available.height-height)/2,width:width,height:height)
        return .init(frame:rect,radius:radius,fontSize:fontSize,overflow:contentHeight+vertical*2>maximumHeight)
    }
}

struct CallCaptionMorph:View {
    let sentence:String
    let runID:UUID?
    let duration:TimeInterval?
    let hint:String
    let available:CGSize
    let accent:Color
    let surface:Color
    var startedAt:ContinuousClock.Instant?=nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible=""
    @State private var visibleRunID:UUID?
    @State private var visibleCount=0

    private var playing:Bool{runID != nil}
    private var prefix:String{visibleRunID==runID && playing ? visible:""}
    private var layout:CallCaptionLayout{
        CallCaptionLayout.measure(text:playing ? prefix:hint,playback:playing,available:available)
    }
    private var caption:Text {
        Text(verbatim:prefix).foregroundColor(.primary)
          + Text("  ●").font(.system(size:10,weight:.bold)).foregroundColor(accent)
    }
    var body:some View {
        let shape=RoundedRectangle(cornerRadius:layout.radius,style:.continuous)
        ZStack {
            shape.fill(surface)
                .overlay(shape.strokeBorder(.primary.opacity(0.09),lineWidth:0.8))
                .shadow(color:.black.opacity(0.09),radius:15,y:5)
            if playing {
                if prefix.isEmpty {
                    Circle().fill(accent).frame(width:8,height:8)
                }else if layout.overflow {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            caption.font(.system(size:layout.fontSize,weight:.medium))
                                .multilineTextAlignment(.center)
                                .frame(maxWidth:.infinity).id("caption-content")
                        }.scrollIndicators(.hidden)
                        .task(id:prefix){proxy.scrollTo("caption-content",anchor:.bottom)}
                    }.padding(.horizontal,20).padding(.vertical,13)
                }else{
                    caption.font(.system(size:layout.fontSize,weight:.medium))
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.82)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .padding(.horizontal,20).padding(.vertical,13)
                }
            }else{
                Text(LocalizedStringKey(hint)).font(.system(size:14,weight:.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .padding(.horizontal,16)
            }
        }
        .frame(width:layout.frame.width,height:layout.frame.height)
        .clipShape(shape)
        .accessibilityElement(children:.ignore)
        .accessibilityLabel(Text(verbatim:playing ? (prefix.isEmpty ? hint:prefix):hint))
        .accessibilityIdentifier("call-caption-preview")
        .animation(reduceMotion ? nil:.timingCurve(0.2,0.82,0.18,1,duration:playing ? 0.19:0.30),value:layout.frame.size)
        .animation(reduceMotion ? nil:.timingCurve(0.2,0.82,0.18,1,duration:0.19),value:layout.radius)
        // The position never depends on the current preview size.
        .position(x:available.width/2,y:available.height/2)
        .task(id:runID){await typewrite(runID,sentence:sentence,duration:duration)}
        .onChange(of:reduceMotion){_,reduced in
            if reduced,let runID,visibleRunID==runID{visible=sentence;visibleCount=sentence.count}
        }
    }
    @MainActor private func typewrite(_ id:UUID?,sentence:String,duration:TimeInterval?)async{
        guard !Task.isCancelled else{return}
        visibleRunID=id;visible="";visibleCount=0
        guard id != nil,!sentence.isEmpty else{return}
        let graphemes=Array(sentence)
        if reduceMotion{visible=sentence;visibleCount=graphemes.count;return}
        let start=startedAt ?? ContinuousClock.now
        while !Task.isCancelled,visibleRunID==id,visibleCount<graphemes.count {
            let elapsed=start.duration(to:.now).components
            let seconds=Double(elapsed.seconds)+Double(elapsed.attoseconds)/1e18
            let n=CallCaptionTiming.visibleCount(elapsed:seconds,duration:duration,count:graphemes.count)
            if n>visibleCount {
                visibleCount=n;visible=String(graphemes.prefix(n))
            }
            do{try await Task.sleep(for:.milliseconds(16))}catch{return}
        }
    }
}
