import Foundation
import SwiftUI

/// Counts only. Deliberately does not retain source text, whether it is visible
/// text, hidden prompt, memory, attachment content, or a tool response.
struct ContextTextMeasure: Equatable, Sendable {
    let characters:Int
    let utf8Bytes:Int
    let estimatedTokens:Int
    static let zero=Self("")
    init(_ text:String) {
        characters=text.count
        utf8Bytes=text.utf8.count
        // Explicitly a rough language-sensitive heuristic, not a tokenizer:
        // ASCII ~4 bytes/token, other UTF-8 ~3 bytes/token. Round up per item.
        let ascii=text.utf8.reduce(into:0){if $1<128{$0+=1}}
        let nonASCII=utf8Bytes-ascii
        estimatedTokens=(ascii+3)/4+(nonASCII+2)/3
    }
    private init(characters:Int,utf8Bytes:Int,estimatedTokens:Int){
        self.characters=characters;self.utf8Bytes=utf8Bytes;self.estimatedTokens=estimatedTokens
    }
    static func + (lhs:Self,rhs:Self)->Self{
        .init(characters:lhs.characters+rhs.characters,utf8Bytes:lhs.utf8Bytes+rhs.utf8Bytes,estimatedTokens:lhs.estimatedTokens+rhs.estimatedTokens)
    }
}
struct ContextVisibleRow:Identifiable,Equatable,Sendable {
    let id:UUID
    let role:Role
    let length:ContextTextMeasure
    let attachmentCount:Int
    enum Role:String,Sendable{case user,assistant}
}

/// Snapshot describes the input set selected by the caller for the next
/// actual API request. It never stores raw text or attachment names.
/// Work callers MUST supply visibleIDs; all other request messages count as
/// tool traffic and do not receive per-message preview rows.
struct ContextPreviewSnapshot:Equatable,Sendable {
    let dialogue:ContextTextMeasure
    let attachmentText:ContextTextMeasure
    let imageBytes:Int
    let attachmentCount:Int
    let imageCount:Int
    let tools:ContextTextMeasure
    let toolMessageCount:Int
    let applicationPrompt:ContextTextMeasure?
    let conversationMemory:ContextTextMeasure?
    let longTermMemory:ContextTextMeasure?
    let visibleMessageCount:Int
    let visibleRows:[ContextVisibleRow]
    let note:String
    static let rowLimit=100
    var total:ContextTextMeasure {
        dialogue+attachmentText+tools+(applicationPrompt ?? .zero)+(conversationMemory ?? .zero)+(longTermMemory ?? .zero)
    }
    var omittedRows:Int{max(0,visibleMessageCount-visibleRows.count)}
    static func make(messages:[ChatMessage],visibleIDs:Set<UUID>?=nil,
                     applicationPrompt:ContextTextMeasure?=nil,conversationMemory:ContextTextMeasure?=nil,
                     longTermMemory:ContextTextMeasure?=nil,note:String="")->Self {
        var dialogue=ContextTextMeasure.zero,attachmentText=ContextTextMeasure.zero,tools=ContextTextMeasure.zero
        var imageBytes=0,attachmentCount=0,imageCount=0,toolMessageCount=0,visibleMessageCount=0
        var rows:[ContextVisibleRow]=[]
        // Mirrors ChatAPI.reply's eligible-message filter, excluding system
        // records and empty text-only turns from the requested payload count.
        for message in messages {
            guard let role=ContextVisibleRow.Role(rawValue:message.role),
                  !message.content.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || !message.attachments.isEmpty else{continue}
            let len=ContextTextMeasure(message.requestText)
            if visibleIDs?.contains(message.id) ?? true {
                dialogue=dialogue+len;visibleMessageCount+=1
                rows.append(.init(id:message.id,role:role,length:len,attachmentCount:message.attachments.count))
                if rows.count>rowLimit {rows.removeFirst()}
            }else{
                tools=tools+len;toolMessageCount+=1
            }
            for attachment in message.attachments {
                attachmentCount+=1
                if let text=attachment.text{attachmentText=attachmentText+ContextTextMeasure(text)}
                if let image=attachment.imageData{imageBytes+=image.count;imageCount+=1}
            }
        }
        // Note must be fixed explanatory UI copy from caller, never request text.
        return .init(dialogue:dialogue,attachmentText:attachmentText,imageBytes:imageBytes,
                     attachmentCount:attachmentCount,imageCount:imageCount,tools:tools,
                     toolMessageCount:toolMessageCount,applicationPrompt:applicationPrompt,
                     conversationMemory:conversationMemory,longTermMemory:longTermMemory,
                     visibleMessageCount:visibleMessageCount,visibleRows:rows,note:String(note.prefix(160)))
    }
}

