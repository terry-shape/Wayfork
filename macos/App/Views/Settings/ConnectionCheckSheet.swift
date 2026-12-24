import AppKit
import SwiftUI
import WayforkCore

struct ConnectionCheckSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selection: UUID?
    @State private var revision = 0
    @State private var report: ConnectionReport?
    @State private var copied = false

    var body: some View {
        let tunnels = model.store.tunnels.filter(\.isEnabled)
        let selected = selection ?? model.effectiveDefaultTunnel?.id ?? tunnels.first?.id
        VStack(alignment: .leading, spacing: 14) {
            Text("Connection check").font(.title2.bold())
            Text(
                "Checks cp.cloudflare.com under current rules and compares the selected tunnel. Node DNS uses the first endpoint."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !tunnels.isEmpty {
                Picker(
                    "Tunnel",
                    selection: Binding<UUID?>(
                        get: { selected },
                        set: {
                            selection = $0
                            revision += 1
                        })
                ) {
                    ForEach(tunnels) { tunnel in
                        Text(tunnel.name).tag(Optional(tunnel.id))
                    }
                }
                .disabled(report == nil)
            }
            if let report {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(report.rows.indices, id: \.self) { index in
                            line(report.rows[index])
                        }
                        Divider()
                        Text(report.advice).fontWeight(.medium)
                        Text("The copied summary omits names, addresses and raw logs.")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                ProgressView("Checking DNS, TCP, TLS and tunnel reachability…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Button(copied ? "Copied" : "Copy summary") {
                    guard let report else { return }
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(report.plainText, forType: .string)
                }.disabled(report == nil)
                Spacer()
                Button("Run again") { revision += 1 }.disabled(report == nil)
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 550, height: 510)
        .task(id: revision) {
            report = nil
            copied = false
            selection = selected
            let result = await model.checkConnection(tunnelID: selected)
            if !Task.isCancelled { report = result }
        }
    }

    private func line(_ row: ConnectionCheckRow) -> some View {
        let icon: (String, Color) =
            switch row.state {
            case .passed: ("checkmark.circle.fill", .green)
            case .failed: ("xmark.circle.fill", .red)
            case .warning: ("exclamationmark.triangle.fill", .orange)
            case .skipped: ("minus.circle", .secondary)
            }
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon.0).foregroundStyle(icon.1)
                .accessibilityLabel(Text(row.state.rawValue))
            Text(row.title).fontWeight(.medium).frame(width: 86, alignment: .leading)
            Text(row.message).fixedSize(horizontal: false, vertical: true)
        }
    }
}
