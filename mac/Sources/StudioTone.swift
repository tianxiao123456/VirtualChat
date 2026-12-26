import SwiftUI
import AppKit
import ImageIO
import CoreGraphics

struct StudioRGB:Codable,Equatable,Sendable {
    let r:Double,g:Double,b:Double
    init(_ r:Double,_ g:Double,_ b:Double){self.r=Self.clamp(r);self.g=Self.clamp(g);self.b=Self.clamp(b)}
    private static func clamp(_ v:Double)->Double{v.isFinite ? min(1,max(0,v)):0}
    init?(hex:String){
        let text=hex.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:"#",with:"")
        guard text.count==6,text.allSatisfy({$0.isASCII && $0.isHexDigit}),let n=UInt32(text,radix:16) else{return nil}
        self.init(Double((n>>16)&255)/255,Double((n>>8)&255)/255,Double(n&255)/255)
    }
    var hex:String{String(format:"#%02X%02X%02X",Int((r*255).rounded()),Int((g*255).rounded()),Int((b*255).rounded()))}
    var color:Color{Color(.sRGB,red:r,green:g,blue:b,opacity:1)}
    var hsv:(h:Double,s:Double,v:Double){
        let mx=max(r,g,b),mn=min(r,g,b),d=mx-mn
        guard d>0.000001 else{return (0,0,mx)}
        let raw:Double=mx==r ? (g-b)/d:(mx==g ? (b-r)/d+2:(r-g)/d+4)
        return ((raw/6+1).truncatingRemainder(dividingBy:1),mx>0 ? d/mx:0,mx)
    }
    static func hsv(_ h:Double,_ s:Double,_ v:Double)->Self{
        let hue=(h.isFinite ? (h.truncatingRemainder(dividingBy:1)+1).truncatingRemainder(dividingBy:1):0)*6
        let sat=clamp(s),val=clamp(v),i=Int(hue),f=hue-Double(i),p=val*(1-sat),q=val*(1-sat*f),t=val*(1-sat*(1-f))
        switch i{case 0:return .init(val,t,p);case 1:return .init(q,val,p);case 2:return .init(p,val,t);case 3:return .init(p,q,val);case 4:return .init(t,p,val);default:return .init(val,p,q)}
    }
    func mixed(with other:Self,amount:Double)->Self{
        let a=Self.clamp(amount);return .init(r*(1-a)+other.r*a,g*(1-a)+other.g*a,b*(1-a)+other.b*a)
    }
    var luminance:Double{
        func linear(_ x:Double)->Double{x<=0.04045 ? x/12.92:pow((x+0.055)/1.055,2.4)}
        return 0.2126*linear(r)+0.7152*linear(g)+0.0722*linear(b)
    }
    func contrast(against other:Self)->Double{(max(luminance,other.luminance)+0.05)/(min(luminance,other.luminance)+0.05)}
    func readable(dark:Bool)->Self{
        let bg=dark ? Self(0.14,0.14,0.15):Self(0.97,0.97,0.98)
        let pole=dark ? Self(1,1,1):Self(0,0,0)
        if contrast(against:bg)>=4.5{return self}
        for step in 1...100{
            let value=mixed(with:pole,amount:Double(step)/100)
            if value.contrast(against:bg)>=4.5{return value}
        }
        return pole
    }
}
struct StudioTonePreference:Codable,Equatable,Sendable {
    static let key="studio.interfaceTone.v1"
    static let original=StudioRGB(0.25,0.47,0.32)
    var manualHex=original.hex
    var autoMatch=false
    var matchedHex:String?
    // nil is a legacy 2.5.0 record; infer only a genuinely selected color.
    var customEnabled:Bool?=false
    var manualChosen:Bool?=false
    var isCustom:Bool {customEnabled ?? (autoMatch || manualHex.uppercased() != Self.original.hex)}
    static func load(_ data:Data)->Self{
        guard let value=try? JSONDecoder().decode(Self.self,from:data),StudioRGB(hex:value.manualHex) != nil,
              value.matchedHex==nil || StudioRGB(hex:value.matchedHex!) != nil else{return .init()}
        return value
    }
    var rgb:StudioRGB{StudioRGB(hex:autoMatch ? matchedHex ?? manualHex:manualHex) ?? Self.original}
    func accent(_ scheme:ColorScheme)->Color{isCustom ? rgb.readable(dark:scheme == .dark).color:StudioTheme.accent(scheme)}
    func glyph(_ scheme:ColorScheme)->Color{
        let current=rgb.readable(dark:scheme == .dark)
        return current.contrast(against:.init(1,1,1))>=4.5 ? .white:.black
    }
    enum Surface {case sidebar,card,composer,bubble,settings}
    func surface(_ scheme:ColorScheme,_ kind:Surface)->Color{
        if !isCustom {
            switch kind{case .sidebar,.settings:return .clear;case .card,.composer,.bubble:return Color(nsColor:.controlBackgroundColor)}
        }
        let dark=scheme == .dark
        let base:StudioRGB
        let amount:Double
        switch kind{
        case .sidebar:base=dark ? .init(0.15,0.15,0.16):.init(0.967,0.967,0.972);amount=dark ? 0.10:0.055
        case .card:base=dark ? .init(0.19,0.19,0.20):.init(0.985,0.985,0.989);amount=dark ? 0.095:0.046
        case .composer:base=dark ? .init(0.19,0.19,0.20):.init(0.98,0.98,0.986);amount=dark ? 0.11:0.06
        case .bubble:base=dark ? .init(0.18,0.18,0.19):.init(0.995,0.995,0.997);amount=dark ? 0.12:0.055
        case .settings:base=dark ? .init(0.12,0.12,0.13):.init(0.99,0.99,0.993);amount=0.035
        }
        return base.mixed(with:rgb.readable(dark:dark),amount:amount).color
    }
    mutating func setManual(_ value:StudioRGB){manualHex=value.hex;manualChosen=true;customEnabled=true;autoMatch=false;matchedHex=nil}
    mutating func restoreApple(){customEnabled=false;autoMatch=false;matchedHex=nil}
    mutating func setAuto(_ on:Bool,background:BackgroundPref){
        autoMatch=on
        if on{match(background)}
        else{matchedHex=nil;customEnabled=manualChosen ?? (manualHex.uppercased() != Self.original.hex)}
    }
    mutating func match(_ background:BackgroundPref){
        guard autoMatch else{return}
        customEnabled=true
        matchedHex=BackgroundStore.url(background).flatMap(StudioToneMatcher.extract)?.hex
    }
}
private struct StudioToneKey:EnvironmentKey{static let defaultValue=StudioTonePreference()}
extension EnvironmentValues {var studioTone:StudioTonePreference{get{self[StudioToneKey.self]}set{self[StudioToneKey.self]=newValue}}}

