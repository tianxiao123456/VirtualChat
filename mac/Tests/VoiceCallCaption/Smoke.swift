import Foundation
import AppKit

@main struct CaptionSmoke {
    @MainActor static func main() {
        let sentence="你好，今天的天气很不错！日本語も English・e\u{301}・👩🏽‍💻一起说。"
        let graphemes=Array(sentence)
        let count=graphemes.count
        precondition(CallInputTiming.count(elapsed:0,total:0)==0)
        precondition(CallInputTiming.count(elapsed:0,total:count)==1)
        for size in [1,7,count,100] {
            var previous=0
            for frame in 0...1400 {
                let n=CallInputTiming.count(elapsed:Double(frame)/1000,total:size)
                precondition(n>=previous && n<=size && n-previous<=1)
                previous=n
            }
            precondition(previous==size)
        }
        print("PASS speech input grapheme reveal, immediate first character and bounded long-text timing")
        precondition(graphemes.contains("e\u{301}"))
        precondition(graphemes.contains("👩🏽‍💻"))
        let duration=2.4
        let finish=CallCaptionTiming.window(duration:duration,count:count)
        precondition(CallCaptionTiming.visibleCount(elapsed:0,duration:duration,count:count)==0)
        precondition(CallCaptionTiming.visibleCount(elapsed:finish,duration:duration,count:count)==count)
        precondition(CallCaptionTiming.visibleCount(elapsed:finish/2,duration:duration,count:count)<count)
        var last=0
        for i in 0...240 {
            let current=CallCaptionTiming.visibleCount(elapsed:Double(i)/100,
                duration:duration,count:count)
            precondition(current>=last && current<=count)
            let prefix=String(graphemes.prefix(current))
            precondition(Array(prefix).count==current)
            last=current
        }
        precondition(last==count)
        precondition(CallCaptionTiming.visibleCount(elapsed:-1,duration:duration,count:count)==0)
        precondition(CallCaptionTiming.visibleCount(elapsed:.nan,duration:duration,count:count)==0)
        precondition(CallCaptionTiming.window(duration:nil,count:10)>0)
        print("PASS grapheme pacing, Unicode clusters, monotonic progression, bounded audio-duration and fixture fallback")

        // Exercise every intermediate caption as it appears during playback.
        // Since the view positions itself at available/2, its target geometry
        // and every interpolated intermediate frame share one exact center.
        for viewport in [CGSize(width:420,height:195),CGSize(width:780,height:295),CGSize(width:240,height:118)] {
            let expected=CGPoint(x:viewport.width/2,y:viewport.height/2)
            var previous:CallCaptionLayout?
            var grew=false
            var wrapped=false
            for n in 0...count {
                let layout=CallCaptionLayout.measure(text:String(graphemes.prefix(n)),playback:true,available:viewport)
                let f=layout.frame
                precondition(abs(f.midX-expected.x)<0.001 && abs(f.midY-expected.y)<0.001)
                precondition(f.minX>=0 && f.minY>=0 && f.maxX<=viewport.width && f.maxY<=viewport.height)
                if let prior=previous {
                    grew = grew || f.width>prior.frame.width || f.height>prior.frame.height
                    wrapped = wrapped || layout.radius<f.height/2
                    for i in 0...20 {
                        let t=CGFloat(i)/20
                        func lerp(_ a:CGFloat,_ b:CGFloat)->CGFloat{a+(b-a)*t}
                        let morph=CGRect(x:lerp(prior.frame.minX,f.minX),y:lerp(prior.frame.minY,f.minY),
                            width:lerp(prior.frame.width,f.width),height:lerp(prior.frame.height,f.height))
                        precondition(abs(morph.midX-expected.x)<0.001 && abs(morph.midY-expected.y)<0.001)
                    }
                }
                previous=layout
            }
            let idle=CallCaptionLayout.measure(text:"等待你说话",playback:false,available:viewport)
            precondition(grew && wrapped)
            precondition(abs(idle.frame.midX-expected.x)<0.001 && abs(idle.frame.midY-expected.y)<0.001)
            let long=CallCaptionLayout.measure(text:String(repeating:sentence,count:12),playback:true,available:viewport)
            precondition(long.overflow && long.frame.maxX<=viewport.width && long.frame.maxY<=viewport.height)
            print("PASS centered pill → card → pill morph, responsive dimensions, overflow",Int(viewport.width),Int(viewport.height))
        }
    }
}