/// Ring fill uses a clearly labeled, adjustable local visualization scale.
/// It is not an advertised model capacity or a provider token counter.
enum ContextRingScale {
    static let choices=[8_192,32_768,65_536,131_072,200_000,262_144,1_048_576]
    static let defaultValue=32_768
    static func normalized(_ value:Int)->Int{choices.contains(value) ? value:defaultValue}
    static func fraction(tokens:Int,reference:Int)->Double{
        min(1,max(0,Double(tokens)/Double(normalized(reference))))
    }
}

/// Compact Apple-style input-bar ring; the popover is local inspection only.
struct ContextPreviewButton:View {
    let snapshot:ContextPreviewSnapshot
    @State private var open=false
    @AppStorage("studio.contextRingReferenceTokens") private var reference=ContextRingScale.defaultValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var fraction:Double{ContextRingScale.fraction(tokens:snapshot.total.estimatedTokens,reference:reference)}
    var body:some View {
        Button {open.toggle()}label:{
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.24),lineWidth:2.5)
                Circle().trim(from:0,to:fraction)
                    .stroke(Color.accentColor,style:StrokeStyle(lineWidth:2.5,lineCap:.round))
                    .rotationEffect(.degrees(-90))
                    .opacity(fraction == 0 ? 0:1)
                    .animation(reduceMotion ? nil:.easeInOut(duration:0.24),value:fraction)
            }
            .frame(width:14,height:14)
            .frame(width:28,height:30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("上下文预览 · 参考刻度")
        .accessibilityLabel("上下文预览")
        .accessibilityValue(Text("≈"+snapshot.total.estimatedTokens.formatted()+" / "+ContextRingScale.normalized(reference).formatted()+" token"))
        .popover(isPresented:$open,arrowEdge:.bottom) {
            ContextPreviewPanel(snapshot:snapshot,reference:$reference)
        }
    }
}

