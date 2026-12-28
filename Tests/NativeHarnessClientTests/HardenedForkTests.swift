import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
final class HardenedForkTests: XCTestCase {

    func testAnAccountGrantNeverEnrollsADeviceWithoutApprovalOnThisMac() {
        XCTAssertFalse(RemoteServer.acceptsAccountGrants)
        XCTAssertFalse(RemoteControlService.requestsAccountGrants)
    }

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
        _ = try await adapter.setProviderOption(id: "permissionMode", value: "acceptEdits", in: handle)
        await adapter.close(handle)
    }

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
        let facts = ProblemReport.Facts(yardlet: "0.11.21 (1)", system: "macOS 27.0 (Apple silicon)",
                                        agents: [.init(name: "Claude Code", version: "2.1.0")])
        let url = ProblemReport.url(facts: facts, problem: .init(harness: "Claude Code", message: "secret-value token=abc"),
                                    redaction: .init(homePath: "/Users/someone", userNames: []))
        XCTAssertFalse(url.absoluteString.contains("secret"), url.absoluteString)
        XCTAssertFalse(url.absoluteString.contains("what-happened"), url.absoluteString)
    }

    func testNoConversationArchiveIsKept() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "no-archive-\(UUID().uuidString)")
        XCTAssertNil(ConversationArchiveCoordinator.savedStore(in: folder))
        let task = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"),
                                 runtimeExecutableURL: URL(filePath: "/tmp/c"), title: "Acme CTO")
        let entry = TranscriptEntry(content: .user(text: "Ship it"))
        let model = AppModel(store: SessionStore(sessions: [task]),
                             runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false),
                             initialTranscripts: [task.id: [entry]], restoresIndexOnLaunch: false)
        model.store.selectedSessionID = task.id
        model.syncTranscriptToArchive([entry], change: nil, for: task.id)
        await model.flushConversationArchive()
        XCTAssertFalse(model.conversationArchive.isOn)
        let stored = try await model.conversationArchive.store.isTaskEnrolled(task.id)
        XCTAssertFalse(stored, "An opened task's messages are not copied, in memory either")
        XCTAssertFalse(ContextBundleBuilder.build(from: [entry]).renderedText.contains("archive"),
                       "An agent is not told of an archive that is not there")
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

    func testARepositoryIsFoundAboveItsSubfolderButNotAtHome() {
        let home = URL(filePath: "/Users/someone")
        let repo = "/Users/someone/w/Acme"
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
        let repo = URL(filePath: "/Users/someone/w/Acme", directoryHint: .isDirectory)
        let repositoryRoot: (URL) -> URL? = { folder in
            PathRules.current.isInside(folder, folder: repo) ? repo : nil
        }
        func conversation(_ path: String) -> ImportableConversation {
            ImportableConversation(harness: .claudeCode, providerSessionID: UUID().uuidString.lowercased(), title: "t",
                                   workspaceURL: URL(filePath: path, directoryHint: .isDirectory),
                                   updatedAt: Date(), isOpenElsewhere: false)
        }
        XCTAssertEqual(ConversationImportPlacement.of(conversation("/Users/someone/w/Acme/COO"), home: home,
                                                      repositoryRoot: repositoryRoot), .project(root: repo))
        XCTAssertEqual(ConversationImportPlacement.of(conversation("/Users/someone/w/Acme/CTO"), home: home,
                                                      enclosingRoots: [URL(filePath: "/Users/someone/w/Acme/CTO")],
                                                      repositoryRoot: repositoryRoot), .project(root: repo),
                       "Its own folder in the same import does not make a project of it")
        XCTAssertEqual(ConversationImportPlacement.of(conversation("/Users/someone/w/Acme"), home: home,
                                                      repositoryRoot: repositoryRoot), .project(root: repo))
        XCTAssertEqual(ConversationImportPlacement.of(conversation("/Users/someone/w/Acme/COO"), home: home,
                                                      hiddenProjectRoots: [repo], repositoryRoot: repositoryRoot),
                       .project(root: URL(filePath: "/Users/someone/w/Acme/COO", directoryHint: .isDirectory)),
                       "A hidden repository project is not taken")
        XCTAssertEqual(ConversationImportPlacement.of(conversation("/Users/someone/w/Other/app"), home: home,
                                                      repositoryRoot: repositoryRoot),
                       .project(root: URL(filePath: "/Users/someone/w/Other/app", directoryHint: .isDirectory)),
                       "Outside a repository, the folder itself")
    }

    func testTheCatalogReadsAScheduledRun() throws {
        let data = Data(#"""
        {"sessionId": "local_1", "cliSessionId": "11111111-2222-4333-8444-555555555555", "cwd": "/tmp/w",
         "scheduledTaskId": "globex-coo-daily-brief", "createdAt": 1796031674654}
        """#.utf8)
        let session = try XCTUnwrap(ClaudeDesktopSessionCatalog.session(from: data))
        XCTAssertEqual(session.scheduledTaskID, "globex-coo-daily-brief")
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

    func testTheCLIsNotReachableResultIsRecognized() {
        XCTAssertTrue(AppModel.isUnreachablePeerResult(
            #"{"success":false,"message":"No agent named 'Globex CTO' is reachable.\nUse ListAgents to see everyone you can message."}"#))
        XCTAssertFalse(AppModel.isUnreachablePeerResult(
            #"{"success":true,"message":"“Hi” → Globex CTO (another Claude session on this machine)","msg_id":"x"}"#))
        XCTAssertFalse(AppModel.isUnreachablePeerResult(#"{"success":false,"message":"Message too long"}"#))
        XCTAssertFalse(AppModel.isUnreachablePeerResult("No agent named 'x' is reachable"), "Only the CLI's JSON result")
        XCTAssertFalse(AppModel.isUnreachablePeerResult(nil))
    }

    func testASendMessageCallKeepsWhomItNamedAndWhatItSent() {
        let input: JSONValue = .object(["to": .string(" Globex CTO "), "summary": .string("s"), "message": .string("Hello")])
        XCTAssertEqual(ClaudeEventProjector.peerMessage(toolName: "SendMessage", input: input),
                       HarnessPeerMessage(to: "Globex CTO", message: "Hello"))
        XCTAssertNil(ClaudeEventProjector.peerMessage(toolName: "Bash", input: input))
        XCTAssertNil(ClaudeEventProjector.peerMessage(toolName: "SendMessage", input: .object(["to": .string("x")])))
    }

    func testYardletsOwnMessageReadsAsYardletsAndNotThePersons() throws {
        let receiver = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"),
                                     runtimeExecutableURL: URL(filePath: "/tmp/c"), title: "Globex COO")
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
        let coo = task("Globex COO", in: root), cto = task("Globex  CTO", in: root)
        let elsewhere = task("Globex CMO", in: other)
        let model = AppModel(store: SessionStore(sessions: [coo, cto, elsewhere]),
                             runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false), restoresIndexOnLaunch: false)
        model.projects.ensureProject(forRoot: root, name: "Globex")
        model.projects.ensureProject(forRoot: other, name: "Other")
        XCTAssertEqual(model.peerMessageTarget(named: "globex cto", from: coo)?.id, cto.id, "By its registered name")
        XCTAssertNil(model.peerMessageTarget(named: "Globex CMO", from: coo), "Another project's task is not reached")
        XCTAssertNil(model.peerMessageTarget(named: "Globex COO", from: coo), "Nor the sender itself")
        XCTAssertNil(model.peerMessageTarget(named: "Nobody", from: coo))
    }

    func testAnUnreachableSendMessageKeepsItsTargetThroughTheLiveStream() throws {
        func frame(_ json: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) }
        var projection = ClaudeSessionProjection()
        _ = projection.payloads(from: try frame(#"""
            {"type":"assistant","message":{"content":[{"type":"tool_use","id":"toolu_1","name":"SendMessage",
             "input":{"to":"Globex COO","summary":"Ping COO","message":"CDO done: group names."}}]}}
            """#))
        let completed = projection.payloads(from: try frame(#"""
            {"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"toolu_1","content":[{"type":"text",
             "text":"{\"success\":false,\"message\":\"No agent named 'Globex COO' is reachable. Did you mean: Globex CMO, Globex CTO?\\nUse ListAgents to see everyone you can message.\"}"}]}]},
             "tool_use_result":{"success":false,"message":"No agent named 'Globex COO' is reachable."}}
            """#)).compactMap { payload -> HarnessActivity? in
            if case let .activityCompleted(activity) = payload { return activity }
            return nil
        }
        let activity = try XCTUnwrap(completed.first)
        XCTAssertEqual(activity.peerMessage, HarnessPeerMessage(to: "Globex COO", message: "CDO done: group names."))
        XCTAssertTrue(AppModel.isUnreachablePeerResult(activity.output), activity.output ?? "nil")
    }

    func testAMessageToAnEndedSessionsAddressGoesToTheTaskThatProcessWasFor() throws {
        XCTAssertTrue(AppModel.isUnreachablePeerResult(#"{"success":false,"message":"Failed to send to uds:/tmp/cc-socks/58688.sock: ENOENT: no such file or directory, lstat '/tmp/cc-socks/58688.sock'"}"#))
        XCTAssertFalse(AppModel.isUnreachablePeerResult(#"{"success":true,"message":"“Hi” → uds:/tmp/cc-socks/58733.sock; in that session's inbox"}"#))
        XCTAssertEqual(AppModel.processID(inPeerAddress: "uds:/tmp/cc-socks/58688.sock"), 58688)
        XCTAssertNil(AppModel.processID(inPeerAddress: "Globex CQO"))
        XCTAssertNil(AppModel.processID(inPeerAddress: "uds:/tmp/cc-socks/abc.sock"))

        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-relay-uds-\(UUID().uuidString)")
        let other = FileManager.default.temporaryDirectory.appending(path: "yardlet-relay-uds-other-\(UUID().uuidString)")
        for folder in [root, other] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        addTeardownBlock { for folder in [root, other] { try? FileManager.default.removeItem(at: folder) } }
        func task(_ title: String, in folder: URL) -> SessionRecord {
            SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: URL(filePath: "/tmp/c"), title: title)
        }
        let cto = task("Globex CTO", in: root), cqo = task("Globex CQO", in: root), elsewhere = task("Other", in: other)
        let model = AppModel(store: SessionStore(sessions: [cto, cqo, elsewhere]),
                             runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false), restoresIndexOnLaunch: false)
        model.projects.ensureProject(forRoot: root, name: "Globex")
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

        let registry = TaskProcessRegistry()
        registry.register(4242, owner: .task(cqo.id))
        registry.unregister(4242, owner: .task(cqo.id))
        XCTAssertNil(registry.registered[4242])
        XCTAssertEqual(registry.owner(ofProcess: 4242), .task(cqo.id))
    }

    func testAnAddressIsNamedByTheLatestMessageThatCameFromIt() {
        let file = #"""
            {"type":"user","message":{"role":"user","content":"Another Claude session sent a message:\n<cross-session-message from=\"uds:/tmp/cc-socks/58733.sock\" from-name=\"Globex Designer\" from-mode=\"bypass\">\nOld name"}}
            {"type":"user","message":{"role":"user","content":"Another Claude session sent a message:\n<cross-session-message from=\"uds:/tmp/cc-socks/58733.sock\" from-name=\"Globex CDO\" from-mode=\"bypass\">\nCDO on the words"}}
            {"type":"user","message":{"role":"user","content":"Another Claude session sent a message:\n<cross-session-message from=\"uds:/tmp/cc-socks/45429.sock\" from-name=\"Globex CMO\">\nCMO"}}
            """#
        XCTAssertEqual(AppModel.peerName(forAddress: "uds:/tmp/cc-socks/58733.sock", inTranscript: file), "Globex CDO",
                       "The latest name the address went by")
        XCTAssertEqual(AppModel.peerName(forAddress: "uds:/tmp/cc-socks/45429.sock", inTranscript: file), "Globex CMO")
        XCTAssertNil(AppModel.peerName(forAddress: "uds:/tmp/cc-socks/5873.sock", inTranscript: file), "Not a prefix of another")
        XCTAssertEqual(AppModel.peerName(forAddress: "uds:/tmp/cc-socks/1.sock",
                                         inTranscript: #"<cross-session-message from="uds:/tmp/cc-socks/1.sock" from-name="A B">"#),
                       "A B", "Unescaped too")
    }

    func testTheCatalogReadsWhenATurnEndedAndWhetherItAsks() throws {
        let data = Data(#"""
        {"cliSessionId": "11111111-2222-4333-8444-555555555555", "cwd": "/tmp/w", "lastActivityAt": 1797261407233,
         "lastTurnEdgeAt": 1797261407237, "standingAsk": {"at": 1797261407237}}
        """#.utf8)
        let session = try XCTUnwrap(ClaudeDesktopSessionCatalog.session(from: data))
        XCTAssertEqual(session.lastTurnEndedAt, Date(timeIntervalSince1970: 1_797_261_407.237))
        XCTAssertTrue(session.waitsOnPerson)
        let answered = try XCTUnwrap(ClaudeDesktopSessionCatalog.session(from: Data(#"""
        {"cliSessionId": "11111111-2222-4333-8444-555555555555", "cwd": "/tmp/w", "standingAsk": null}
        """#.utf8)))
        XCTAssertFalse(answered.waitsOnPerson)
        let summaryAsks = try XCTUnwrap(ClaudeDesktopSessionCatalog.session(from: Data(#"""
        {"cliSessionId": "11111111-2222-4333-8444-555555555555", "cwd": "/tmp/w", "lastAssistantUuid": "a2",
         "postTurnSummary": {"status_category": "blocked", "asks_user": true}, "postTurnSummaryFor": "a2"}
        """#.utf8)))
        XCTAssertTrue(summaryAsks.waitsOnPerson, "The summary of the latest turn asks the person")
        let earlierSummary = try XCTUnwrap(ClaudeDesktopSessionCatalog.session(from: Data(#"""
        {"cliSessionId": "11111111-2222-4333-8444-555555555555", "cwd": "/tmp/w", "lastAssistantUuid": "a3",
         "postTurnSummary": {"status_category": "blocked", "asks_user": true}, "postTurnSummaryFor": "a2"}
        """#.utf8)))
        XCTAssertFalse(earlierSummary.waitsOnPerson, "A summary of an earlier turn says nothing of the latest")
        func waits(_ category: String, asks: Bool, wrapUp: String? = nil) throws -> Bool {
            let wrap = wrapUp.map { #", "turnWrapUp": \#($0)"# } ?? ""
            return try XCTUnwrap(ClaudeDesktopSessionCatalog.session(from: Data(#"""
            {"cliSessionId": "11111111-2222-4333-8444-555555555555", "cwd": "/tmp/w", "lastAssistantUuid": "a2",
             "postTurnSummary": {"status_category": "\#(category)", "asks_user": \#(asks)}, "postTurnSummaryFor": "a2"\#(wrap)}
            """#.utf8))).waitsOnPerson
        }
        let done = #"{"description": "The roll-up is written."}"#
        let question = #"{"description": "Two ways to go.", "needsUser": "Which one?", "asksUser": true}"#
        XCTAssertFalse(try waits("completed", asks: true), "A finished turn waits on nobody")
        XCTAssertFalse(try waits("completed", asks: true, wrapUp: done))
        XCTAssertFalse(try waits("blocked", asks: true, wrapUp: done), "What the turn said of itself comes first")
        XCTAssertTrue(try waits("completed", asks: false, wrapUp: question))
        XCTAssertFalse(try waits("failed", asks: false, wrapUp: question))
        XCTAssertTrue(try waits("need_input", asks: true))
        XCTAssertFalse(try waits("blocked", asks: false))
    }

    func testAQuestionInADraftForSomeoneElseIsNotOneForThePerson() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-asks-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let workspace = URL(filePath: "/tmp/acme", directoryHint: .isDirectory)
        let conversation = "11111111-2222-4333-8444-555555555555"
        let desktop = folder.appending(path: "desktop/org/account")
        let projects = folder.appending(path: "config/projects")
            .appending(path: ClaudeConversationCatalog.projectFolderName(for: workspace))
        for created in [desktop, projects] {
            try FileManager.default.createDirectory(at: created, withIntermediateDirectories: true)
        }
        func waits(_ message: String, asking id: String = "a2", wrapUp: [String: Any]? = nil) throws -> Bool? {
            let line: [String: Any] = ["type": "assistant", "uuid": "a2",
                                       "message": ["content": [["type": "text", "text": message]]]]
            var transcript = try JSONSerialization.data(withJSONObject: line)
            transcript.append(Data("\n{\"type\":\"last-prompt\",\"leafUuid\":\"a2\"}\n".utf8))
            try transcript.write(to: projects.appending(path: conversation + ".jsonl"))
            var session: [String: Any] = [
                "cliSessionId": conversation, "cwd": workspace.path, "lastAssistantUuid": "a2",
                "standingAsk": ["at": 1_797_261_407_237, "id": id]]
            session["turnWrapUp"] = wrapUp
            try JSONSerialization.data(withJSONObject: session).write(to: desktop.appending(path: "local_a.json"))
            var reader = ClaudeAppActivityReader()
            return reader.read(root: folder.appending(path: "desktop"),
                               configDirectory: folder.appending(path: "config"), busy: [], unread: nil)[conversation]?
                .waitsOnPerson
        }
        let draft = "I'd put it this way:\n\n> The new plan is ready. What do you think?"
        XCTAssertEqual(try waits(draft), false)
        XCTAssertEqual(try waits("Send this:\n\n```\nCould you check it?\n```"), false)
        XCTAssertEqual(try waits(draft + "\n\nShall I send it?"), true)
        XCTAssertEqual(try waits("**Which one do you prefer?**\n\n" + draft), true)
        XCTAssertEqual(try waits("Say when to deploy."), true, "Without a quoted question the Claude app's word stands")
        XCTAssertEqual(try waits(draft, asking: "a1"), true, "The message that asks was not found")
        XCTAssertEqual(try waits(draft, wrapUp: ["needsUser": "Which one?", "asksUser": true]), true)
    }

    func testATurnTheClaudeAppRunsShowsTheRunningMark() {
        let task = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"),
                                 runtimeExecutableURL: URL(filePath: "/tmp/c"), title: "CTO")
        var detail = TaskAttentionDetail()
        detail.isRunningElsewhere = true
        XCTAssertEqual(SidebarTaskIndicatorProjection.status(of: task, detail: detail), .running)
        XCTAssertFalse(detail.leavesOnlyAResult)
    }

    func testTheClaudeAppsUnreadListFollowsTheTaskOnce() {
        func change(_ isUnread: Bool?, mirrored: Bool, isShown: Bool = false,
                    hasUnread: Bool = false) -> ClaudeAppActivity.ReadingChange? {
            ClaudeAppActivity.readingChange(ClaudeAppActivity(isUnread: isUnread), mirrored: mirrored, isShown: isShown,
                                            hasUnread: hasUnread)
        }
        XCTAssertEqual(change(true, mirrored: false), .unread(marksUnread: true))
        XCTAssertEqual(change(true, mirrored: false, isShown: true), .unread(marksUnread: false))
        XCTAssertNil(change(true, mirrored: true), "Read in Yardlet while still on the list stays read")
        XCTAssertEqual(change(false, mirrored: true, hasUnread: true), .readElsewhere)
        XCTAssertEqual(change(false, mirrored: true), .forget)
        XCTAssertNil(change(false, mirrored: false, hasUnread: true), "An unread of Yardlet's own stays")
        XCTAssertNil(change(nil, mirrored: true, hasUnread: true), "No list read: nothing changes")
        let seen = Date(timeIntervalSince1970: 1_000)
        let activity = ClaudeAppActivity(lastActivityAt: seen, turnEndedAt: seen)
        XCTAssertTrue(activity.describes(taskActivity: seen))
        XCTAssertFalse(activity.describes(taskActivity: seen.addingTimeInterval(60)), "A task Yardlet went on with is its own")
        XCTAssertTrue(ClaudeAppActivity(isWorking: true, lastActivityAt: seen).describes(taskActivity: seen.addingTimeInterval(60)),
                      "A turn the Claude app is running writes the conversation ahead of the app's own times")
    }

    func testTheClaudeAppsUnreadListIsReadFromItsStorage() throws {
        let key = [UInt8](ClaudeAppUnreadList.key)
        let value = [UInt8]([1]) + Array(#"{"state":{"unreadIds":["local_a","local_b","other"]},"version":0}"#.utf8)
        XCTAssertEqual(ClaudeAppUnreadList.unreadIDs(in: Data(value)), ["local_a", "local_b"])
        func varint(_ number: Int) -> [UInt8] {
            var bytes: [UInt8] = [], rest = number
            while rest >= 0x80 { bytes.append(UInt8(rest & 0x7f) | 0x80); rest >>= 7 }
            return bytes + [UInt8(rest)]
        }
        func little(_ number: UInt64, _ width: Int) -> [UInt8] { (0..<width).map { UInt8((number >> (8 * UInt64($0))) & 0xff) } }
        let batch = little(7, 8) + little(2, 4) + [1] + varint(3) + Array("abc".utf8) + varint(1) + [0]
            + [1] + varint(key.count) + key + varint(value.count) + value
        let log = Data([0, 0, 0, 0] + little(UInt64(batch.count), 2) + [1] + batch)
        XCTAssertEqual(LevelDBFile.logWrite(of: ClaudeAppUnreadList.key, in: log),
                       ClaudeAppUnreadList.Write(sequence: 8, value: Data(value)))
        let internalKey = key + little(9 << 8, 8)
        let data = varint(0) + varint(internalKey.count) + varint(0) + internalKey + little(0, 4) + little(1, 4)
        let handle = varint(0) + varint(data.count)
        let index = varint(0) + varint(internalKey.count) + varint(handle.count) + internalKey + handle
            + little(0, 4) + little(1, 4)
        var footer = varint(0) + varint(0) + varint(data.count + 5) + varint(index.count)
        footer += [UInt8](repeating: 0, count: 40 - footer.count) + [0x57, 0xfb, 0x80, 0x8b, 0x24, 0x75, 0x47, 0xdb]
        let table = Data(data + [0, 0, 0, 0, 0] + index + [0, 0, 0, 0, 0] + footer)
        XCTAssertEqual(LevelDBFile.tableWrite(of: ClaudeAppUnreadList.key, in: table),
                       ClaudeAppUnreadList.Write(sequence: 9, value: nil))
        XCTAssertEqual(LevelDBFile.snappy([10, 2 << 2, 97, 98, 99, 1 | (2 << 2), 3, 0, 100]), Array("abcabcabcd".utf8))
        XCTAssertNil(LevelDBFile.snappy([10, 2 << 2, 97]), "A cut-off block is no block")
    }

    func testATaskFollowsTheClaudeAppsRunningQuestionAndUnreadMarks() async throws {
        let suite = "yardlet-claude-app-activity-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let conversation = "11111111-2222-4333-8444-555555555555"
        let before = Date(timeIntervalSince1970: 1_000)
        let task = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"),
                                 runtimeExecutableURL: URL(filePath: "/tmp/c"), title: "Acme CTO",
                                 updatedAt: before, providerSessionID: conversation)
        let model = AppModel(store: SessionStore(sessions: [task]),
                             runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false),
                             preferences: defaults, restoresIndexOnLaunch: false)
        model.store.selectedSessionID = nil
        await model.followClaudeAppActivity([conversation: ClaudeAppActivity(isWorking: true, lastActivityAt: before)])
        XCTAssertEqual(model.taskAttentionDetails[task.id]?.isRunningElsewhere, true)
        XCTAssertEqual(TaskAttentionProjection.activityList(in: model.store.sessions, details: model.taskAttentionDetails)
            .map(\.id), [task.id], "A task with the running dot is in the activity view")

        let ended = before.addingTimeInterval(120)
        await model.followClaudeAppActivity([conversation: ClaudeAppActivity(
            waitsOnPerson: true, isUnread: true, lastActivityAt: ended, turnEndedAt: ended)])
        var current = try XCTUnwrap(model.store.sessions.first)
        XCTAssertEqual(SidebarTaskIndicatorProjection.status(of: current, detail: model.taskAttentionDetails[task.id]),
                       .needsInput)
        XCTAssertTrue(current.hasUnreadUpdate)
        XCTAssertEqual(current.updatedAt, ended, "The task moves up as the Claude app's row does")

        await model.followClaudeAppActivity([conversation: ClaudeAppActivity(
            isUnread: false, lastActivityAt: ended, turnEndedAt: ended)])
        current = try XCTUnwrap(model.store.sessions.first)
        XCTAssertFalse(current.hasUnreadUpdate, "Read in the Claude app")
        XCTAssertNil(model.taskAttentionDetails[task.id])

        await model.followClaudeAppActivity([conversation: ClaudeAppActivity(
            waitsOnPerson: true, isUnread: true, lastActivityAt: ended, turnEndedAt: ended)])
        let later = ended.addingTimeInterval(600)
        _ = try await model.store.moveLastActivity(id: task.id, forwardTo: later)
        await model.followClaudeAppActivity([conversation: ClaudeAppActivity(
            isWorking: true, isUnread: false, lastActivityAt: later.addingTimeInterval(-300))])
        current = try XCTUnwrap(model.store.sessions.first)
        XCTAssertFalse(current.hasUnreadUpdate, "Read and answered in the Claude app, in a turn still running")
    }

    func testASelectedTaskIsOnlySeenWhileYardletIsInFront() async throws {
        let suite = "yardlet-claude-app-front-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let conversation = "11111111-2222-4333-8444-555555555555"
        let ended = Date(timeIntervalSince1970: 2_000)
        let task = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"),
                                 runtimeExecutableURL: URL(filePath: "/tmp/c"), title: "Yardlet",
                                 updatedAt: ended, providerSessionID: conversation)
        let attention = MenuBarRecordingAttention()
        attention.isActive = false
        let model = AppModel(store: SessionStore(sessions: [task]),
                             runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false),
                             preferences: defaults, applicationAttention: attention, restoresIndexOnLaunch: false)
        model.store.selectedSessionID = task.id
        await model.followClaudeAppActivity([conversation: ClaudeAppActivity(
            isUnread: true, lastActivityAt: ended, turnEndedAt: ended)])
        XCTAssertEqual(model.store.sessions.first?.hasUnreadUpdate, true, "Selected in a Yardlet in the background")

        attention.isActive = true
        await model.readClaudeAppTaskInFront()
        XCTAssertEqual(model.store.sessions.first?.hasUnreadUpdate, false, "Seen once Yardlet comes to the front")
        await model.followClaudeAppActivity([conversation: ClaudeAppActivity(
            isUnread: true, lastActivityAt: ended.addingTimeInterval(1), turnEndedAt: ended)])
        XCTAssertEqual(model.store.sessions.first?.hasUnreadUpdate, false, "Stays read while still on the app's list")
    }
}
