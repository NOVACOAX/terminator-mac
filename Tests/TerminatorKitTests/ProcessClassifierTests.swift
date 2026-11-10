import Foundation
import Testing
@testable import TerminatorKit

private struct FixtureProcess: Decodable {
    let pid: Int32
    let ppid: Int32
    let path: String
    let args: [String]
    let cwd: String?
}

private func fixtureClassified() throws -> [Int32: ClassifiedProcess] {
    let url = try #require(Bundle.module.url(forResource: "processes", withExtension: "json", subdirectory: "Fixtures"))
    let items = try JSONDecoder().decode([FixtureProcess].self, from: Data(contentsOf: url))
    let samples = items.map { item in
        ProcessSample(
            snapshot: ProcessSnapshot(
                pid: item.pid, ppid: item.ppid, uid: 501,
                name: item.path.split(separator: "/").last.map(String.init) ?? "",
                executablePath: item.path, arguments: item.args, cwd: item.cwd,
                startTime: Date(timeIntervalSince1970: TimeInterval(item.pid)), physFootprint: 0, cpuTimeNs: 0),
            cpuPercent: 0)
    }
    let classified = ProcessClassifier.classify(samples)
    return Dictionary(uniqueKeysWithValues: classified.map { ($0.id, $0) })
}

@Suite struct ProcessClassifierTests {
    @Test func vscodeLanguageServerNamedByExtension() throws {
        let c = try fixtureClassified()
        #expect(c[104]?.role == .vscodeLanguageServer(extensionId: "dbaeumer.vscode-eslint"))
        #expect(c[104]?.parentGroupPid == 103)
        #expect(c[104]?.appName == "Visual Studio Code")
        #expect(c[105]?.role == .vscodeLanguageServer(extensionId: "json-language-features"))
        #expect(c[103]?.role == .vscodeExtensionHost)
        #expect(c[100]?.role == .vscodeMain)
        #expect(c[101]?.role == .vscodeWindow)
        #expect(c[102]?.role == .vscodeGPU)
        #expect(c[109]?.role == .vscodeService)
    }

    @Test func vscodeTerminalShellsUnderPtyHost() throws {
        let c = try fixtureClassified()
        #expect(c[106]?.role == .vscodePtyHost)
        #expect(c[107]?.role == .vscodeTerminal(cwd: "/Users/someone/Developer/proj"))
        #expect(c[107]?.displayName == "Terminal — proj · node")
        #expect(c[107]?.parentGroupPid == 106)
        #expect(c[108]?.role == .other)
        #expect(c[108]?.parentGroupPid == 107)
    }

    @Test func claudeSessionOrigins() throws {
        let c = try fixtureClassified()
        #expect(c[505]?.role == .claudeCodeSession(origin: .desktop))
        #expect(c[600]?.role == .claudeCodeSession(origin: .vscode))  // beats the extension-host rule
        #expect(c[700]?.role == .claudeCodeSession(origin: .cli))  // version-named binary
        #expect(c[505]?.displayName == "Claude Code — proj")
        #expect(c[700]?.displayName == "Claude Code — cli-proj")
    }

    @Test func claudeDesktopMcpViaDisclaimer() throws {
        let c = try fixtureClassified()
        #expect(c[500]?.role == .claudeDesktopMain)
        #expect(c[502]?.displayName == "MCP: image-resolver-mcp")
        guard case .claudeDesktopMCP = c[502]?.role else { Issue.record("not MCP"); return }
        #expect(c[502]?.parentGroupPid == 500)
        #expect(c[503]?.displayName == "MCP: image-resolver-mcp")  // wrapped process joins its wrapper
        #expect(c[503]?.parentGroupPid == 502)
        #expect(c[504]?.role == .claudeDesktopHelper(kind: "disclaimer"))  // wraps a session, not an MCP
        #expect(c[501]?.role == .claudeDesktopHelper(kind: "Renderer"))
        #expect(c[508]?.role == .claudeDesktopHelper(kind: "Audio service"))
    }

    @Test func sessionChildrenNestUnderSession() throws {
        let c = try fixtureClassified()
        #expect(c[506]?.role == .claudeSessionChild)
        #expect(c[506]?.parentGroupPid == 505)
        #expect(c[507]?.role == .claudeSessionChild)  // grandchildren too
        #expect(c[507]?.parentGroupPid == 505)
        #expect(c[601]?.role == .claudeSessionChild)
        #expect(c[701]?.parentGroupPid == 700)
    }

    @Test func cursorAndBraveClassifiedByFamilyWithAppName() throws {
        let c = try fixtureClassified()
        #expect(c[202]?.role == .vscodeLanguageServer(extensionId: "ms-python.vscode-pylance"))
        #expect(c[202]?.appName == "Cursor")
        #expect(c[202]?.family == .vscode)
        #expect(c[301]?.role == .chromeRenderer)
        #expect(c[301]?.appName == "Brave Browser")
        #expect(c[301]?.family == .chrome)
    }

    @Test func chromeHelpersGoByTypeNotName() throws {
        let c = try fixtureClassified()
        #expect(c[400]?.role == .chromeBrowser)
        #expect(c[401]?.role == .chromeRenderer)  // "Aperitif Renderer" helper name
        #expect(c[402]?.role == .chromeGPU)  // "Aperitif" helper name
        #expect(c[403]?.role == .chromeUtility)
        #expect(c[403]?.displayName == "Network service")
        #expect(c[404]?.role == .chromeOther)
        #expect(c[410]?.role == .chromeBrowser)  // main process run from a code_sign_clone ".app.bundle"
        #expect(c[410]?.appName == "Google Chrome")
        #expect(c[401]?.appName == "Google Chrome")
    }

    @Test func unknownIsOther() throws {
        let c = try fixtureClassified()
        #expect(c[800]?.role == .other)
        #expect(c[800]?.family == .other)
        #expect(c[800]?.displayName == "Finder")
        #expect(c[800]?.parentGroupPid == nil)
    }
}