struct ContextPreviewPanel:View {
    let snapshot:ContextPreviewSnapshot
    @Binding var reference:Int
    private var total:ContextTextMeasure{snapshot.total}
    var body:some View {
        VStack(alignment:.leading,spacing:14){
            HStack{
                Image(systemName:"circle.dotted.circle").font(.title2).foregroundStyle(.tint)
                Text("上下文预览").font(.title3.weight(.semibold))
                Spacer()
                Text("本地估算").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
            HStack(spacing:10){
                metric("估算 token","≈"+total.estimatedTokens.formatted())
                metric("文本字符",total.characters.formatted())
                metric("文本 UTF-8",byteCount(total.utf8Bytes))
            }
            HStack {
                Text("环形进度参考刻度").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("环形进度参考刻度",selection:Binding(get:{ContextRingScale.normalized(reference)},set:{reference=$0})) {
                    ForEach(ContextRingScale.choices,id:\.self){value in Text(value.formatted()+" token").tag(value)}
                }.labelsHidden().controlSize(.small).frame(width:130)
            }
            Text("参考刻度只用于环形显示，不代表模型实际上下文上限。")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if snapshot.applicationPrompt==nil{
                Label("本轮提示词尚未生成，以上是已知文本的合计。",systemImage:"info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal:false,vertical:true)
            }
            VStack(alignment:.leading,spacing:7) {
                Text("构成").font(.subheadline.weight(.semibold))
                row("已选对话",snapshot.dialogue,detail:"\(snapshot.visibleMessageCount) 条")
                row("附件提取文本",snapshot.attachmentText,detail:"\(snapshot.attachmentCount) 个附件")
                if snapshot.imageCount>0 {
                    HStack{
                        Text("图片").font(.subheadline)
                        Spacer()
                        Text("\(snapshot.imageCount) 张 · "+byteCount(snapshot.imageBytes)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                row("会话压缩记忆",snapshot.conversationMemory)
                row("长期记忆",snapshot.longTermMemory)
                row("工作工具上下文",snapshot.tools,detail:"\(snapshot.toolMessageCount) 条")
                row("应用提示词",snapshot.applicationPrompt,missing:"待构建")
            }.padding(12).background(.quaternary,in:RoundedRectangle(cornerRadius:12))
            DisclosureGroup("可见消息 · \(snapshot.visibleMessageCount) 条"){
                if snapshot.visibleRows.isEmpty {
                    Text("暂无已选消息").font(.caption).foregroundStyle(.secondary).padding(.top,6)
                } else {
                    if snapshot.omittedRows>0{
                        Text("仅展示最近 \(ContextPreviewSnapshot.rowLimit) 条长度；另 \(snapshot.omittedRows) 条仍计入合计。")
                            .font(.caption).foregroundStyle(.secondary).padding(.vertical,4)
                    }
                    ScrollView {
                        LazyVStack(spacing:6){
                            ForEach(Array(snapshot.visibleRows.enumerated()),id:\.offset){index,message in
                                HStack{
                                    Image(systemName:message.role == .user ? "person.crop.circle" : "sparkles")
                                    Text(LocalizedStringKey(message.role == .user ? "用户" : "助手"))
                                    Spacer()
                                    if message.attachmentCount>0{Label("\(message.attachmentCount)",systemImage:"paperclip")}
                                    Text("\(message.length.characters.formatted()) 字符")
                                    Text("≈"+message.length.estimatedTokens.formatted())
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.frame(maxHeight:150).padding(.top,6)
                }
            }.font(.subheadline)
            Divider()
            Text("按实际选中的消息与已知附加文本估算；未计图片 token、协议封装和模型特定分词差异。模型上下文窗口未获确认，因此不显示占用百分比。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            if !snapshot.note.isEmpty{
                Text(LocalizedStringKey(snapshot.note)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Label("隐私保护：仅计长度，不回显消息正文、记忆、提示词、工具结果或密钥。",systemImage:"lock.shield")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }.padding(18).frame(width:390)
    }
    private func metric(_ title:String,_ value:String)->some View{
        VStack(alignment:.leading,spacing:5){
            Text(LocalizedStringKey(title)).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.title3,design:.rounded,weight:.semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth:.infinity,alignment:.leading).padding(10)
            .background(.quaternary,in:RoundedRectangle(cornerRadius:12))
    }
    private func row(_ name:String,_ value:ContextTextMeasure?,detail:String?=nil,missing:String="未计入")->some View{
        HStack(spacing:6){
            Text(LocalizedStringKey(name)).font(.subheadline)
            if let detail {Text(detail).font(.caption2).foregroundStyle(.secondary)}
            Spacer(minLength:4)
            if let value {
                Text("≈"+value.estimatedTokens.formatted()).font(.caption.weight(.medium)).monospacedDigit()
                Text(byteCount(value.utf8Bytes)).font(.caption2).foregroundStyle(.secondary).monospacedDigit()
            }else{Text(LocalizedStringKey(missing)).font(.caption).foregroundStyle(.secondary)}
        }.accessibilityElement(children:.combine)
    }
    private func byteCount(_ count:Int)->String{
        if count<1024{return count.formatted()+" B"}
        return ByteCountFormatter.string(fromByteCount:Int64(count),countStyle:.file)
    }
}
