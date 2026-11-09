import Foundation
@testable import TerminatorKit

/// Creates a unique temp directory, runs `body`, and always removes the directory afterwards.
func withTempDir<T>(_ body: (URL) throws -> T) throws -> T {
    let dir = FileManager.default.temporaryDirectory
        .appending(path: "terminator-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    return try body(dir)
}

extension RunRecord {
    static func fixture(
        id: String,
        termPid: Int32 = 1,
        startedAt: Date = .now,
        endedAt: Date? = nil,
        exitCode: Int32? = nil
    ) -> RunRecord {
        RunRecord(
            id: id, command: ["echo", "hi"], cwd: "/tmp",
            termPid: termPid, childPid: nil,
            startedAt: startedAt, endedAt: endedAt, exitCode: exitCode,
            source: .claude, sessionId: nil, claudePid: nil, truncated: false
        )
    }
}
