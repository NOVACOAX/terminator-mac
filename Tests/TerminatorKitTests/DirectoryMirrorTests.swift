import Foundation
import Testing
@testable import TerminatorKit

@Suite struct DirectoryMirrorTests {
    @Test func mirrorsAndRefreshesOnlyWhenChanged() throws {
        try withTempDir { dir in
            let source = dir.appending(path: "App.app/Contents/Resources/extension", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: source.appending(path: "icons"), withIntermediateDirectories: true)
            try Data(#"{"version":"1"}"#.utf8).write(to: source.appending(path: "manifest.json"))
            try Data("png".utf8).write(to: source.appending(path: "icons/16.png"))
            let target = dir.appending(path: "Support/Chrome Extension", directoryHint: .isDirectory)

            #expect(try DirectoryMirror.sync(from: source, to: target))
            #expect(FileManager.default.contentsEqual(atPath: source.path, andPath: target.path))
            #expect(try !DirectoryMirror.sync(from: source, to: target))  // already current

            // An update changes a file and removes another: the copy matches exactly afterwards.
            try Data(#"{"version":"2"}"#.utf8).write(to: source.appending(path: "manifest.json"))
            try FileManager.default.removeItem(at: source.appending(path: "icons/16.png"))
            #expect(try DirectoryMirror.sync(from: source, to: target))
            #expect(FileManager.default.contentsEqual(atPath: source.path, andPath: target.path))
            #expect(!FileManager.default.fileExists(atPath: target.appending(path: "icons/16.png").path))
            // No temporary folders left behind.
            let leftovers = try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
            #expect(leftovers == ["Chrome Extension"])
        }
    }
}
