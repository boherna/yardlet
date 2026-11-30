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
}
