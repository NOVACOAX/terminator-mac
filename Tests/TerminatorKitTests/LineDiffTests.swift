import Testing

@testable import TerminatorKit

@Suite struct LineDiffTests {
    @Test func marksAddedAndRemovedLines() {
        let d = LineDiff.diff("a\nb\nc", "a\nx\nc\nd")
        #expect(d.map(\.kind) == [.same, .added, .removed, .same, .added] || d.map(\.kind) == [.same, .removed, .added, .same, .added])
        #expect(d.filter { $0.kind == .removed }.map(\.text) == ["b"])
        #expect(d.filter { $0.kind == .added }.map(\.text) == ["x", "d"])
    }

    @Test func identicalTextHasNoChanges() {
        #expect(LineDiff.diff("a\nb", "a\nb").allSatisfy { $0.kind == .same })
    }

    @Test func collapseKeepsContextAndMarksGaps() {
        let before = (1...20).map(String.init).joined(separator: "\n")
        let after = before.replacingOccurrences(of: "\n10\n", with: "\nten\n")
        let c = LineDiff.collapsed(LineDiff.diff(before, after), context: 1)
        #expect(c.first! == nil)
        #expect(c.compactMap { $0 }.count == 4)  // 9, -10, +ten, 11
    }
}
