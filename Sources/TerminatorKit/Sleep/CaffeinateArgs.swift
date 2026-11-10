import Foundation

/// What a `caffeinate` invocation asks the system to stay awake for.
public struct CaffeinateArgs: Sendable, Equatable {
    public var display = false
    public var idle = false
    public var disk = false
    public var system = false
    public var user = false
    public var timeoutSeconds: Int?
    public var waitPid: Int32?
    public var command: [String]?

    /// Accepts argv with or without the leading `caffeinate`. Like caffeinate itself, no assertion
    /// flag means "prevent idle sleep".
    public init(arguments: [String]) {
        var args = arguments[...]
        if let first = args.first, !first.hasPrefix("-"), first.split(separator: "/").last == "caffeinate" {
            args = args.dropFirst()
        }
        while let arg = args.first {
            if arg == "--" {
                args = args.dropFirst()
                break
            }
            guard arg.hasPrefix("-"), arg.count > 1 else { break }
            args = args.dropFirst()
            var flags = arg.dropFirst()
            while let flag = flags.popFirst() {
                switch flag {
                case "d": display = true
                case "i": idle = true
                case "m": disk = true
                case "s": system = true
                case "u": user = true
                case "t", "w":
                    // The value is the rest of this argument ("-t600") or the next one ("-t 600").
                    var value = String(flags)
                    flags = ""
                    if value.isEmpty, let next = args.first {
                        value = next
                        args = args.dropFirst()
                    }
                    if flag == "t" { timeoutSeconds = Int(value) } else { waitPid = Int32(value) }
                default: break
                }
            }
        }
        if !args.isEmpty { command = Array(args) }
        if !(display || idle || disk || system || user) { idle = true }
    }

    public var plainDescription: String {
        var subjects: [String] = []
        if display { subjects.append("display") }
        if disk { subjects.append("disk") }
        if system || idle { subjects.append("system") }
        if subjects.isEmpty { subjects.append("display") }  // only -u: the user is active, so the screen wakes
        let what: String
        if subjects.count == 1 {
            what = "the \(subjects[0])"
        } else {
            what = subjects.dropLast().joined(separator: ", ") + " and " + subjects.last!
        }

        var until: [String] = []
        if let command, let first = command.first {
            let name = first.split(separator: "/").last.map(String.init) ?? first
            until.append("while “\(name)” runs")
        }
        if let waitPid { until.append("until process \(waitPid) exits") }
        if let timeoutSeconds { until.append("for \(Self.duration(timeoutSeconds))") }
        let tail = until.isEmpty ? ", forever" : " " + until.joined(separator: " or ")
        return "Keeps \(what) awake\(tail)"
    }

    private static func duration(_ seconds: Int) -> String {
        var parts: [String] = []
        let hours = seconds / 3600
        let minutes = seconds % 3600 / 60
        let secs = seconds % 60
        if hours > 0 { parts.append("\(hours) h") }
        if minutes > 0 { parts.append("\(minutes) min") }
        if secs > 0 || parts.isEmpty { parts.append("\(secs) sec") }
        return parts.joined(separator: " ")
    }
}
