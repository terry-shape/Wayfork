import Foundation

/// Writes the same sanitised configuration files for every diagnostics export.
/// Callers supply the extra reports and log tails in the temporary directory.
public enum DiagnosticsArchive {
    public static func write(
        to destination: URL, storeJSON: Data, singBoxConfig: String?,
        options: SanitizerOptions, extras: (URL) throws -> Void
    ) throws {
        let fileManager = FileManager.default
        let staging = fileManager.temporaryDirectory.appendingPathComponent(
            "wayfork-diagnostics-\(UUID().uuidString)", isDirectory: true)
        let root = staging.appendingPathComponent("wayfork-diagnostics", isDirectory: true)
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }

        try extras(root)
        try DiagnosticsSanitizer.sanitizeJSON(storeJSON, options: options)
            .write(to: root.appendingPathComponent("store.json"))
        if let singBoxConfig {
            let config = try DiagnosticsSanitizer.sanitizeJSON(singBoxConfig, options: options)
            try Data(config.utf8).write(to: root.appendingPathComponent("sing-box.json"))
        }

        try? fileManager.removeItem(at: destination)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", root.path, destination.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
