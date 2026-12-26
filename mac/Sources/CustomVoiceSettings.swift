import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct CustomVoiceSettings: View {
    @Binding var profile: CustomVoiceProfile
    var body: some View {
        Section("自定义声库") {
            Picker("推理格式",selection:Binding(get:{profile.isRVC ? "rvc":"gpt"},set:{profile.engine=$0})){
                Text("GPT-SoVITS v2").tag("gpt");Text("RVC").tag("rvc")
            }
            TextField("声库名称", text:$profile.name,prompt:Text("例如：我的声库"))
            if let source=profile.sourceURL,let url=VoiceDiscoveryRules.publicURL(source){Link("查看原始发布页",destination:url).font(.caption)}
            if profile.isRVC {
                fileRow("RVC 权重",path:Binding(get:{profile.rvcPath ?? ""},set:{profile.rvcPath=$0}),ext:"pth")
                Label("RVC 默认使用 macOS 系统 TTS 生成基础语音，再进行本机音色转换。",systemImage:"waveform").font(.caption).foregroundStyle(.secondary)
            }else{
            fileRow("GPT 权重", path:$profile.gptPath, ext:"ckpt")
            fileRow("SoVITS 权重",path:$profile.sovitsPath,ext:"pth")
            fileRow("参考音频",path:$profile.referencePath,ext:"wav")
            Picker("参考与生成语言",selection:$profile.language) {
                Text("中文").tag("zh"); Text("英语").tag("en"); Text("日语").tag("ja"); Text("韩语").tag("ko"); Text("粤语").tag("yue")
            }
            VStack(alignment:.leading,spacing:8) {
                Text("参考音频原文").font(.caption.weight(.semibold))
                TextEditor(text:$profile.transcript).font(.body).frame(minHeight:70).accessibilityLabel("参考音频原文")
            }
            Label("选择兼容的 GPT-SoVITS v2 权重与 3–10 秒干净 WAV 人声，填写准确台词；参考和生成语言须相同。仅使用自己授权且可信的模型。",systemImage:"info.circle")
                .foregroundStyle(.secondary).font(.caption)
            }
        }
    }
    private func fileRow(_ label: String, path: Binding<String>, ext: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(path.wrappedValue.isEmpty ? "未选择 ."+ext : URL(fileURLWithPath:path.wrappedValue).lastPathComponent)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                .help(path.wrappedValue)
            Button("选择…") {
                let panel=NSOpenPanel()
                panel.title="选择"+label
                panel.canChooseDirectories=false; panel.allowsMultipleSelection=false
                if let type=UTType(filenameExtension:ext) { panel.allowedContentTypes=[type] }
                if panel.runModal() == .OK, let file=panel.url { path.wrappedValue=file.path }
            }.accessibilityLabel("选择"+label)
        }
    }
}
