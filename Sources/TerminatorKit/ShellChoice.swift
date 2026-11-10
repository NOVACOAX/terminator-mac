import Foundation

/// Picks the shell `term --claude-prefix` runs Claude's script with. Claude's script starts with
/// `source <snapshot>` for the shell family Claude itself uses, so zsh vs bash has to match.
public enum ShellChoice {
    /// Order: `CLAUDE_CODE_SHELL`; a `snapshot-zsh-` / `snapshot-bash-` hint in the script; `SHELL` only
    /// when it is zsh or bash; otherwise `/bin/zsh`. Never returns a shell that cannot run a zsh/bash script
    /// just because `SHELL` says so (for example `/usr/bin/false` or `fish`).
    public static func resolve(script: String, claudeCodeShell: String?, shell: String?) -> String {
        if let explicit = claudeCodeShell, !explicit.isEmpty { return explicit }
        if script.contains("snapshot-zsh-") { return "/bin/zsh" }
        if script.contains("snapshot-bash-") { return "/bin/bash" }
        if let shell, !shell.isEmpty {
            let name = (shell as NSString).lastPathComponent
            if name == "zsh" || name == "bash" { return shell }
        }
        return "/bin/zsh"
    }
}
