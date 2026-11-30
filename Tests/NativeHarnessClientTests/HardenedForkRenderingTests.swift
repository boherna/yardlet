import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

/// Hardened fork: the Claude app's scheduled tasks in the Scheduled tasks list, by project, drawn in an unshown window
/// into `.build/hardened-qa`.
@MainActor
final class HardenedForkRenderingTests: XCTestCase {
    func testClaudeAppSchedulesDrawByProject() throws {
        let directory = try WindowlessRender.directory("hardened-qa")
        let now = Date(timeIntervalSince1970: 1_796_040_000)
        func run(_ title: String, hoursAgo: Double, folder: String) -> SessionRecord {
            SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: folder), runtimeExecutableURL: URL(filePath: "/tmp/c"),
                          title: title, updatedAt: now.addingTimeInterval(-hoursAgo * 3_600))
        }
        let brief = (0..<5).map { run("COO morning brief · weekdays", hoursAgo: Double($0) * 24 + 3, folder: "/w/Familion/COO") }
        let watch = (0..<3).map { run("CFO purchase watch · daily", hoursAgo: Double($0) * 24 + 5, folder: "/w/Familion/CFO") }
        let tofuli = (0..<2).map { run("Tofuli COO morning brief · weekdays", hoursAgo: Double($0) * 24 + 4, folder: "/w/Tofuli/COO") }
        let groups = [
            ClaudeAppScheduleGroup(project: "Familion", schedules: [ClaudeAppScheduleItem(id: "brief", runs: brief),
                                                                    ClaudeAppScheduleItem(id: "watch", runs: watch)]),
            ClaudeAppScheduleGroup(project: "Tofuli", schedules: [ClaudeAppScheduleItem(id: "tofuli", runs: tofuli)]),
        ]
        let size = NSSize(width: 300, height: 520)
        let list = try WindowlessRender.hostedInBothAppearances("claude-app-schedules", in: directory, size: size) { appearance in
            ScheduledTaskList(schedules: [], claudeAppGroups: groups, selection: nil, startingIDs: [], now: now,
                              nextRun: { _ in nil }, expandedSections: .constant([]), onBack: {},
                              actions: ScheduledTaskActions())
                .frame(width: size.width, height: size.height)
                .environment(\.colorScheme, appearance.colorScheme)
        }
        XCTAssertTrue(list.allSatisfy { WindowlessRender.drawsContent($0.bitmap, step: 6) })
        let open = try WindowlessRender.hostedInBothAppearances("claude-app-schedule-open", in: directory,
                                                                size: NSSize(width: 300, height: 220)) { appearance in
            ClaudeAppScheduleRow(item: groups[0].schedules[0], now: now, isOpen: true, toggle: {}, open: { _ in })
                .padding(4)
                .frame(width: 300, height: 220, alignment: .top)
                .background(ParityTheme.sidebar)
                .environment(\.colorScheme, appearance.colorScheme)
        }
        XCTAssertTrue(open.allSatisfy { WindowlessRender.drawsContent($0.bitmap, step: 6) })
    }

    func testClickingAClaudeAppScheduleOpensItsLatestRun() throws {
        let now = Date()
        let latest = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/w"), runtimeExecutableURL: URL(filePath: "/c"),
                                   title: "COO morning brief · weekdays", updatedAt: now)
        let earlier = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: "/w"), runtimeExecutableURL: URL(filePath: "/c"),
                                    title: "COO morning brief · weekdays", updatedAt: now.addingTimeInterval(-86_400))
        let groups = [ClaudeAppScheduleGroup(project: "Familion",
                                             schedules: [ClaudeAppScheduleItem(id: "brief", runs: [latest, earlier])])]
        var opened: [UUID] = []
        var actions = ScheduledTaskActions()
        actions.openClaudeAppRun = { opened.append($0) }
        let host = WindowlessRender.Host(
            ScheduledTaskList(schedules: [], claudeAppGroups: groups, selection: nil, startingIDs: [], now: now,
                              nextRun: { _ in nil }, expandedSections: .constant([]), onBack: {}, actions: actions)
                .frame(width: 300, height: 400),
            size: NSSize(width: 300, height: 400))
        defer { host.close() }
        host.settle()
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: "COO morning brief · weekdays"),
                      "\(host.accessibilityElements())")
        XCTAssertEqual(opened, [latest.id])
    }

    func testOpeningAClaudeAppRunFromScheduledTasksShowsTheRun() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "yardlet-hardened-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("HardenedScheduledRuns")))
        let run = SessionRecord(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                title: "COO morning brief · weekdays", providerSessionID: UUID().uuidString.lowercased())
        let own = SessionRecord(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: URL(filePath: "/tmp/claude"),
                                title: "Familion COO")
        let model = AppModel(
            store: SessionStore(sessions: [run, own], repository: InMemorySessionRepository(sessions: [run, own])),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            preferences: defaults,
            transcriptRepository: FileTranscriptRepository(directoryURL: root.appending(path: "transcripts")),
            sessionTitleResolver: { _ in nil }, sessionTitleRetryCount: 0, restoresIndexOnLaunch: false)
        model.projects.ensureProject(forRoot: root, name: "Familion")
        model.claudeAppSchedules = ClaudeAppSchedules(schedules: [.init(id: "brief", runTaskIDs: [run.id])])
        model.splits.activate(.home)
        let size = NSSize(width: 1280, height: 820)
        let host = WindowlessRender.Host(MainWindow(model: model).frame(width: size.width, height: size.height), size: size)
        defer { host.close() }
        host.settle()
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Scheduled tasks")))
        host.settle()
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: run.title), "\(host.accessibilityElements())")
        host.settle(passes: 6)
        let directory = try WindowlessRender.directory("hardened-qa")
        try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "open-run.png"))
        XCTAssertEqual(model.splits.selection, .session(run.id))
        XCTAssertEqual(model.store.selectedSessionID, run.id)
        let elements = host.accessibilityElements()
        XCTAssertTrue(elements.contains { $0.label == L10n.string("New scheduled task") },
                      "Scheduled tasks stays in the sidebar beside the run: \(elements)")
        XCTAssertFalse(elements.contains { $0.label == "Familion COO" }, "The task list is not shown")
        // Back leaves Scheduled tasks for the task list, the run still shown.
        XCTAssertTrue(host.hosting.pressAccessibilityElement(labelled: L10n.string("Back to tasks")))
        host.settle()
        XCTAssertTrue(host.accessibilityElements().contains { $0.label.hasPrefix("Familion COO") })
        XCTAssertEqual(model.splits.selection, .session(run.id))
    }
}
