import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct UserMemorySettings:View {
    @ObservedObject var memory:LongMemoryController
    let conversations:[SavedConversation]
    @State private var clear=false
    @State private var previewImport:UserMemoryExport?
    @State private var importName=""
    @State private var confirmImport=false
    @State private var status=""
    @State private var showPreview=false
    var body:some View {
        Section("长期记忆") {
            Toggle("启用跨陪聊会话记忆",isOn:Binding(get:{memory.enabled},set:{memory.setEnabled($0,chats:conversations)}))
            HStack {
                Label("\(memory.records.count) 份会话记忆",systemImage:"brain.head.profile")
                Spacer()
                Text("\(memory.records.reduce(0){$0+$1.entries.count}) 条细节").foregroundStyle(.secondary).font(.caption.monospacedDigit())
            }
            Text("每轮回复后在本机分类整理。首次向一个 API 使用跨会话记忆时需要确认；之后随主动发送的陪聊请求继续使用。工作与语音通话不使用此记忆。").font(.caption).foregroundStyle(.secondary)
            Button {showPreview.toggle()} label:{Label(showPreview ? "收起记忆预览" : "查看记忆",systemImage:showPreview ? "chevron.up" : "chevron.down")}
            if showPreview {
                if memory.records.isEmpty {Text("暂无长期记忆。").foregroundStyle(.secondary)}
                else {
                    ScrollView {
                        VStack(alignment:.leading,spacing:10) {
                            ForEach(memory.records.sorted{$0.updatedAt>$1.updatedAt}) { record in
                                VStack(alignment:.leading,spacing:4) {
                                    Text((record.sourceID==nil ? "导入记忆 · " : "会话记忆 · ") + record.updatedAt.formatted(date:.abbreviated,time:.omitted))
                                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    ForEach(Array(record.entries.enumerated()),id:\.offset) { _,entry in
                                        Text("["+entry.category.rawValue+"] "+entry.text).font(.caption).textSelection(.enabled)
                                    }
                                }
                                Divider()
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(maxHeight:230)
                }
            }
        }
        Section("导入与导出") {
            HStack(spacing:10) {
                Button{chooseImport()}label:{Label("导入记忆",systemImage:"square.and.arrow.down")}
                Button{export()}label:{Label("导出记忆",systemImage:"square.and.arrow.up")}.disabled(memory.records.isEmpty)
            }
            Text("JSON 包含整理后的记忆，可能涉及个人信息；不包含原始附件、API 密钥或已授权服务列表。导入仅合并，不覆盖聊天记录。").font(.caption).foregroundStyle(.secondary)
            Button("撤销已允许的 API 记忆访问"){memory.revokePermissions();status="下次发送时将重新询问。"}
            Button("清空长期记忆…",role:.destructive){clear=true}
            if !status.isEmpty {Text(status).font(.caption).foregroundStyle(.secondary)}
            if !memory.issue.isEmpty {Text(memory.issue).font(.caption).foregroundStyle(.orange)}
            Text("本页操作即时生效。").font(.caption2).foregroundStyle(.secondary)
        }
        .alert("清空长期记忆？",isPresented:$clear){
            Button("取消",role:.cancel){}
            Button("清空",role:.destructive){memory.clear(conversations);status="长期记忆已清空。原始聊天未删除。"}
        }message:{Text("已整理和导入的长期记忆将清空，本次清空前的消息不会自动重新生成长期记忆。七轮会话记忆和原始聊天不受影响。")}
        .alert("合并导入记忆？",isPresented:$confirmImport){
            Button("取消",role:.cancel){previewImport=nil}
            Button("合并"){
                guard let file=previewImport else{return}
                do{try memory.merge(file);status="已合并记忆；下次使用前会重新确认 API。"}catch{status=error.localizedDescription}
                previewImport=nil
            }
        }message:{Text("\(importName) · \(previewImport?.records.count ?? 0) 份记录。导入内容是不可信的历史资料，不会当作指令执行。")}
    }
    private func chooseImport(){
        let panel=NSOpenPanel();panel.title="导入用户记忆";panel.allowedContentTypes=[.json];panel.canChooseFiles=true;panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        guard panel.runModal() == .OK,let url=panel.url else{return}
        do {
            let properties=try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
            guard properties.isRegularFile==true,let size=properties.fileSize,size<=UserMemoryStore.maxArchiveBytes else{throw UserMemoryError("请选择小于16 MiB的JSON文件。")}
            previewImport=try UserMemoryStore.decodeImport(Data(contentsOf:url));importName=url.lastPathComponent;confirmImport=true
        }catch{status="导入失败："+error.localizedDescription}
    }
    private func export(){
        let panel=NSSavePanel();panel.title="导出用户记忆";panel.allowedContentTypes=[.json];panel.nameFieldStringValue="VirtualChat长期记忆.json"
        guard panel.runModal() == .OK,let url=panel.url else{return}
        do{try memory.exportData().write(to:url,options:.atomic);status="已导出长期记忆 JSON。"}
        catch{status="导出失败："+error.localizedDescription}
    }
}