enum StudioToneMatcher {
    /// Downsample and weight actual chromatic pixels; transparent canvas,
    /// whites, very dark outlines, and tiny noisy colors are de-emphasized.
    static func extract(_ url:URL)->StudioRGB?{
        guard url.isFileURL,let source=CGImageSourceCreateWithURL(url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
              let image=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:80] as CFDictionary) else{return nil}
        let w=image.width,h=image.height;guard w>0,h>0,w<=80,h<=80 else{return nil}
        var data=[UInt8](repeating:0,count:w*h*4)
        let ok=data.withUnsafeMutableBytes{ptr->Bool in
            guard let ctx=CGContext(data:ptr.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue|CGBitmapInfo.byteOrder32Big.rawValue) else{return false}
            ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h));return true
        }
        guard ok else{return nil}
        return dominant(data)
    }
    static func dominant(_ rgba:[UInt8])->StudioRGB?{
        guard rgba.count>=4 else{return nil}
        let bins=24
        var weights=[Double](repeating:0,count:bins),samples=[(rgb:StudioRGB,bin:Int,weight:Double)]()
        var neutral=0.0,neutralSum=0.0
        for i in stride(from:0,to:rgba.count-3,by:4){
            let alpha=Double(rgba[i+3])/255;guard alpha>0.20 else{continue}
            let rgb=StudioRGB(Double(rgba[i])/255/alpha,Double(rgba[i+1])/255/alpha,Double(rgba[i+2])/255/alpha)
            let hsv=rgb.hsv
            neutral+=alpha;neutralSum+=hsv.v*alpha
            guard hsv.s>=0.14,hsv.v>=0.18 else{continue}
            let weight=alpha*pow(hsv.s,1.1)*(0.5+0.5*hsv.v)
            let bin=min(bins-1,Int(hsv.h*Double(bins)));weights[bin]+=weight;samples.append((rgb,bin,weight))
        }
        guard neutral>0 else{return nil}
        guard let best=(0..<bins).max(by:{idx,j in
            let a=weights[(idx+bins-1)%bins]+weights[idx]+weights[(idx+1)%bins]
            let b=weights[(j+bins-1)%bins]+weights[j]+weights[(j+1)%bins]
            return a<b
        }),weights.reduce(0,+)>neutral*0.018 else{
            let v=min(0.62,max(0.25,neutralSum/neutral*0.68));return StudioRGB(v,v,v)
        }
        let selected=samples.filter{$0.bin==best || $0.bin==(best+1)%bins || $0.bin==(best+bins-1)%bins}
        let total=selected.reduce(0){$0+$1.weight};guard total>0 else{return nil}
        let average=StudioRGB(selected.reduce(0){$0+$1.rgb.r*$1.weight}/total,selected.reduce(0){$0+$1.rgb.g*$1.weight}/total,selected.reduce(0){$0+$1.rgb.b*$1.weight}/total)
        let hsv=average.hsv
        return StudioRGB.hsv(hsv.h,min(0.70,max(0.22,hsv.s)),min(0.78,max(0.43,hsv.v)))
    }
}

