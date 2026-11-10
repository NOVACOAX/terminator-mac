import AppKit
import Foundation
import Testing
@testable import TerminatorKit

@Suite struct TerminalTextTests {
    private func plain(_ a: AttributedString) -> String { String(a.characters) }

    private func color(of text: String, in a: AttributedString) -> NSColor? {
        a.runs.first { String(a[$0.range].characters).contains(text) }?.appKit.foregroundColor
    }

    @Test func carriageReturnOverwritesLineAndSgrColours() {
        let out = TerminalText.render("10%\r55%\r100%\n\u{1b}[31mERR\u{1b}[0m ok")
        #expect(plain(out) == "100%\nERR ok")
        #expect(color(of: "ERR", in: out) == TerminalText.ansiColor(1))
        #expect(color(of: " ok", in: out) == nil)  // SGR 0 reset
    }

    @Test func shorterRewriteLeavesTailLikeATerminal() {
        #expect(plain(TerminalText.render("abcdef\rxy")) == "xycdef")
        #expect(plain(TerminalText.render("abcdef\r\u{1b}[Kxy")) == "xy")
        #expect(plain(TerminalText.render("line\r\nnext\r")) == "line\nnext")
    }

    @Test func sgrBoldDimBrightAndReset() {
        let out = TerminalText.render("\u{1b}[1;92mA\u{1b}[22mB\u{1b}[39mC\u{1b}[2mD")
        #expect(plain(out) == "ABCD")
        #expect(color(of: "A", in: out) == TerminalText.ansiColor(10))
        let bold = out.runs.first { String(out[$0.range].characters).contains("A") }?.inlinePresentationIntent
        #expect(bold == .stronglyEmphasized)
        let bRun = out.runs.first { String(out[$0.range].characters).contains("B") }
        #expect(bRun?.inlinePresentationIntent == nil)
        #expect(color(of: "C", in: out) == nil)
        #expect(color(of: "D", in: out) != nil)  // dim default colour
    }

    @Test func stripsOscAndCursorMoves() {
        let s = "\u{1b}]0;title\u{7}hi\u{1b}[2A\u{1b}[10;5H there\u{1b}]8;;http://x\u{1b}\\link\u{1b}[?25l"
        #expect(plain(TerminalText.render(s)) == "hi therelink")
    }

    @Test func keepsOnlyLastLines() {
        let s = (1...10).map(String.init).joined(separator: "\n")
        #expect(plain(TerminalText.render(s, maxLines: 3)) == "8\n9\n10")
        #expect(plain(TerminalText.render(s + "\n", maxLines: 3)) == "8\n9\n10\n")
    }

    @Test func unterminatedEscapeAtEndIsDropped() {
        #expect(plain(TerminalText.render("ok\u{1b}[3")) == "ok")
        #expect(plain(TerminalText.render("ok\u{1b}")) == "ok")
    }
}
