import Foundation
import Testing
@testable import TerminatorKit

@Suite struct RunStoreTests {
    @Test func createListUpdateRemove() throws {
        try withTempDir { dir in
            let store = RunStore(root: dir)
            var r = RunRecord.fixture(id: "a1", termPid: getpid())
            _ = try store.create(r)
            #expect(store.list().map(\.id) == ["a1"])
            r.endedAt = .now
            r.exitCode = 3
            try store.update(r)
            #expect(store.list().first?.exitCode == 3)
            #expect(store.list().first == r)
            store.remove(id: "a1")
            #expect(store.list().isEmpty)
        }
    }

    @Test func createReturnsOutputLogURLAndLayout() throws {
        try withTempDir { dir in
            let store = RunStore(root: dir)
            let url = try store.create(.fixture(id: "x"))
            #expect(url == store.outputURL(id: "x"))
            #expect(url.lastPathComponent == "output.log")
            #expect(FileManager.default.fileExists(atPath: dir.appending(path: "x/meta.json").path))
        }
    }

    @Test func runFilesAreOwnerOnly() throws {
        try withTempDir { dir in
            let store = RunStore(root: dir.appending(path: "runs"))
            let log = try store.create(.fixture(id: "p1"))
            func mode(_ url: URL) throws -> Int {
                (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int ?? -1) & 0o777
            }
            #expect(try mode(store.root) == 0o700)
            #expect(try mode(log.deletingLastPathComponent()) == 0o700)
            #expect(try mode(log.deletingLastPathComponent().appending(path: "meta.json")) == 0o600)
            try store.update(.fixture(id: "p1"))
            #expect(try mode(log.deletingLastPathComponent().appending(path: "meta.json")) == 0o600)
        }
    }

    @Test func createRejectsPathTraversalIds() throws {
        try withTempDir { dir in
            let store = RunStore(root: dir)
            #expect(throws: (any Error).self) { try store.create(.fixture(id: "../evil")) }
            #expect(throws: (any Error).self) { try store.create(.fixture(id: "a/b")) }
            #expect(throws: (any Error).self) { try store.create(.fixture(id: "")) }
        }
    }

    @Test func listSkipsCorruptAndUnreadableEntries() throws {
        try withTempDir { dir in
            let store = RunStore(root: dir)
            _ = try store.create(.fixture(id: "good"))
            let bad = dir.appending(path: "bad", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: bad, withIntermediateDirectories: true)
            try Data("{nope".utf8).write(to: bad.appending(path: "meta.json"))
            try FileManager.default.createDirectory(
                at: dir.appending(path: "empty"), withIntermediateDirectories: true)
            try Data("stray".utf8).write(to: dir.appending(path: "stray.txt"))
            #expect(store.list().map(\.id) == ["good"])
        }
    }

    @Test func listOnMissingRootIsEmpty() {
        let store = RunStore(root: FileManager.default.temporaryDirectory
            .appending(path: "terminator-missing-\(UUID().uuidString)"))
        #expect(store.list().isEmpty)
    }

    @Test func recordWithoutKindKeyStillDecodes() throws {
        let json = """
        {"id":"k","command":["ls"],"cwd":"/","termPid":5,"startedAt":0,
         "source":"user","truncated":false}
        """
        let r = try JSONDecoder().decode(RunRecord.self, from: Data(json.utf8))
        #expect(r.kind == nil)
        #expect(r.source == .user)
        #expect(r.childPid == nil)
    }

    @Test func kindRoundTrips() throws {
        try withTempDir { dir in
            let store = RunStore(root: dir)
            var r = RunRecord.fixture(id: "k1")
            r.kind = .bashTool
            _ = try store.create(r)
            #expect(store.list().first?.kind == .bashTool)
        }
    }

    @Test func pruneRemovesEndedDeadAndOld() throws {
        try withTempDir { dir in
            let store = RunStore(root: dir)
            let now = Date()
            let alivePid: Int32 = 111
            let deadPid: Int32 = 222
            _ = try store.create(.fixture(id: "ended6s", termPid: alivePid,
                startedAt: now.addingTimeInterval(-60), endedAt: now.addingTimeInterval(-6), exitCode: 0))
            _ = try store.create(.fixture(id: "ended1s", termPid: alivePid,
                startedAt: now.addingTimeInterval(-60), endedAt: now.addingTimeInterval(-1), exitCode: 0))
            _ = try store.create(.fixture(id: "deadNoEnd", termPid: deadPid,
                startedAt: now.addingTimeInterval(-60)))
            _ = try store.create(.fixture(id: "old25h", termPid: alivePid,
                startedAt: now.addingTimeInterval(-25 * 3600)))
            _ = try store.create(.fixture(id: "running", termPid: alivePid,
                startedAt: now.addingTimeInterval(-60)))

            store.prune(now: now, isAlive: { $0 == alivePid })

            #expect(Set(store.list().map(\.id)) == ["ended1s", "running"])
            #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "ended6s").path))
        }
    }

    @Test func pruneEnforcesSizeCapOldestFirst() throws {
        try withTempDir { dir in
            let store = RunStore(root: dir, sizeCap: 1024 * 1024)
            let now = Date()
            let chunk = Data(count: 600 * 1024)
            for (id, age) in [("oldest", 3.0), ("middle", 2.0), ("newest", 1.0)] {
                let log = try store.create(.fixture(id: id, termPid: 7,
                    startedAt: now.addingTimeInterval(-age * 3600)))
                try chunk.write(to: log)
            }
            store.prune(now: now, isAlive: { _ in true })
            #expect(store.list().map(\.id) == ["newest"])
        }
    }

    @Test func pruneKeepsEverythingUnderCap() throws {
        try withTempDir { dir in
            let store = RunStore(root: dir, sizeCap: 1024 * 1024)
            _ = try store.create(.fixture(id: "a", termPid: 7))
            store.prune(now: .now, isAlive: { _ in true })
            #expect(store.list().map(\.id) == ["a"])
        }
    }

    @Test func defaultSizeCapIs200MB() {
        #expect(RunStore.defaultSizeCap == 200 * 1024 * 1024)
    }
}
