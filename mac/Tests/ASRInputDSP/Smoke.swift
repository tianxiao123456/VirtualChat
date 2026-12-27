import Foundation
import Darwin

@main struct Smoke {
  static func main() {
    let url=URL(fileURLWithPath:CommandLine.arguments[1])
    let missing=CallInputDSP(libraryURL: url.appendingPathExtension("missing"))
    precondition(!missing.isEnhanced && missing.latencySamples==0)
    let f:[Float]=[0.1,-0.2,0.3]
    precondition(missing.process(f)==f && missing.finish().isEmpty)
    let dsp=CallInputDSP(libraryURL:url)
    precondition(dsp.isEnhanced && dsp.latencySamples==340)
    precondition(dsp.process([Float](repeating:0,count:512)).allSatisfy{$0==0})
    dsp.reset()
    let x=(0..<17011).map{Float(sin(Double($0) * 0.19) * 0.15)}
    let y=dsp.process(x)
    precondition(y.count==x.count && y.allSatisfy{$0.isFinite})
    let tail=dsp.finish()
    precondition(tail.count==340)
    // reset/new capture must not retain old speech samples.
    precondition(dsp.process([Float](repeating:0,count:1000)).allSatisfy{$0==0})
    dsp.reset()
    var pieces=[Float]()
    for i in stride(from:0,to:x.count,by:317) {
       pieces += dsp.process(Array(x[i..<min(i+317,x.count)]))
    }
    precondition(pieces==y)
    dsp.reset()
    let pair=dsp.processPair(x)
    precondition(pair.enhanced==y)
    precondition(pair.dry==Array(repeating:Float(0), count:340)+Array(x.dropLast(340)))
    let drain=dsp.finishPair()
    precondition(drain.dry==Array(x.suffix(340)))
    precondition(missing.processWithDry(f).dry==f && missing.finishWithDry().dry.isEmpty)
    let malformed=[Float.nan,Float.infinity,-Float.infinity,2,-2]
    precondition(dsp.process(malformed).allSatisfy{$0.isFinite && abs($0)<=1})
    print("PASS Swift signature verified dlopen, exact dimensions, bounded state, reset/flush, split invariance and missing fallback")
  }
}
