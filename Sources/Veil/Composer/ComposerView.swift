import SwiftUI
import VeilCore

@MainActor
final class ComposerModel: ObservableObject {
    @Published var text = ""
    /// The key to encrypt with, by key ID. Remembered between messages.
    @Published var selectedKeyID: String? {
        didSet { if let selectedKeyID { UserDefaults.standard.set(selectedKeyID, forKey: Shared.lastKeyKey) } }
    }
    @Published var error: String?
    @Published var isSending = false

    var byteCount: Int { text.utf8.count }
}

struct ComposerView: View {
    @ObservedObject var model: ComposerModel
    @ObservedObject var store: KeyStore
    var onSend: () -> Void
    var onCancel: () -> Void

    private var selected: NamedKey? {
        store.keys.first { $0.keyID == model.selectedKeyID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill").foregroundStyle(.green)
                Text("Secure message").font(.headline)
                Spacer()
                if store.keys.isEmpty {
                    Text("No keys yet. In Terminal run: veil join")
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Key", selection: $model.selectedKeyID) {
                        ForEach(store.keys) { entry in
                            Text("🔑 \(entry.name)").tag(Optional(entry.keyID))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 240)
                    .help("Only people who have this key can read the message")
                }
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
