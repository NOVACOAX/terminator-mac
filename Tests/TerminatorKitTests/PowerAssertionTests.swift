import Foundation
import Testing
@testable import TerminatorKit

@Suite struct PowerAssertionTests {
    @Test func readsCaffeinateAssertion() throws {
        let child = Process()
        child.executableURL = URL(filePath: "/usr/bin/caffeinate")
        child.arguments = ["-i", "-t", "30"]
        try child.run()
        defer { child.terminate(); child.waitUntilExit() }
        let pid = child.processIdentifier
        var found: PowerAssertion?
        for _ in 0..<20 where found == nil {  // the assertion appears shortly after launch
            found = PowerAssertions.read().first { $0.pid == pid && $0.isNotable }
            if found == nil { Thread.sleep(forTimeInterval: 0.1) }
        }
        let assertion = try #require(found)
        #expect(assertion.processName == "caffeinate")
        #expect(assertion.type == "PreventUserIdleSystemSleep")
    }

    @Test func powerdIsNotNotable() {
        let powerd = PowerAssertion(pid: 90, processName: "powerd", type: "PreventUserIdleSystemSleep", name: "x")
        #expect(!powerd.isNotable)
        let audio = PowerAssertion(
            pid: 91, processName: "coreaudiod", type: "PreventUserIdleSystemSleep", name: "audio", onBehalfOfPid: 500)
        #expect(audio.isNotable)
        #expect(audio.onBehalfOfPid == 500)
        let benign = PowerAssertion(pid: 92, processName: "app", type: "BackgroundTask", name: "x")
        #expect(!benign.isNotable)
    }
}

@Suite struct CaffeinateArgsTests {
    @Test(arguments: [
        (["caffeinate", "-dimsu"], "Keeps display, disk and system awake, forever"),
        (["caffeinate", "-i", "-t", "600"], "Keeps the system awake for 10 min"),
        (["caffeinate", "-dimsu", "-w", "4242"], "Keeps display, disk and system awake until process 4242 exits"),
        (["caffeinate", "-s", "make"], "Keeps the system awake while “make” runs"),
    ])
    func caffeinatePlainWords(args: [String], text: String) {
        #expect(CaffeinateArgs(arguments: args).plainDescription == text)
    }

    @Test func parsesFlagsValuesAndCommand() {
        let a = CaffeinateArgs(arguments: ["caffeinate", "-dt300", "-w", "12", "--", "sleep", "5"])
        #expect(a.display && !a.idle)
        #expect(a.timeoutSeconds == 300)
        #expect(a.waitPid == 12)
        #expect(a.command == ["sleep", "5"])
        #expect(CaffeinateArgs(arguments: ["caffeinate"]).idle)  // no flags means idle
        #expect(CaffeinateArgs(arguments: ["-u"]).user)
        #expect(CaffeinateArgs(arguments: ["/usr/bin/caffeinate", "-t", "5400"]).plainDescription
            == "Keeps the system awake for 1 h 30 min")
    }
}

@Suite struct ThermalTests {
    @Test func thermalReadNeverThrows() {
        let status = ThermalReader.read()
        #expect(!status.label.isEmpty)
        if let t = status.cpuTemperatureC { #expect(t > 0 && t < 150) }
    }

    @Test func labels() {
        #expect(ThermalStatus(state: .nominal, cpuTemperatureC: nil).label == "Normal")
        #expect(ThermalStatus(state: .fair, cpuTemperatureC: nil).label == "Warm")
        #expect(ThermalStatus(state: .serious, cpuTemperatureC: nil).label == "Hot")
        #expect(ThermalStatus(state: .critical, cpuTemperatureC: nil).label == "Critical")
    }
}
