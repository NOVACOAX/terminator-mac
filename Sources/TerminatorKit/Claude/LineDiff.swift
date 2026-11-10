import Foundation

/// A minimal line diff for showing "before / after" of a text file.
public enum LineDiff {
    public struct Line: Equatable, Sendable {
        public enum Kind: Sendable { case same, added, removed }
        public var kind: Kind
        public var text: String
    }

    /// Longest-common-subsequence diff over lines. Files here are small (a settings.json).
    public static func diff(_ before: String, _ after: String) -> [Line] {
        let a = before.components(separatedBy: "\n"), b = after.components(separatedBy: "\n")
        var lcs = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                lcs[i][j] = a[i] == b[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        var out: [Line] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] {
                out.append(Line(kind: .same, text: a[i])); i += 1; j += 1
            } else if j < b.count, i == a.count || lcs[i][j + 1] >= lcs[i + 1][j] {
                out.append(Line(kind: .added, text: b[j])); j += 1
            } else {
                out.append(Line(kind: .removed, text: a[i])); i += 1
            }
        }
        return out
    }

    /// Drops runs of unchanged lines further than `context` lines from any change.
    /// `nil` marks where lines were skipped.
    public static func collapsed(_ lines: [Line], context: Int = 2) -> [Line?] {
        var keep = [Bool](repeating: false, count: lines.count)
        for (i, line) in lines.enumerated() where line.kind != .same {
            for k in max(0, i - context)...min(lines.count - 1, i + context) { keep[k] = true }
        }
        var out: [Line?] = []
        var skipping = false
        for (i, line) in lines.enumerated() {
            if keep[i] { out.append(line); skipping = false }
            else if !skipping { out.append(nil); skipping = true }
        }
        return out
    }
}
