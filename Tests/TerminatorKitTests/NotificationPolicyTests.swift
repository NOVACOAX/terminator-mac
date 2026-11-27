import Foundation
import Testing
@testable import TerminatorKit

@Suite struct NotificationPolicyTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let hot = ThermalStatus(state: .serious, cpuTemperatureC: nil)
    let cool = ThermalStatus(state: .nominal, cpuTemperatureC: nil)
    let target = ProcessTarget(pid: 42, startTime: Date(timeIntervalSince1970: 999_000))
    var culprit: Culprit {
        Culprit(key: "tab-7", title: "Some Tab", action: .closeTab(7))
    }

    private func heat(_ p: inout NotificationPolicy, _ at: TimeInterval, _ thermal: ThermalStatus? = nil,
                      culprit: Culprit? = nil, settings: TerminatorSettings = .init()) -> [PendingNotification] {
        p.evaluate(now: t0.addingTimeInterval(at), thermal: thermal ?? hot, topCulprit: culprit ?? self.culprit,
                   lingeringCaffeinates: [], settings: settings)
    }

    @Test func heatNeedsSustain() {
        var p = NotificationPolicy()
        #expect(heat(&p, 0).isEmpty)
        #expect(heat(&p, 119).isEmpty)
        // A dip resets the clock.
        #expect(heat(&p, 120, cool).isEmpty)
        #expect(heat(&p, 121).isEmpty)
        #expect(heat(&p, 240).isEmpty)
        let fired = heat(&p, 241)
        #expect(fired.count == 1)
        #expect(fired[0].title == "Your Mac is running hot")
        #expect(fired[0].body.contains("Some Tab"))
        #expect(fired[0].actionTitle == "Close tab")
        #expect(fired[0].action == .closeTab(7))
    }

    @Test func killActionTitleAndCriticalCounts() {
        var p = NotificationPolicy()
        let k = Culprit(key: "p", title: "node", action: .kill(target))
        _ = heat(&p, 0, ThermalStatus(state: .critical, cpuTemperatureC: nil), culprit: k)
        let out = heat(&p, 120, ThermalStatus(state: .critical, cpuTemperatureC: nil), culprit: k)
        #expect(out.first?.actionTitle == "Kill")
        #expect(out.first?.action == .kill(target))
    }

    @Test func heatFiresOnceUntilCleared() {
        var p = NotificationPolicy()
        _ = heat(&p, 0)
        #expect(heat(&p, 130).count == 1)
        #expect(heat(&p, 400).isEmpty)
        #expect(heat(&p, 500, ThermalStatus(state: .fair, cpuTemperatureC: nil)).isEmpty)
        #expect(heat(&p, 600).isEmpty)
        #expect(heat(&p, 730).count == 1)
    }

    @Test func heatWaitsForACulpritWithoutBurningTheAlert() {
        var p = NotificationPolicy()
        _ = heat(&p, 0)
        let none = p.evaluate(now: t0.addingTimeInterval(200), thermal: hot, topCulprit: nil,
                              lingeringCaffeinates: [], settings: .init())
        #expect(none.isEmpty)
        #expect(heat(&p, 210).count == 1)
    }

    @Test func lingeringCaffeinateFiresAfterThreshold() {
        var p = NotificationPolicy()
        func eval(_ runningFor: TimeInterval, present: Bool = true) -> [PendingNotification] {
            p.evaluate(now: t0, thermal: cool, topCulprit: nil,
                       lingeringCaffeinates: present ? [(target, "caffeinate -d", runningFor)] : [],
                       settings: .init())
        }
        #expect(eval(29 * 60).isEmpty)
        let out = eval(30 * 60)
        #expect(out.count == 1)
        #expect(out[0].title == "Something is keeping your Mac awake")
        #expect(out[0].actionTitle == "End it")
        #expect(out[0].action == .endCaffeinate(target))
        #expect(out[0].body.contains("caffeinate -d"))
        #expect(eval(40 * 60).isEmpty)  // once
        #expect(eval(0, present: false).isEmpty)  // gone: clears
        #expect(eval(31 * 60).count == 1)  // can fire again
    }

    @Test func onlyUsesTheListItIsGiven() {
        var p = NotificationPolicy()
        let out = p.evaluate(now: t0, thermal: cool, topCulprit: nil, lingeringCaffeinates: [],
                             settings: .init())
        #expect(out.isEmpty)
    }

    @Test func masterSwitchOffSilencesAll() {
        var p = NotificationPolicy()
        var s = TerminatorSettings()
        s.notificationsEnabled = false
        _ = heat(&p, 0, settings: s)
        #expect(heat(&p, 500, settings: s).isEmpty)
        #expect(p.evaluate(now: t0.addingTimeInterval(500), thermal: hot, topCulprit: culprit,
                           lingeringCaffeinates: [(target, "c", 99_999)], settings: s).isEmpty)
        // Turning it on while the issue persists notifies (nothing was consumed while off).
        #expect(heat(&p, 501).count == 1)
    }

    @Test func perTypeToggles() {
        var p = NotificationPolicy()
        var noHeat = TerminatorSettings()
        noHeat.notifyHeat = false
        _ = heat(&p, 0, settings: noHeat)
        let a = p.evaluate(now: t0.addingTimeInterval(500), thermal: hot, topCulprit: culprit,
                           lingeringCaffeinates: [(target, "c", 99_999)], settings: noHeat)
        #expect(a.map(\.issueKey).allSatisfy { $0.hasPrefix("caffeinate") } && a.count == 1)

        var q = NotificationPolicy()
        var noCaf = TerminatorSettings()
        noCaf.notifyCaffeinate = false
        _ = q.evaluate(now: t0, thermal: hot, topCulprit: culprit, lingeringCaffeinates: [], settings: noCaf)
        let b = q.evaluate(now: t0.addingTimeInterval(500), thermal: hot, topCulprit: culprit,
                           lingeringCaffeinates: [(target, "c", 99_999)], settings: noCaf)
        #expect(b.map(\.issueKey) == ["heat"])
    }

    @Test func culpritsWithNewNumbersAreNotEqual() {
        // Views skip redrawing an equal value; a culprit must change when its memory or CPU does.
        let target = ProcessTarget(pid: 1, startTime: Date(timeIntervalSince1970: 0))
        let before = Culprit(key: "p", title: "FeatherweightHelper", action: .kill(target), memory: 394 << 20, cpu: 1)
        let after = Culprit(key: "p", title: "FeatherweightHelper", action: .kill(target), memory: 1_600 << 20, cpu: 1)
        #expect(before != after)
        #expect(before == Culprit(key: "p", title: "FeatherweightHelper", action: .kill(target), memory: 394 << 20, cpu: 1))
    }
}
