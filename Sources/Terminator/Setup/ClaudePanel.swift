import AppKit
import Observation
import SwiftUI
import TerminatorKit

/// State behind the Claude Code toggles, shared by the Setup screen and Settings.
@MainActor @Observable
final class ClaudeIntegrationModel {
    @ObservationIgnored let integration = ClaudeIntegration()
    var status: ClaudeIntegration.Status
    var wantTerm = false { didSet { refreshPreview() } }
    var wantAwake = false { didSet { refreshPreview() } }
    var replaceHooks = true { didSet { refreshPreview() } }
    var preview: (before: String, after: String)?
    var previewError: String?
    var backup: URL?
    var applyError: String?
    var applied = false
    var repairError: String?

    init() {
        status = integration.status()
        reload()
    }

    /// `~/.claude` (or the folder of the `TERMINATOR_CLAUDE_SETTINGS` override) exists.
    var isPresent: Bool {
        FileManager.default.fileExists(atPath: integration.settingsURL.deletingLastPathComponent().path)
    }

    func reload() {
        status = integration.status()
        wantTerm = status.termPrefix == .on
        wantAwake = status.keepAwake == .on
        refreshPreview()
    }

    var change: ClaudeIntegration.Change {
        var c = ClaudeIntegration.Change()
        if case .conflict = status.termPrefix {} else if wantTerm != (status.termPrefix == .on) { c.enableTerm = wantTerm }
        if wantAwake != (status.keepAwake == .on) { c.enableKeepAwake = wantAwake }
        c.replaceCaffeinateHooks = wantAwake && replaceHooks && !status.caffeinateHooks.isEmpty
        return c
    }

    var hasChanges: Bool { preview.map { $0.before != $0.after } ?? false }

    func refreshPreview() {
        do {
            preview = try integration.preview(change)
            previewError = nil
        } catch {
            preview = nil
            previewError = "\(error)"
        }
    }

    /// Re-installs the copies (they were deleted or lost their exec bit), then points any of our settings
    /// entries that use an older location (`~/.local/bin`) at them.
    func repair() {
        do {
            if CLIInstaller.isAvailable { try CLIInstaller.repair() }
            if let url = try integration.repoint() {
                backup = url
                applied = true
            }
            repairError = nil
        } catch {
            repairError = "\(error)"
        }
        reload()
    }

    func apply() {
        do {
            let url = try integration.apply(change)
            backup = url == integration.settingsURL ? nil : url
            applyError = nil
            applied = true
            reload()
        } catch {
            applyError = "\(error)"
        }
    }
}

/// The two toggles, the caffeinate-hook replacement checkbox, the preview and the Apply button.
struct ClaudeIntegrationPanel: View {
    @Bindable var claude: ClaudeIntegrationModel
    /// False when the stable copies of `term` / `terminator-awake` are not installed yet.
    var cliInstalled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let problem = claude.status.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if !claude.status.brokenBinaries.isEmpty || claude.status.pointsElsewhere {
                VStack(alignment: .leading, spacing: 6) {
                    if claude.status.brokenBinaries.isEmpty {
                        Label("Claude Code's settings use an older location for Terminator's tools. Repair moves them to Terminator's own folder, so moving the app cannot break them.", systemImage: "info.circle")
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Label("Claude Code's settings point at command-line tools that are missing, so Claude's commands or hooks will fail:", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(claude.status.brokenBinaries, id: \.self) { path in
                        Text(Format.path(path)).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    HStack {
                        if CLIInstaller.isAvailable {
                            Button("Repair") { claude.repair() }
                        }
                        Text("Or turn the options below off and Apply.").font(.caption).foregroundStyle(.secondary)
                    }
                    if let error = claude.repairError { Text(error).foregroundStyle(.red).font(.callout) }
                }
                .padding(8)
                .background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
            if case .conflict(let existing) = claude.status.termPrefix {
                Text("Another tool already controls how Claude runs its commands (\(existing)). Terminator will not change that, so Claude's commands cannot be run through term.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Toggle("Run Claude's commands through `term`", isOn: $claude.wantTerm)
                Text("Lets Terminator see and stop what Claude starts.").font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Keep my Mac awake while Claude works", isOn: $claude.wantAwake)
            Text("Your Mac stays awake only while a Claude session is busy, then it can sleep again.")
                .font(.caption).foregroundStyle(.secondary)

            if !claude.status.caffeinateHooks.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Found existing keep-awake hooks in your Claude settings:").font(.callout)
                    ForEach(Array(claude.status.caffeinateHooks.enumerated()), id: \.offset) { _, hook in
                        Text("\(hook.event): \(hook.command)")
                            .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                            .lineLimit(2).truncationMode(.middle)
                    }
                    Toggle("Replace these with Terminator's version", isOn: $claude.replaceHooks)
                        .disabled(!claude.wantAwake)
                }
                .padding(8)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            }

            if !cliInstalled && claude.previewError == nil && (claude.wantTerm || claude.wantAwake) {
                Label("Install the command-line tool first, or Claude will not find `term`.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }

            if let error = claude.previewError {
                Text(error).foregroundStyle(.red).font(.callout)
            } else if let p = claude.preview, p.before != p.after {
                Text("What will change in \(Format.path(claude.integration.settingsURL.path))").font(.caption).foregroundStyle(.secondary)
                DiffView(before: p.before, after: p.after)
            }

            HStack {
                Button("Apply") { claude.apply() }
                    .disabled(!claude.hasChanges)
                    .buttonStyle(.borderedProminent)
                if claude.applied, let backup = claude.backup {
                    Text("Backup saved at \(Format.path(backup.path))")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        .lineLimit(2).truncationMode(.middle)
                    Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }.controlSize(.small)
                } else if claude.applied {
                    Text("Done").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = claude.applyError {
                Text(error).foregroundStyle(.red).font(.callout)
            }
        }
        .onAppear { claude.reload() }
    }
}

struct DiffView: View {
    let before: String
    let after: String

    var body: some View {
        let lines = LineDiff.collapsed(LineDiff.diff(before, after), context: 2)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    row(line)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 220)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder private func row(_ line: LineDiff.Line?) -> some View {
        if let line {
            let (mark, tint): (String, Color) = switch line.kind {
            case .same: ("  ", .clear)
            case .added: ("+ ", .green)
            case .removed: ("- ", .red)
            }
            Text(mark + line.text)
                .font(.system(size: 11, design: .monospaced))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .background(tint.opacity(0.18))
        } else {
            Text("  ⋯").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).padding(.horizontal, 6)
        }
    }
}
