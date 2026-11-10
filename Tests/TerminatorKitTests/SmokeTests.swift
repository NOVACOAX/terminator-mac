import Testing
@testable import TerminatorKit

@Test func smoke() {
    #expect(TerminatorKit.version == "0.0.0")
}

@Suite struct ShellChoiceTests {
    @Test func explicitClaudeShellWins() {
        #expect(ShellChoice.resolve(script: "source snapshot-bash-1.sh", claudeCodeShell: "/opt/sh", shell: "/bin/zsh") == "/opt/sh")
    }

    @Test func snapshotHintBeatsShellVariable() {
        #expect(ShellChoice.resolve(script: "source ~/.claude/shell-snapshots/snapshot-bash-1-a.sh", claudeCodeShell: nil, shell: "/bin/zsh") == "/bin/bash")
        #expect(ShellChoice.resolve(script: "source ~/.claude/shell-snapshots/snapshot-zsh-1-a.sh", claudeCodeShell: "", shell: "/bin/bash") == "/bin/zsh")
    }

    @Test func shellVariableOnlyWhenZshOrBash() {
        #expect(ShellChoice.resolve(script: "echo", claudeCodeShell: nil, shell: "/opt/homebrew/bin/bash") == "/opt/homebrew/bin/bash")
        #expect(ShellChoice.resolve(script: "echo", claudeCodeShell: nil, shell: "/usr/bin/false") == "/bin/zsh")
        #expect(ShellChoice.resolve(script: "echo", claudeCodeShell: nil, shell: "/opt/homebrew/bin/fish") == "/bin/zsh")
        #expect(ShellChoice.resolve(script: "echo", claudeCodeShell: nil, shell: nil) == "/bin/zsh")
    }
}
