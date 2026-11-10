import SwiftUI
import TerminatorKit

/// Kill with the app's safety rules: shows why a process is protected, asks first when the
/// process takes a lot down with it, and offers "Force kill" if it is still alive 3 s after SIGTERM.
struct KillButton: View {
    @Environment(AppModel.self) private var model
    let target: ProcessTarget
    let role: ProcessRole
    var permission: KillPermission = .allowed
    var title = "Kill"
    var name = "this process"

    @State private var sentAt: Date?
    @State private var stillAlive = false
    @State private var confirming = false
    @State private var showReason = false
    @State private var failure: String?

    var body: some View {
        switch permission {
        case .protected(let reason):
            Button {
                showReason = true
            } label: {
                Label(title, systemImage: "lock.fill").labelStyle(.titleAndIcon)
            }
            .controlSize(.small)
            .foregroundStyle(.secondary)
            .help(reason)
            .popover(isPresented: $showReason) {
                Text(reason).padding(12)
            }
        case .allowed:
            allowedBody
        }
    }

    @ViewBuilder private var allowedBody: some View {
        if sentAt == nil {
            Button(title, role: .destructive) {
                if Killer.needsConfirmation(role) { confirming = true } else { send() }
            }
            .controlSize(.small)
            .help(failure ?? "")
            .confirmationDialog("\(title) \(name)?", isPresented: $confirming) {
                Button(title, role: .destructive) { send() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Everything running inside it will stop too.")
            }
        } else if stillAlive {
            Button("Force kill", role: .destructive) {
                model.forceKill(target)
            }
            .controlSize(.small)
            .help("It did not quit when asked. Force kill ends it immediately and may lose unsaved work.")
        } else {
            HStack(spacing: 4) {
                ProgressView().controlSize(.small).scaleEffect(0.7)
                Text("Stopping…").font(.caption).foregroundStyle(.secondary)
            }
            .task(id: sentAt) {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                if ProcessInspector.isAlive(pid: target.pid, startTime: target.startTime),
                   ProcessTree.isRunning(pid: target.pid)
                {
                    stillAlive = true
                } else {
                    sentAt = nil  // gone: the row disappears on the next refresh
                }
            }
        }
    }

    private func send() {
        switch model.kill(target) {
        case .sent:
            sentAt = Date()
            stillAlive = false
        case .gone, .refusedStale:
            model.refresh()
        case .failed(let code):
            failure = String(cString: strerror(code))
        }
    }
}
