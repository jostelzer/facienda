#if DEBUG
import SwiftUI

struct AntigravityLabView: View {
    @State private var lab = AntigravityLabModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Antigravity Lab").font(.system(size: 24, weight: .medium, design: .serif))
                    Text("Antigravity experiment").font(.subheadline).foregroundStyle(Palette.muted)
                }
                Spacer()
                Text(lab.status).font(.caption).foregroundStyle(Palette.muted)
                if lab.running {
                    Button("Stop") { Task { await lab.stop() } }
                        .buttonStyle(QuietButton()).accessibilityLabel("Stop").disabled(lab.stopping)
                } else if lab.canCompose {
                    Button("Disconnect") { Task { await lab.disconnect() } }.buttonStyle(QuietButton()).accessibilityLabel("Disconnect")
                } else {
                    Button(lab.connecting ? "Connecting…" : "Connect") { Task { await lab.connect() } }
                        .buttonStyle(QuietButton(prominent: true)).accessibilityLabel("Connect").disabled(!lab.canConnect)
                }
            }
            if let taskLine = lab.taskLine {
                Label(taskLine, systemImage: "checkmark.circle").font(.callout)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(lab.messages) { message in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(message.fromUser ? "You" : "Antigravity").font(.caption.weight(.medium))
                                .foregroundStyle(Palette.muted)
                            Text(verbatim: message.text).textSelection(.enabled)
                        }
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .defaultScrollAnchor(.bottom)
            .frame(maxHeight: .infinity)
            if let permission = lab.permissions.first {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Permission requested", systemImage: "hand.raised")
                    ScrollView {
                        Text(verbatim: permission.details).font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 120)
                    HStack {
                        Spacer()
                        Button("Deny") { Task { await lab.decide(permission, allow: false) } }
                            .buttonStyle(QuietButton()).accessibilityLabel("Deny")
                        if permission.allowOnce != nil {
                            Button("Allow once") { Task { await lab.decide(permission, allow: true) } }
                                .buttonStyle(QuietButton()).accessibilityLabel("Allow once")
                        }
                    }
                }
                .padding(12)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
            }
            if let error = lab.error { Text(verbatim: error).font(.caption).foregroundStyle(Palette.muted).textSelection(.enabled) }
            HStack(alignment: .bottom) {
                TextField("Message Antigravity", text: $lab.draft, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.plain).padding(10)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
                    .disabled(!lab.canCompose)
                Button("Send") { Task { await lab.send() } }.buttonStyle(QuietButton(prominent: true))
                    .accessibilityLabel("Send")
                    .disabled(!lab.canCompose || lab.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(minWidth: 560, minHeight: 460)
        .background(Palette.paper)
        .task { await lab.listen() }
        .onDisappear { Task { await lab.disconnect() } }
    }
}
#endif
