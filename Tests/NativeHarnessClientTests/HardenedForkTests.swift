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

    func testAScheduleFoldsItsRunsUnderTheLatest() {
        func task(_ provider: String, parent: UUID? = nil, detached: Bool = false) -> SessionRecord {
            SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"), runtimeExecutableURL: URL(filePath: "/tmp/c"),
                          title: provider, providerSessionID: provider, parentTaskID: parent, isLineageDetached: detached)
        }
        let first = task("a"), second = task("b"), latest = task("c"), placed = task("d", detached: true)
        let person = task("main"), other = task("x")
        let started = task("e", parent: person.id)
        func run(_ schedule: String, _ day: Double) -> ScheduledRunGrouping.Run {
            .init(scheduledTaskID: schedule, createdAt: Date(timeIntervalSince1970: day * 86_400))
        }
        let runs = ["a": run("brief", 1), "b": run("brief", 2), "c": run("brief", 3), "d": run("brief", 0),
                    "e": run("brief", 4), "x": run("watch", 1)]
        let parents = ScheduledRunGrouping.parents(runs: runs, sessions: [first, second, latest, placed, person, other, started])
        XCTAssertEqual(parents[first.id], .some(latest.id))
        XCTAssertEqual(parents[second.id], .some(latest.id))
        XCTAssertNil(parents[latest.id], "The latest run is already at the top level")
        XCTAssertNil(parents[placed.id], "A run the person placed keeps its place")
        XCTAssertNil(parents[person.id], "Not a run")
        XCTAssertNil(parents[other.id], "A schedule with one run stays as it is")
        XCTAssertNil(parents[started.id], "A run another session started keeps its lineage")

        // The next run takes the family over: the old head goes under it.
        let regrouped = [first, second, latest].map { task -> SessionRecord in
            var task = task
            task.parentTaskID = task.id == latest.id ? nil : latest.id
            return task
        }
        let newer = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"),
                                  runtimeExecutableURL: URL(filePath: "/tmp/c"), title: "f", providerSessionID: "f")
        var next = runs
        next["f"] = run("brief", 5)
        let moved = ScheduledRunGrouping.parents(runs: next, sessions: regrouped + [newer])
        XCTAssertEqual(moved[latest.id], .some(newer.id))
        XCTAssertEqual(moved[first.id], .some(newer.id))
        XCTAssertEqual(moved[second.id], .some(newer.id))
        XCTAssertNil(moved[newer.id])
    }

    func testAScheduleFamilyStartsCollapsedAndAClickStillOpensIt() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "HardenedForkTests-\(UUID().uuidString)"))
        let store = SidebarDisclosureStore(defaults: defaults)
        let schedule = SidebarProjection.familyKey(for: UUID()), other = SidebarProjection.familyKey(for: UUID())
        store.defaultCollapsedKeys = [schedule]
        XCTAssertTrue(store.isCollapsed(schedule))
        XCTAssertFalse(store.isCollapsed(other), "Other families start open, as before")
        XCTAssertTrue(store.disclosure.collapsedKeys.contains(schedule))
        store.toggle(schedule)
        XCTAssertFalse(store.isCollapsed(schedule))
        XCTAssertFalse(store.disclosure.collapsedKeys.contains(schedule))
        XCTAssertEqual(SidebarDisclosureStore(defaults: defaults).collapsedKeys, [schedule], "Opening it is remembered")
        store.toggle(schedule)
        XCTAssertTrue(store.isCollapsed(schedule))
        store.toggle(other)
        XCTAssertTrue(store.isCollapsed(other))
        XCTAssertEqual(store.disclosure.collapsedKeys, [schedule, other])
    }

    func testTheHeadsAreTheRunsWithEarlierRunsUnderThem() {
        let head = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"),
                                 runtimeExecutableURL: URL(filePath: "/tmp/c"), title: "h", providerSessionID: "h")
        let earlier = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/c"), title: "e", providerSessionID: "e",
                                    parentTaskID: head.id)
        let alone = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"),
                                  runtimeExecutableURL: URL(filePath: "/tmp/c"), title: "a", providerSessionID: "a")
        let person = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"),
                                   runtimeExecutableURL: URL(filePath: "/tmp/c"), title: "p", providerSessionID: "p")
        let spawned = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/c"), title: "s", providerSessionID: "s",
                                    parentTaskID: person.id)
        let runs: [String: ScheduledRunGrouping.Run] = [
            "h": .init(scheduledTaskID: "brief", createdAt: nil), "e": .init(scheduledTaskID: "brief", createdAt: nil),
            "a": .init(scheduledTaskID: "once", createdAt: nil), "s": .init(scheduledTaskID: "watch", createdAt: nil),
        ]
        XCTAssertEqual(ScheduledRunGrouping.heads(runs: runs, sessions: [head, earlier, alone, person, spawned]), [head.id],
                       "A lone run and a person's session with a run under it head no schedule family")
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
}
