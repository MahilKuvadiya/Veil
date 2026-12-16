import SwiftUI
import VeilCore

@MainActor
final class ComposerModel: ObservableObject {
    @Published var text = ""
    @Published var selectedChannelID: UUID?
    @Published var error: String?
    @Published var isSending = false
    /// The channel Slack is showing, when it differs from the selected one.
    @Published var slackLocation: SlackLocation?

    var byteCount: Int { text.utf8.count }
}

struct ComposerView: View {
    @ObservedObject var model: ComposerModel
    @ObservedObject var store: ChannelStore
    var onSend: () -> Void
    var onCancel: () -> Void

    private var selected: ChannelConfig? {
        store.channels.first { $0.id == model.selectedChannelID }
    }

    private var mismatchWarning: String? {
        guard let location = model.slackLocation, let selected, !selected.matches(location) else { return nil }
        return "Slack is showing \(location.channel), not #\(selected.channel). The message will be posted to \(location.channel), encrypted with the #\(selected.channel) key."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill").foregroundStyle(.green)
                Text("Secure message").font(.headline)
                Spacer()
                if store.channels.isEmpty {
                    Text("No protected channels. In Terminal run: veil join")
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Channel", selection: $model.selectedChannelID) {
                        ForEach(store.channels) { channel in
                            Text(channel.displayName).tag(Optional(channel.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                }
            }

            if let warning = mismatchWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ComposerTextView(text: $model.text, onSubmit: onSend, onCancel: onCancel)
                .frame(minHeight: 64, maxHeight: 180)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))

            HStack {
                if let error = model.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Return to send · Shift-Return for a new line · Esc to close")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(model.byteCount)/\(Envelope.maxPlaintextBytes)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(model.byteCount > Envelope.maxPlaintextBytes ? Color.red : Color.secondary)
                Button(model.isSending ? "Sending…" : "Send", action: onSend)
                    .disabled(model.isSending || selected == nil
                              || model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .frame(width: 540)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }
}
