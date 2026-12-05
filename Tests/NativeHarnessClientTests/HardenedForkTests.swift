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

    // MARK: Claude app sessions by repository

    func testARepositoryIsFoundAboveItsSubfolderButNotAtHome() {
        let home = URL(filePath: "/Users/someone")
        let repo = "/Users/someone/w/Tofuli"
        func exists(_ path: String) -> Bool { path == repo + "/.git" || path == "/Users/someone/.git" }
        XCTAssertEqual(GitRepositoryRoot.of(URL(filePath: repo + "/COO"), home: home, exists: exists)?.path(percentEncoded: false),
                       repo + "/")
        XCTAssertEqual(GitRepositoryRoot.of(URL(filePath: repo), home: home, exists: exists)?.path(percentEncoded: false), repo + "/")
        XCTAssertNil(GitRepositoryRoot.of(URL(filePath: "/Users/someone/w/loose"), home: home, exists: exists),
                     "A repository at home takes in nothing")
        XCTAssertNil(GitRepositoryRoot.of(URL(filePath: "/opt/elsewhere"), home: home, exists: { _ in true }))
    }

    func testAConversationInARepositorysSubfolderJoinsTheRepositorysProject() {
        let home = URL(filePath: "/Users/someone")
        let repo = URL(filePath: "/Users/someone/w/Tofuli", directoryHint: .isDirectory)
        let repositoryRoot: (URL) -> URL? = { folder in
            PathRules.current.isInside(folder, folder: repo) ? repo : nil
        }
        func conversation(_ path: String) -> ImportableConversation {
            ImportableConversation(harness: .claudeCode, providerSessionID: UUID().uuidString.lowercased(), title: "t",
                                   workspaceURL: URL(filePath: path, directoryHint: .isDirectory),
                                   updatedAt: Date(), isOpenElsewhere: false)
        }
        XCTAssertEqual(ConversationImportPlacement.of(conversation("/Users/someone/w/Tofuli/COO"), home: home,
                                                      repositoryRoot: repositoryRoot), .project(root: repo))
        XCTAssertEqual(ConversationImportPlacement.of(conversation("/Users/someone/w/Tofuli/CTO"), home: home,
                                                      enclosingRoots: [URL(filePath: "/Users/someone/w/Tofuli/CTO")],
                                                      repositoryRoot: repositoryRoot), .project(root: repo),
                       "Its own folder in the same import does not make a project of it")
        XCTAssertEqual(ConversationImportPlacement.of(conversation("/Users/someone/w/Tofuli"), home: home,
                                                      repositoryRoot: repositoryRoot), .project(root: repo))
        XCTAssertEqual(ConversationImportPlacement.of(conversation("/Users/someone/w/Tofuli/COO"), home: home,
                                                      hiddenProjectRoots: [repo], repositoryRoot: repositoryRoot),
                       .project(root: URL(filePath: "/Users/someone/w/Tofuli/COO", directoryHint: .isDirectory)),
                       "A hidden repository project is not taken")
        XCTAssertEqual(ConversationImportPlacement.of(conversation("/Users/someone/w/Other/app"), home: home,
                                                      repositoryRoot: repositoryRoot),
                       .project(root: URL(filePath: "/Users/someone/w/Other/app", directoryHint: .isDirectory)),
                       "Outside a repository, the folder itself")
    }

    // MARK: Claude app scheduled runs

    func testTheCatalogReadsAScheduledRun() throws {
        let data = Data(#"""
        {"sessionId": "local_1", "cliSessionId": "11111111-2222-4333-8444-555555555555", "cwd": "/tmp/w",
         "scheduledTaskId": "familion-coo-daily-brief", "createdAt": 1796031674654}
        """#.utf8)
        let session = try XCTUnwrap(ClaudeDesktopSessionCatalog.session(from: data))
        XCTAssertEqual(session.scheduledTaskID, "familion-coo-daily-brief")
        XCTAssertEqual(session.createdAt, Date(timeIntervalSince1970: 1_796_031_674.654))
    }

    func testTheSchedulesListEachScheduleWithItsRunsLatestFirst() {
        func task(_ provider: String, harness: HarnessKind = .claudeCode) -> SessionRecord {
            SessionRecord(harness: harness, workspaceURL: URL(filePath: "/tmp"), runtimeExecutableURL: URL(filePath: "/tmp/c"),
                          title: provider, providerSessionID: provider)
        }
        let old = task("old"), new = task("new"), once = task("once"), mine = task("mine"), codex = task("cx", harness: .codex)
        func run(_ schedule: String, _ day: Double) -> ScheduledRunGrouping.Run {
            .init(scheduledTaskID: schedule, createdAt: Date(timeIntervalSince1970: day * 86_400))
        }
        let runs = ["old": run("brief", 1), "new": run("brief", 2), "once": run("read", 3), "cx": run("brief", 4)]
        let schedules = ScheduledRunGrouping.schedules(runs: runs, sessions: [old, new, once, mine, codex])
        XCTAssertEqual(schedules.schedules.map(\.id), ["brief", "read"])
        XCTAssertEqual(schedules.schedules.first?.runTaskIDs, [new.id, old.id], "Latest first; a Codex task is no Claude run")
        XCTAssertEqual(schedules.runTaskIDs, [old.id, new.id, once.id], "The person's own task stays in the task list")
    }

    func testRunsNestedUnderTheirScheduleGoBackToTheTopLevel() {
        func task(_ provider: String, parent: UUID? = nil, detached: Bool = false) -> SessionRecord {
            SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"), runtimeExecutableURL: URL(filePath: "/tmp/c"),
                          title: provider, providerSessionID: provider, parentTaskID: parent, isLineageDetached: detached)
        }
        let latest = task("latest"), person = task("person")
        let earlier = task("earlier", parent: latest.id)
        let placed = task("placed", parent: latest.id, detached: true)
        let started = task("started", parent: person.id)
        let other = task("other", parent: latest.id)
        let runs: [String: ScheduledRunGrouping.Run] = [
            "latest": .init(scheduledTaskID: "brief", createdAt: nil), "earlier": .init(scheduledTaskID: "brief", createdAt: nil),
            "placed": .init(scheduledTaskID: "brief", createdAt: nil), "started": .init(scheduledTaskID: "brief", createdAt: nil),
            "other": .init(scheduledTaskID: "watch", createdAt: nil),
        ]
        let moves = ScheduledRunGrouping.unnesting(runs: runs, sessions: [latest, person, earlier, placed, started, other])
        XCTAssertEqual(moves.count, 1)
        XCTAssertEqual(moves[earlier.id], .some(nil), "An earlier run nested under its schedule's run goes back to the top level")
        XCTAssertNil(moves[placed.id], "A run the person placed keeps its place")
        XCTAssertNil(moves[started.id], "A run another session started keeps its lineage")
        XCTAssertNil(moves[other.id], "A run under another schedule's run is not this rule's")
    }

    // MARK: Claude SendMessage to an idle Yardlet task

    func testTheCLIsNotReachableResultIsRecognized() {
        XCTAssertTrue(AppModel.isUnreachablePeerResult(
            #"{"success":false,"message":"No agent named 'Familion CTO' is reachable.\nUse ListAgents to see everyone you can message."}"#))
        XCTAssertFalse(AppModel.isUnreachablePeerResult(
            #"{"success":true,"message":"“Hi” → Familion CTO (another Claude session on this machine)","msg_id":"x"}"#))
        XCTAssertFalse(AppModel.isUnreachablePeerResult(#"{"success":false,"message":"Message too long"}"#))
        XCTAssertFalse(AppModel.isUnreachablePeerResult("No agent named 'x' is reachable"), "Only the CLI's JSON result")
        XCTAssertFalse(AppModel.isUnreachablePeerResult(nil))
    }

    func testASendMessageCallKeepsWhomItNamedAndWhatItSent() {
        let input: JSONValue = .object(["to": .string(" Familion CTO "), "summary": .string("s"), "message": .string("Hello")])
        XCTAssertEqual(ClaudeEventProjector.peerMessage(toolName: "SendMessage", input: input),
                       HarnessPeerMessage(to: "Familion CTO", message: "Hello"))
        XCTAssertNil(ClaudeEventProjector.peerMessage(toolName: "Bash", input: input))
        XCTAssertNil(ClaudeEventProjector.peerMessage(toolName: "SendMessage", input: .object(["to": .string("x")])))
    }

    func testYardletsOwnMessageReadsAsYardletsAndNotThePersons() throws {
        let receiver = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"),
                                     runtimeExecutableURL: URL(filePath: "/tmp/c"), title: "Familion COO")
        let text = TaskMessage(senderID: TaskMessage.yardletSenderID, senderName: "Yardlet", body: "Delivered.")
            .text(for: receiver)
        XCTAssertTrue(text.contains("Sent by Yardlet itself, not a task"), text)
        let read = try XCTUnwrap(TaskMessage.parse(text))
        XCTAssertEqual(read.relation, .yardlet)
        XCTAssertEqual(read.senderLabel, L10n.format("Sent from %@", "Yardlet"))
    }

    func testAMessageGoesOnlyToTheOneTaskOfThatNameInTheSendersProject() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-relay-\(UUID().uuidString)")
        let other = FileManager.default.temporaryDirectory.appending(path: "yardlet-relay-other-\(UUID().uuidString)")
        for folder in [root, other] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        addTeardownBlock { for folder in [root, other] { try? FileManager.default.removeItem(at: folder) } }
        func task(_ title: String, in folder: URL) -> SessionRecord {
            SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/c"), title: title)
        }
        let coo = task("Familion COO", in: root), cto = task("Familion  CTO", in: root)
        let elsewhere = task("Familion CMO", in: other)
        let model = AppModel(store: SessionStore(sessions: [coo, cto, elsewhere]),
                             runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false), restoresIndexOnLaunch: false)
        model.projects.ensureProject(forRoot: root, name: "Familion")
        model.projects.ensureProject(forRoot: other, name: "Other")
        XCTAssertEqual(model.peerMessageTarget(named: "familion cto", from: coo)?.id, cto.id, "By its registered name")
        XCTAssertNil(model.peerMessageTarget(named: "Familion CMO", from: coo), "Another project's task is not reached")
        XCTAssertNil(model.peerMessageTarget(named: "Familion COO", from: coo), "Nor the sender itself")
        XCTAssertNil(model.peerMessageTarget(named: "Nobody", from: coo))
    }

    /// The live stream's own path: the call's frame, then its result's, through the session projection (which merges the
    /// result into the call), keep whom the call named and the CLI's refusal, as CDO's call of 2026-12-05 had them.
    func testAnUnreachableSendMessageKeepsItsTargetThroughTheLiveStream() throws {
        func frame(_ json: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) }
        var projection = ClaudeSessionProjection()
        _ = projection.payloads(from: try frame(#"""
            {"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_1","name":"SendMessage",
             "input":{"to":"Familion COO","summary":"Ping COO","message":"CDO done: group names."}}]}}
            """#))
        let completed = projection.payloads(from: try frame(#"""
            {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_1","content":[{"type":"text",
             "text":"{\"success\":false,\"message\":\"No agent named 'Familion COO' is reachable. Did you mean: Familion CMO, Familion CTO?\\nUse ListAgents to see everyone you can message.\"}"}]}]},
             "tool_use_result":{"success":false,"message":"No agent named 'Familion COO' is reachable."}}
            """#)).compactMap { payload -> HarnessActivity? in
            if case let .activityCompleted(activity) = payload { return activity }
            return nil
        }
        let activity = try XCTUnwrap(completed.first)
        XCTAssertEqual(activity.peerMessage, HarnessPeerMessage(to: "Familion COO", message: "CDO done: group names."))
        XCTAssertTrue(AppModel.isUnreachablePeerResult(activity.output), activity.output ?? "nil")
    }

    /// The address a session's message came from names its CLI's process; once that process has ended, the CLI answers
    /// ENOENT, as the CTO's message to the CQO's old address had it on 2026-12-05.
    func testAMessageToAnEndedSessionsAddressGoesToTheTaskThatProcessWasFor() throws {
        XCTAssertTrue(AppModel.isUnreachablePeerResult(#"{"success":false,"message":"Failed to send to uds:/tmp/cc-socks/58688.sock: ENOENT: no such file or directory, lstat '/tmp/cc-socks/58688.sock'"}"#))
        XCTAssertFalse(AppModel.isUnreachablePeerResult(#"{"success":true,"message":"“Hi” → uds:/tmp/cc-socks/58733.sock; in that session's inbox"}"#))
        XCTAssertEqual(AppModel.processID(inPeerAddress: "uds:/tmp/cc-socks/58688.sock"), 58688)
        XCTAssertNil(AppModel.processID(inPeerAddress: "Familion CQO"))
        XCTAssertNil(AppModel.processID(inPeerAddress: "uds:/tmp/cc-socks/abc.sock"))

        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-relay-uds-\(UUID().uuidString)")
        let other = FileManager.default.temporaryDirectory.appending(path: "yardlet-relay-uds-other-\(UUID().uuidString)")
        for folder in [root, other] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        addTeardownBlock { for folder in [root, other] { try? FileManager.default.removeItem(at: folder) } }
        func task(_ title: String, in folder: URL) -> SessionRecord {
            SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/c"), title: title)
        }
        let cto = task("Familion CTO", in: root), cqo = task("Familion CQO", in: root), elsewhere = task("Other", in: other)
        let model = AppModel(store: SessionStore(sessions: [cto, cqo, elsewhere]),
                             runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false), restoresIndexOnLaunch: false)
        model.projects.ensureProject(forRoot: root, name: "Familion")
        model.projects.ensureProject(forRoot: other, name: "Other")
        let owners: [Int32: TaskResourceOwner] = [58688: .task(cqo.id), 100: .task(elsewhere.id), 200: .task(cto.id)]
        XCTAssertEqual(model.peerMessageTarget(named: "uds:/tmp/cc-socks/58688.sock", from: cto,
                                               processOwner: { owners[$0] })?.id, cqo.id)
        XCTAssertNil(model.peerMessageTarget(named: "uds:/tmp/cc-socks/100.sock", from: cto, processOwner: { owners[$0] }),
                     "Another project's task is not reached")
        XCTAssertNil(model.peerMessageTarget(named: "uds:/tmp/cc-socks/200.sock", from: cto, processOwner: { owners[$0] }),
                     "Nor the sender's own process")
        XCTAssertNil(model.peerMessageTarget(named: "uds:/tmp/cc-socks/999.sock", from: cto, processOwner: { owners[$0] }),
                     "Nor a process Yardlet did not start")

        // The registry still names a process's task after it ended.
        let registry = TaskProcessRegistry()
        registry.register(4242, owner: .task(cqo.id))
        registry.unregister(4242, owner: .task(cqo.id))
        XCTAssertNil(registry.registered[4242])
        XCTAssertEqual(registry.owner(ofProcess: 4242), .task(cqo.id))
    }

    /// An address from before Yardlet restarted names no process it knows of; the sender's own conversation still pairs
    /// it with a name, as a line of the CTO's file of 2026-12-05 does.
    func testAnAddressIsNamedByTheLatestMessageThatCameFromIt() {
        let file = #"""
            {"type":"user","message":{"role":"user","content":"Another Claude session sent a message:\n<cross-session-message from=\"uds:/tmp/cc-socks/58733.sock\" from-name=\"Familion Designer\" from-mode=\"bypass\">\nOld name"}}
            {"type":"user","message":{"role":"user","content":"Another Claude session sent a message:\n<cross-session-message from=\"uds:/tmp/cc-socks/58733.sock\" from-name=\"Familion CDO\" from-mode=\"bypass\">\nCDO on the words"}}
            {"type":"user","message":{"role":"user","content":"Another Claude session sent a message:\n<cross-session-message from=\"uds:/tmp/cc-socks/45429.sock\" from-name=\"Familion CMO\">\nCMO"}}
            """#
        XCTAssertEqual(AppModel.peerName(forAddress: "uds:/tmp/cc-socks/58733.sock", inTranscript: file), "Familion CDO",
                       "The latest name the address went by")
        XCTAssertEqual(AppModel.peerName(forAddress: "uds:/tmp/cc-socks/45429.sock", inTranscript: file), "Familion CMO")
        XCTAssertNil(AppModel.peerName(forAddress: "uds:/tmp/cc-socks/5873.sock", inTranscript: file), "Not a prefix of another")
        XCTAssertEqual(AppModel.peerName(forAddress: "uds:/tmp/cc-socks/1.sock",
                                         inTranscript: #"<cross-session-message from="uds:/tmp/cc-socks/1.sock" from-name="A B">"#),
                       "A B", "Unescaped too")
    }
}
