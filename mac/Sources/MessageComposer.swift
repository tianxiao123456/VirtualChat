import SwiftUI

/// The same editing surface in both modes. Session-specific actions stay with the caller.
struct MessageComposer: View {
    let placeholder: LocalizedStringKey
    let inputLabel: LocalizedStringKey
    let sendLabel: String
    @Binding var draft: String
    @Binding var attachments: [ChatAttachment]
    @FocusState.Binding var focused: Bool
    let destination: String
    let disabled: Bool
    let audioBusy: Bool
    let snapshot: ContextPreviewSnapshot
    let modelSelector: ModelControlView
    let shortcuts: StudioShortcutPreferences
    let onText: (String) -> Void
    let onSend: () -> Void
    let onMemory: () -> Void
    @Environment(\.colorScheme) private var scheme

    private var canSend: Bool {
        !disabled && (!attachments.isEmpty || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !attachments.isEmpty {
                AttachmentStrip(attachments: $attachments, disabled: disabled, destination: destination)
                    .padding(.horizontal, 6)
            }
            TextField(placeholder, text: $draft, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...6)
                .focused($focused).disabled(disabled)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .topLeading)
                .padding(.horizontal, 7)
                .accessibilityLabel(Text(inputLabel))
            HStack(spacing: 4) {
                AttachmentControls(attachments: $attachments, disabled: disabled)
                MemoryButton(action: onMemory).disabled(disabled)
                ContextPreviewButton(snapshot: snapshot)
                Spacer(minLength: 0)
                modelSelector.disabled(disabled)
                VoiceInputButton(disabled: disabled || audioBusy, onText: onText)
                Button(action: onSend) {
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(scheme == .dark ? Color.black : .white)
                        .frame(width: 32, height: 32)
                        .background(Color.primary.opacity(canSend ? 1 : 0.24), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain).keyboardShortcut(shortcuts.keyboard(.send))
                .disabled(!canSend).accessibilityLabel(sendLabel).studioTip(shortcuts.hint(sendLabel, .send))
            }
        }
        .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 10)
        .modifier(StudioFloatingSurface())
        .attachmentDropTarget(attachments: $attachments, disabled: disabled)
    }
}

private struct MemoryButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "brain.head.profile").font(.system(size: 15))
                .frame(width: 30, height: 30).contentShape(Circle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .accessibilityLabel("管理记忆").studioTip("管理陪聊长期记忆")
    }
}
