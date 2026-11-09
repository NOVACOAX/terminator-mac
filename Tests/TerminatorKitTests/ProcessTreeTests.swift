import Darwin
import Testing
@testable import TerminatorKit

@Suite struct ProcessTreeTests {
    @Test func parentAndAncestors() {
        let me = getpid()
        #expect(ProcessTree.parentPid(of: me) == getppid())
        let ancestors = ProcessTree.ancestorPids(of: me)
        #expect(ancestors.first == getppid())
        #expect(!ancestors.contains(1))
        #expect(ProcessTree.parentPid(of: 999_999) == nil)
    }

    @Test func executablePathAndNearestAncestor() throws {
        let me = getpid()
        let path = try #require(ProcessTree.executablePath(of: me))
        #expect(path.hasPrefix("/"))
        let parent = getppid()
        let parentName = try #require(ProcessTree.executablePath(of: parent)?.split(separator: "/").last)
        #expect(ProcessTree.nearestAncestor(of: me, basename: String(parentName)) == parent)
        #expect(ProcessTree.nearestAncestor(of: me, basename: "no-such-process-name") == nil)
    }
}
