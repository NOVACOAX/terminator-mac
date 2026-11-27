import Foundation
import Testing
@testable import TerminatorKit

@Suite struct BinaryInstallerTests {
    private func make(_ dir: URL, bundled: [String: String] = ["term": "v1-term", "terminator-awake": "v1-awake"]) throws -> BinaryInstaller {
        let helpers = dir.appending(path: "App.app/Contents/Helpers", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        for (name, body) in bundled {
            let url = helpers.appending(path: name)
            try Data("#!/bin/sh\n# \(body)\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        return BinaryInstaller(
            helpersDir: helpers, stableDir: dir.appending(path: "support/bin", directoryHint: .isDirectory),
            userBinDir: dir.appending(path: "home/.local/bin", directoryHint: .isDirectory))
    }

    @Test func copiesSurviveTheAppBeingDeleted() throws {
        try withTempDir { dir in
            let installer = try make(dir)
            #expect(!installer.copiesInstalled)
            try installer.installCopies()
            try installer.link()
            #expect(installer.copiesInstalled && installer.linked && installer.copiesCurrent)
            // The flag-less Claude prefix: a relative link next to the copy.
            let alias = installer.stableDir.appending(path: BinaryInstaller.prefixAlias).path
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: alias) == "term")
            #expect(FileManager.default.isExecutableFile(atPath: alias))
            // The user link resolves to the stable copy, not into the bundle.
            let dest = try FileManager.default.destinationOfSymbolicLink(atPath: installer.userBinDir.appending(path: "term").path)
            #expect(dest == installer.stableDir.appending(path: "term").path)

            try FileManager.default.removeItem(at: dir.appending(path: "App.app"))
            #expect(installer.copiesInstalled && installer.linked)
            #expect(FileManager.default.isExecutableFile(atPath: installer.userBinDir.appending(path: "term").path))
        }
    }

    @Test func refreshOnlyWhenBundledCopiesDiffer() throws {
        try withTempDir { dir in
            let installer = try make(dir)
            #expect(!installer.refreshIfStale())   // nothing installed: never installs by itself
            #expect(!installer.copiesInstalled)
            try installer.installCopies()
            #expect(!installer.refreshIfStale())   // identical

            // A new app version ships different binaries.
            let updated = try make(dir, bundled: ["term": "v2-term", "terminator-awake": "v2-awake"])
            #expect(!updated.copiesCurrent)
            #expect(updated.refreshIfStale())
            #expect(updated.copiesCurrent)
            let text = try String(contentsOf: updated.stableDir.appending(path: "term"), encoding: .utf8)
            #expect(text.contains("v2-term"))
            let mode = try FileManager.default.attributesOfItem(atPath: updated.stableDir.appending(path: "term").path)[.posixPermissions] as? Int
            #expect(mode == 0o755)
        }
    }

    @Test func quarantineFlagIsRemovedFromCopies() throws {
        try withTempDir { dir in
            let installer = try make(dir)
            let source = installer.helpersDir.appending(path: "term").path
            let value = "0083;00000000;Safari;"
            #expect(setxattr(source, "com.apple.quarantine", value, value.utf8.count, 0, 0) == 0)
            try installer.installCopies()
            let size = getxattr(installer.stableDir.appending(path: "term").path, "com.apple.quarantine", nil, 0, 0, 0)
            #expect(size < 0)
        }
    }

    @Test func linkReplacesOldBundleLinksButNeverForeignFiles() throws {
        try withTempDir { dir in
            let installer = try make(dir)
            try installer.installCopies()
            try FileManager.default.createDirectory(at: installer.userBinDir, withIntermediateDirectories: true)
            // A link left by an older version that pointed into a moved app.
            try FileManager.default.createSymbolicLink(
                atPath: installer.userBinDir.appending(path: "term").path,
                withDestinationPath: "/Old/Terminator.app/Contents/Helpers/term")
            try installer.link()
            #expect(installer.linked)

            installer.unlink()
            #expect(!FileManager.default.fileExists(atPath: installer.userBinDir.appending(path: "term").path))
            try Data("mine".utf8).write(to: installer.userBinDir.appending(path: "term"))
            #expect(throws: BinaryInstaller.InstallError.self) { try installer.link() }
            installer.unlink()   // leaves the foreign file
            #expect(FileManager.default.fileExists(atPath: installer.userBinDir.appending(path: "term").path))
        }
    }

    @Test func installFailsWithoutBundledHelpers() throws {
        try withTempDir { dir in
            let installer = BinaryInstaller(
                helpersDir: dir.appending(path: "none"), stableDir: dir.appending(path: "bin"), userBinDir: dir.appending(path: "u"))
            #expect(throws: BinaryInstaller.InstallError.notAvailable) { try installer.installCopies() }
        }
    }
}