struct StudioToneSettingsView:View{
    @Binding var preference:StudioTonePreference
    let background:BackgroundPref
    @Environment(\.colorScheme) private var scheme
    @State private var picker=false
    var body:some View{
        Section("界面色调"){
            HStack{
                Label("界面风格",systemImage:"paintbrush")
                Spacer();Text(preference.isCustom ? "自定义色调":"苹果默认").foregroundStyle(.secondary)
                if preference.isCustom{Button("恢复苹果风"){preference.restoreApple()}.buttonStyle(.bordered)}
            }
            Toggle("根据背景图片自动匹配",isOn:Binding(get:{preference.autoMatch},set:{on in preference.setAuto(on,background:background)}))
            HStack{
                Text("主色调")
                Spacer()
                Button{picker.toggle()}label:{HStack(spacing:8){RoundedRectangle(cornerRadius:6).fill(preference.rgb.color).frame(width:30,height:22).overlay(RoundedRectangle(cornerRadius:6).strokeBorder(.primary.opacity(0.14)));Text(preference.isCustom ? preference.rgb.hex:"苹果默认").font(.caption.monospacedDigit());Image(systemName:"chevron.down").font(.caption2)}}.buttonStyle(StudioQuietButtonStyle())
                    .accessibilityLabel("打开色盘").popover(isPresented:$picker,arrowEdge:.bottom){StudioTonePicker(preference:$preference)}
            }
            HStack(spacing:8){
                Capsule().fill(preference.accent(.light)).frame(width:40,height:17)
                Text("白天").font(.caption).foregroundStyle(.secondary)
                Capsule().fill(preference.accent(.dark)).frame(width:40,height:17)
                Text("夜间").font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            Text("默认使用苹果风格。主动选色或开启自动匹配后才染色；实时预览，保存后生效。背景图保持原样。").font(.caption).foregroundStyle(.secondary)
        }
    }
}
private struct StudioTonePicker:View{
    @Binding var preference:StudioTonePreference
    @State private var h=0.0
    @State private var s=0.5
    @State private var v=0.6
    @State private var hex=""
    @State private var invalid=false
    @Environment(\.dismiss) private var dismiss
    private var color:StudioRGB{.hsv(h,s,v)}
    private func sync(){let hsv=preference.rgb.hsv;h=hsv.h;s=hsv.s;v=hsv.v;hex=preference.rgb.hex}
    private func apply(){preference.setManual(color);hex=color.hex;invalid=false}
    private func applyHex(){guard let rgb=StudioRGB(hex:hex) else{invalid=true;return};preference.setManual(rgb);sync();invalid=false}
    var body:some View{
        VStack(alignment:.leading,spacing:12){
            HStack{Text("选择主色调").font(.headline);Spacer();Button("完成"){if hex.uppercased() != preference.rgb.hex{applyHex()};if !invalid{dismiss()}}.buttonStyle(.plain)}
            GeometryReader{geo in
                let size=min(geo.size.width,geo.size.height),center=CGPoint(x:geo.size.width/2,y:geo.size.height/2),radius=size/2
                ZStack{
                    Circle().fill(AngularGradient(colors:[.red,.yellow,.green,.cyan,.blue,Color(red:1,green:0,blue:1),.red],center:.center))
                        .frame(width:size,height:size)
                    Circle().fill(RadialGradient(colors:[.white,.white.opacity(0.7),.clear],center:.center,startRadius:0,endRadius:radius)).frame(width:size,height:size)
                    Circle().fill(color.color).overlay(Circle().strokeBorder(.white,lineWidth:2)).shadow(color:.black.opacity(0.25),radius:3).frame(width:16,height:16)
                        .position(x:center.x+cos(h*2*Double.pi)*radius*min(0.9,max(0.16,s)),y:center.y+sin(h*2*Double.pi)*radius*min(0.9,max(0.16,s)))
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
                .contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged{event in
                    let dx=event.location.x-center.x,dy=event.location.y-center.y
                    let angle=atan2(dy,dx);h=(angle/(2*Double.pi)+1).truncatingRemainder(dividingBy:1)
                    s=min(1,max(0,sqrt(dx*dx+dy*dy)/max(1,radius)));apply()
                }).accessibilityLabel("色相盘")
            }.frame(height:166)
            HStack{Text("色相").font(.caption).frame(width:43,alignment:.leading);Slider(value:Binding(get:{h},set:{h=$0;apply()}),in:0...1)}.accessibilityLabel("色相")
            HStack{Text("饱和度").font(.caption).frame(width:43,alignment:.leading);Slider(value:Binding(get:{s},set:{s=$0;apply()}),in:0...1)}.accessibilityLabel("饱和度")
            HStack{Text("明度").font(.caption).frame(width:43,alignment:.leading);Slider(value:Binding(get:{v},set:{v=$0;apply()}),in:0...1)}.accessibilityLabel("明度")
            HStack{RoundedRectangle(cornerRadius:8).fill(color.color).frame(width:34,height:25);Text("HEX").font(.caption);TextField("#RRGGBB",text:$hex).textFieldStyle(.roundedBorder).onSubmit{applyHex()};Button("应用"){applyHex()}.buttonStyle(.bordered)}
            if invalid{Text("请输入 6 位十六进制颜色。").font(.caption).foregroundStyle(.red)}
            HStack(spacing:8){ForEach(["#407852","#4076B4","#7B63A7","#BD6575","#B47940","#5D8588"],id:\.self){value in
                Button{if let rgb=StudioRGB(hex:value){preference.setManual(rgb);sync()}}label:{Circle().fill(StudioRGB(hex:value)!.color).frame(width:21,height:21)}.buttonStyle(.plain).accessibilityLabel(value)
            }}
        }.padding(15).frame(width:272).onAppear{sync()}
    }
}
