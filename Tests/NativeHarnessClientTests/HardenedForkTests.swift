import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

/// The hardened fork's changes to upstream Yardlet: each risky default is off, and each check holds.
@MainActor
final class HardenedForkTests: XCTestCase {
    // MARK: Remote

    func testAnAccountGrantNeverEnrollsADeviceWithoutApprovalOnThisMac() {
        XCTAssertFalse(RemoteServer.acceptsAccountGrants)
        XCTAssertFalse(RemoteControlService.requestsAccountGrants)
    }

    // MARK: Claude Code bypass

    func testOnlyALaunchInTheBypassMayEnterIt() {
        for mode in ClaudePermissionMode.selectable {
            let arguments = ClaudeProcessTransport.arguments(for: ClaudeLaunchConfiguration(
                providerSessionID: "session-1", workspaceURL: URL(filePath: "/tmp/workspace"),
                resumesExistingSession: false, permissionMode: mode))
            XCTAssertEqual(arguments.contains("--allow-dangerously-skip-permissions"), mode == "bypassPermissions", mode)
            XCTAssertFalse(arguments.contains("--dangerously-skip-permissions"), mode)
        }
    }

    func testARunningTaskCannotBeSwitchedIntoTheBypass() async throws {
        let transport = FakeClaudeTransport()
        let adapter = ClaudeAdapter(executableURL: URL(filePath: "/tmp/fake-claude"), transportFactory: { _ in transport })
        let handle = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: UUID(), workspaceURL: URL(filePath: "/tmp/workspace"), initialPrompt: nil))
        do {
            _ = try await adapter.setProviderOption(id: "permissionMode", value: "bypassPermissions", in: handle)
            XCTFail("A task launched in Manual entered the bypass")
        } catch HarnessAdapterError.capabilityUnavailable {}
        let requests = await transport.requestedValues
        XCTAssertFalse(requests.contains { $0["request"]?["subtype"]?.stringValue == "set_permission_mode" },
                       "Nothing reached the CLI")
        // Other modes still switch.
        _ = try await adapter.setProviderOption(id: "permissionMode", value: "acceptEdits", in: handle)
        await adapter.close(handle)
    }

    // MARK: Browser, connectors, reports

    func testAddressFieldSuggestionsStartOff() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "HardenedForkTests-\(UUID().uuidString)"))
        XCTAssertFalse(SearchSuggestionPreference.isOn(in: defaults))
        defaults.set(true, forKey: SearchSuggestionPreference.key)
        XCTAssertTrue(SearchSuggestionPreference.isOn(in: defaults))
    }

    func testGitHubSignInAsksForNoWorkflowScope() {
        XCTAssertFalse(GitHubDeviceSignIn.scope.contains("workflow"))
    }

    func testAProblemReportCarriesNoErrorMessage() throws {
        let facts = ProblemReport.Facts(yardlet: "0.11.21 (1)", macOS: "macOS 27.0", isAppleSilicon: true,
                                        agents: [.init(name: "Claude Code", version: "2.1.0")])
        let url = ProblemReport.url(facts: facts, problem: .init(harness: "Claude Code", message: "secret-value token=abc"),
                                    redaction: .init(homePath: "/Users/someone", userNames: []))
        XCTAssertFalse(url.absoluteString.contains("secret"), url.absoluteString)
        XCTAssertFalse(url.absoluteString.contains("what-happened"), url.absoluteString)
    }

    func testAConnectorTokenStaysWithItsOrigin() throws {
        var request = URLRequest(url: try XCTUnwrap(URL(string: "https://mcp.example.com/next")))
        request.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        let origin = try XCTUnwrap(URL(string: "https://mcp.example.com/mcp"))
        XCTAssertEqual(CrossOriginRedirectGuard.redirect(request, from: origin).value(forHTTPHeaderField: "Authorization"),
                       "Bearer t", "Same origin keeps it")
        for other in ["https://evil.example.net/mcp", "http://mcp.example.com/mcp", "https://mcp.example.com:8443/mcp"] {
            XCTAssertNil(CrossOriginRedirectGuard.redirect(request, from: try XCTUnwrap(URL(string: other)))
                .value(forHTTPHeaderField: "Authorization"), other)
        }
        XCTAssertNil(CrossOriginRedirectGuard.redirect(request, from: nil).value(forHTTPHeaderField: "Authorization"))
    }
}
