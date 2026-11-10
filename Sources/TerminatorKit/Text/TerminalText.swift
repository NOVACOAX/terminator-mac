import AppKit
import Foundation

/// Turns raw terminal output into display text.
///
/// Foreground colours use `AttributeScopes.AppKitAttributes` (`NSColor`), which SwiftUI's `Text`
/// understands too, so TerminatorKit stays free of SwiftUI. Bold maps to `inlinePresentationIntent`.
public enum TerminalText {
    /// Renders `s`: SGR 0/1/2/22/30–37/39/90–97 become attributes, `\r` rewrites the current line,
    /// `ESC[K` erases within the line, every other CSI/OSC/escape sequence is dropped, and only the
    /// last `maxLines` lines are kept.
    public static func render(_ s: String, maxLines: Int = 5000) -> AttributedString {
        var screen = Screen(maxLines: max(maxLines, 1))
        screen.feed(s)
        return screen.attributed()
    }

    /// Colour for ANSI index 0–7 (normal) and 8–15 (bright).
    public static func ansiColor(_ index: Int) -> NSColor {
        let table: [(CGFloat, CGFloat, CGFloat)] = [
            (0.00, 0.00, 0.00), (0.80, 0.19, 0.19), (0.15, 0.65, 0.25), (0.75, 0.60, 0.05),
            (0.20, 0.40, 0.85), (0.70, 0.30, 0.75), (0.10, 0.65, 0.70), (0.75, 0.75, 0.75),
            (0.45, 0.45, 0.45), (0.95, 0.35, 0.35), (0.30, 0.85, 0.40), (0.95, 0.85, 0.30),
            (0.40, 0.60, 1.00), (0.90, 0.50, 0.95), (0.30, 0.90, 0.90), (1.00, 1.00, 1.00),
        ]
        let c = table[min(max(index, 0), 15)]
        return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
    }

    fileprivate struct Style: Equatable {
        var color: Int?
        var bold = false
        var dim = false
    }

    fileprivate struct Cell {
        var char: Character
        var style: Style
    }

    fileprivate struct Screen {
        let maxLines: Int
        var lines: [[Cell]] = [[]]
        var column = 0
        var style = Style()

        init(maxLines: Int) { self.maxLines = maxLines }

        mutating func feed(_ text: String) {
            var chars = text.makeIterator()
            while let ch = chars.next() {
                switch ch {
                case "\u{1b}":
                    skipEscape(&chars)
                case "\r\n", "\n":
                    newline()
                case "\r":
                    column = 0
                case "\u{8}":
                    column = max(column - 1, 0)
                case "\t":
                    put(ch)
                default:
                    // Drop remaining C0 controls (BEL etc.); everything else is text.
                    if let first = ch.unicodeScalars.first, first.value < 0x20 || first.value == 0x7f { continue }
                    put(ch)
                }
            }
        }

        private mutating func put(_ ch: Character) {
            let cell = Cell(char: ch, style: style)
            let last = lines.count - 1
            if column < lines[last].count {
                lines[last][column] = cell
            } else {
                lines[last].append(cell)
            }
            column += 1
        }

        private mutating func newline() {
            lines.append([])
            column = 0
            // Trim in batches so a long stream stays bounded without shifting on every line.
            if lines.count > maxLines * 2 + 16 { lines.removeFirst(lines.count - maxLines - 1) }
        }

        /// Consumes the rest of an escape sequence whose ESC has been read.
        private mutating func skipEscape(_ chars: inout String.Iterator) {
            guard let kind = chars.next() else { return }
            switch kind {
            case "[":
                var params = ""
                while let c = chars.next() {
                    if let v = c.unicodeScalars.first?.value, c.unicodeScalars.count == 1, (0x40...0x7e).contains(v) {
                        csi(final: c, params: params)
                        return
                    }
                    params.append(c)
                }
            case "]":
                // OSC ends at BEL or ST (ESC \).
                while let c = chars.next() {
                    if c == "\u{7}" { return }
                    if c == "\u{1b}" {
                        _ = chars.next()
                        return
                    }
                }
            case "(", ")", "*", "+":
                _ = chars.next()  // charset designation takes one more byte
            default:
                break
            }
        }

        private mutating func csi(final: Character, params: String) {
            switch final {
            case "m":
                sgr(params)
            case "K":
                let line = lines.count - 1
                switch params {
                case "", "0": if column < lines[line].count { lines[line].removeSubrange(column...) }
                case "2": lines[line].removeAll()
                default: break
                }
            default:
                break
            }
        }

        private mutating func sgr(_ params: String) {
            let codes = params.isEmpty ? [0] : params.split(separator: ";", omittingEmptySubsequences: false).map {
                Int($0) ?? 0
            }
            for code in codes {
                switch code {
                case 0: style = Style()
                case 1: style.bold = true
                case 2: style.dim = true
                case 22: style.bold = false; style.dim = false
                case 30...37: style.color = code - 30
                case 39: style.color = nil
                case 90...97: style.color = code - 90 + 8
                default: break
                }
            }
        }

        func attributed() -> AttributedString {
            var kept = lines
            let trailingEmpty = kept.last?.isEmpty ?? false
            if trailingEmpty { kept.removeLast() }
            kept = Array(kept.suffix(maxLines))
            if trailingEmpty { kept.append([]) }

            var result = AttributedString()
            for (i, line) in kept.enumerated() {
                if i > 0 { result.append(AttributedString("\n")) }
                var index = 0
                while index < line.count {
                    let style = line[index].style
                    var text = ""
                    while index < line.count, line[index].style == style {
                        text.append(line[index].char)
                        index += 1
                    }
                    result.append(AttributedString(text, attributes: attributes(for: style)))
                }
            }
            return result
        }

        private func attributes(for style: Style) -> AttributeContainer {
            var container = AttributeContainer()
            if var color = style.color.map(TerminalText.ansiColor) {
                if style.dim { color = color.withAlphaComponent(0.6) }
                container.appKit.foregroundColor = color
            } else if style.dim {
                container.appKit.foregroundColor = NSColor.secondaryLabelColor
            }
            if style.bold { container.inlinePresentationIntent = .stronglyEmphasized }
            return container
        }
    }
}
