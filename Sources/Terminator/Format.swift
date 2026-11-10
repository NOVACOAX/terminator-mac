import Foundation
import TerminatorKit

enum Format {
    static func bytes(_ value: UInt64) -> String {
        let mb = Double(value) / 1_048_576
        if mb < 1 { return "<1 MB" }
        if mb < 1000 { return mb < 10 ? String(format: "%.1f MB", mb) : String(format: "%.0f MB", mb) }
        return String(format: "%.1f GB", mb / 1024)
    }

    static func cpu(_ percent: Double) -> String {
        percent < 0.5 ? "0%" : String(format: "%.0f%%", percent)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(max(0, seconds))
        if s < 60 { return "\(s) sec" }
        if s < 3600 { return "\(s / 60) min" }
        if s < 86400 { return "\(s / 3600) h \(s % 3600 / 60) min" }
        return "\(s / 86400) d \(s % 86400 / 3600) h"
    }

    /// `/Users/me/Developer/foo` -> `~/Developer/foo`.
    static func path(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return "" }
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    static func folderName(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return "" }
        return path.split(separator: "/").last.map(String.init) ?? "/"
    }

    static func domain(_ url: String) -> String {
        guard let host = URL(string: url)?.host(), !host.isEmpty else {
            return url.split(separator: ":").first.map(String.init) ?? url
        }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Middle-truncates `text` to at most `limit` characters.
    static func middle(_ text: String, limit: Int = 80) -> String {
        guard text.count > limit, limit > 3 else { return text }
        let head = (limit - 1) / 2
        let tail = limit - 1 - head
        return text.prefix(head) + "…" + text.suffix(tail)
    }

    static func originName(_ origin: ClaudeOrigin) -> String {
        switch origin {
        case .desktop: "desktop"
        case .vscode: "VS Code"
        case .cli: "terminal"
        }
    }

    static func originName(_ origin: String?) -> String? {
        switch origin {
        case "desktop": "desktop"
        case "vscode": "VS Code"
        case "cli": "terminal"
        default: nil
        }
    }
}
