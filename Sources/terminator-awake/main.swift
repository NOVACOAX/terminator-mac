import Darwin
import Foundation
import TerminatorKit

let arguments = Array(CommandLine.arguments.dropFirst())

switch arguments.first {
case "prompt", "activity", "stop", "end":
    // Hooks never fail and never block Claude.
    runHook(arguments[0])
    exit(0)
case "keeper":
    guard arguments.count == 3, arguments[1] == "--session" else { exit(2) }
    Keeper(sessionId: arguments[2]).run()
case "integration":
    exit(runIntegration(Array(arguments.dropFirst())))
default:
    fputs("usage: terminator-awake <prompt|activity|stop|end|keeper|integration>\n", stderr)
    exit(2)
}
