import Foundation
import Testing
@testable import TerminatorKit

@Suite(.serialized) struct SettingsTests {
    @Test func settingsDefaultsOnCorruptFile() throws {
        try withTempDir { dir in
            let f = dir.appending(path: "settings.json")
            try Data("{nope".utf8).write(to: f)
            #expect(TerminatorSettings.load(from: f).idleMinutes == 15)
        }
    }

    @Test func settingsDefaultsOnMissingFile() throws {
        try withTempDir { dir in
            let s = TerminatorSettings.load(from: dir.appending(path: "nope.json"))
            #expect(s == TerminatorSettings())
            #expect(s.lingeringCaffeinateMinutes == 30)
            #expect(s.notificationsEnabled)
            #expect(s.notifyCaffeinate)
            #expect(s.notifyHeat)
            #expect(s.heatSustainSeconds == 120)
            #expect(s.refreshSeconds == 2)
            #expect(!s.launchAtLogin)
        }
    }

    @Test func saveLoadRoundTripCreatesParentDirectory() throws {
        try withTempDir { dir in
            let f = dir.appending(path: "sub/settings.json")
            var s = TerminatorSettings()
            s.idleMinutes = 42
            s.launchAtLogin = true
            try s.save(to: f)
            #expect(TerminatorSettings.load(from: f) == s)
        }
    }

    @Test func partialFileKeepsDefaultsForMissingKeys() throws {
        try withTempDir { dir in
            let f = dir.appending(path: "settings.json")
            try Data(#"{"idleMinutes": 5}"#.utf8).write(to: f)
            let s = TerminatorSettings.load(from: f)
            #expect(s.idleMinutes == 5)
            #expect(s.refreshSeconds == 2)
        }
    }

    @Test func homeHonoursEnvOverride() throws {
        let previous = getenv("TERMINATOR_HOME").map { String(cString: $0) }
        defer {
            if let previous { setenv("TERMINATOR_HOME", previous, 1) } else { unsetenv("TERMINATOR_HOME") }
        }
        try withTempDir { dir in
            setenv("TERMINATOR_HOME", dir.path, 1)
            #expect(TerminatorPaths.home.path == dir.path)
            #expect(TerminatorPaths.runs.path == dir.appending(path: "runs").path)
            #expect(TerminatorPaths.sleep.path == dir.appending(path: "sleep").path)
            #expect(TerminatorPaths.settingsFile.path == dir.appending(path: "settings.json").path)
            setenv("TERMINATOR_HOME", dir.appending(path: "other").path, 1)
            #expect(TerminatorPaths.home.lastPathComponent == "other")
        }
    }
}
