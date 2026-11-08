import Foundation
import Testing

/// CLI tests run the built binaries at `<repo>/.build/debug/<name>`.
enum CLIPaths {
    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // CLITests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    static func binary(_ name: String) -> URL {
        repoRoot.appendingPathComponent(".build/debug/\(name)")
    }
}

@Test func repoRootResolves() {
    #expect(FileManager.default.fileExists(atPath: CLIPaths.repoRoot.appendingPathComponent("Package.swift").path))
}
