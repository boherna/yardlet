import AppKit
import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class QuitConfirmationTests: XCTestCase {

    func testTheQuitConfirmationSaysWhichTasksContinueWhenYardletOpensAgain() {
        let claude = session(.claudeCode, title: "Release notes")
        let cursor = session(.cursorAgent, title: "Lint pass")
        let codex = session(.codex, title: "Upload queue")
        func line(_ session: SessionRecord) -> String { "• \(session.title) (\(session.harness.displayName))" }

        let stops = QuitConfirmation(active: [claude, cursor], continuing: [])
        XCTAssertEqual(stops.title, L10n.string("Active tasks are still running"))
        XCTAssertEqual(stops.message, L10n.format("Quitting will stop these local tasks:\n%@",
                                                  [line(claude), line(cursor)].joined(separator: "\n")))
        XCTAssertEqual(stops.quitButton, L10n.string("Quit and stop active work"), "Unchanged with nothing to continue")

        let continues = QuitConfirmation(active: [claude, codex], continuing: [claude.id, codex.id])
        XCTAssertEqual(continues.message, L10n.format(
            "Quitting pauses these tasks. They continue where they left off when Yardlet opens again:\n%@",
            [line(claude), line(codex)].joined(separator: "\n")))
        XCTAssertEqual(continues.quitButton, L10n.string("Quit and continue later"))

        let mixed = QuitConfirmation(active: [claude, cursor, codex], continuing: [claude.id, codex.id])
        XCTAssertEqual(mixed.message,
            L10n.format("Quitting will stop these local tasks:\n%@", line(cursor)) + "\n\n"
            + L10n.format("These continue where they left off when Yardlet opens again:\n%@",
                          [line(claude), line(codex)].joined(separator: "\n")))
        XCTAssertEqual(mixed.quitButton, L10n.string("Quit and stop active work"))

        let alert = mixed.alert()
        XCTAssertEqual(alert.alertStyle, .warning)
        XCTAssertEqual(alert.buttons.map(\.title), [mixed.quitButton, L10n.string("Cancel")])

        for key in ["Quitting pauses these tasks. They continue where they left off when Yardlet opens again:\n%@",
                    "These continue where they left off when Yardlet opens again:\n%@", "Quit and continue later",
                    "Restart When Tasks Finish", "Waiting to Update", "Cancel Update",
                    "Tasks are still running. Yardlet can wait until they finish, then install and restart on its own.",
                    "Yardlet installs the update and restarts once no task is running."] {
            XCTAssertNotEqual(L10n.string(key, languageCode: "ko"), key, "Korean for \(key)")
            XCTAssertEqual(L10n.string(key, languageCode: "en"), key)
        }
        XCTAssertEqual(L10n.string("Waiting to Update", languageCode: "ko"), "업데이트 대기 중")
        XCTAssertEqual(L10n.string("Restart When Tasks Finish", languageCode: "ko"), "작업이 끝나면 다시 시작")
        XCTAssertTrue(L10n.string("These continue where they left off when Yardlet opens again:\n%@", languageCode: "ko")
            .contains("Yardlet을 다시 열면"))
    }

    func testTheAppModelNamesTheTasksItWouldContinueOnlyWithTheSettingOn() throws {
        let name = testDefaultsSuite("QuitAndUpdateWaitTests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let claude = session(.claudeCode, title: "Release notes", providerSessionID: "claude-1")
        let codex = session(.codex, title: "Upload queue", providerSessionID: "codex-1")
        let cursor = session(.cursorAgent, title: "Lint pass", providerSessionID: "cursor-1")
        let sessions = [claude, codex, cursor]
        let model = AppModel(store: SessionStore(sessions: sessions, repository: InMemorySessionRepository(sessions: sessions)),
                             runtimeSelections: RuntimeSelectionStore(), preferences: defaults,
                             restoresIndexOnLaunch: false)
        XCTAssertEqual(model.tasksContinuingAfterRestart(), [claude.id, codex.id])
        let confirmation = QuitConfirmation(active: model.activeLocalSessions, continuing: model.tasksContinuingAfterRestart())
        XCTAssertTrue(confirmation.message.contains(L10n.format("These continue where they left off when Yardlet opens again:\n%@", "")
            .trimmingCharacters(in: .whitespacesAndNewlines)))

        defaults.set(false, forKey: RestartResumePreference.key)
        XCTAssertTrue(model.tasksContinuingAfterRestart().isEmpty)
        let off = QuitConfirmation(active: model.activeLocalSessions, continuing: model.tasksContinuingAfterRestart())
        XCTAssertEqual(off.quitButton, L10n.string("Quit and stop active work"))
        XCTAssertFalse(off.message.contains("\n\n"), "With the setting off the confirmation is as it was")
    }

    func testAQuitThatArrivesWhileYardletAsksIsTurnedAway() {
        let task = session(.claudeCode, title: "Release notes", providerSessionID: "claude-1")
        let model = AppModel(store: SessionStore(sessions: [task], repository: InMemorySessionRepository(sessions: [task])),
                             runtimeSelections: RuntimeSelectionStore(), restoresIndexOnLaunch: false)
        let delegate = NativeHarnessClientAppDelegate()
        delegate.model = model
        var prompts = 0
        delegate.terminationPrompt = { [weak delegate] _ in
            prompts += 1
            if prompts == 1 {
                XCTAssertEqual(delegate?.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
            }
            return false
        }
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
        XCTAssertEqual(prompts, 1, "No second alert while the first is open")
        XCTAssertEqual(delegate.applicationShouldTerminate(NSApplication.shared), .terminateCancel)
        XCTAssertEqual(prompts, 2, "The next quit asks again")
    }

    func testNoMenuOffersAnUpdate() {
        let sections = SettingsSection.available(hasAccounts: true, hasConnectors: true, hasVault: true, hasRemote: true,
                                                 hasUsage: true)
        let titles = SidebarAccountMenu.make(settingsSections: sections).items.map(\.title)
            + SidebarAccountMenuContext(settingsSections: sections).menu().items.map(\.title)
        for title in titles {
            XCTAssertFalse(title.localizedCaseInsensitiveContains("update"), title)
        }
        XCTAssertFalse(YardletSettingCatalog.all.contains { ["check_for_updates", "anonymous_active_counts"].contains($0.id) })
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "SUFeedURL"))
    }

    func testTheConfirmationsRender() throws {
        let directory = try WindowlessRender.directory("followups-qa")
        let claude = session(.claudeCode, title: "Tidy the release notes")
        let codex = session(.codex, title: "Rewrite the upload queue")
        let cursor = session(.cursorAgent, title: "Clean up lint")
        let mixed = QuitConfirmation(active: [claude, cursor, codex], continuing: [claude.id, codex.id])
        let all = QuitConfirmation(active: [claude, codex], continuing: [claude.id, codex.id])
        let alerts: [(String, () -> NSAlert)] = [
            ("quit-confirmation", { mixed.alert() }),
            ("quit-continue", { all.alert() }),
        ]
        for (name, make) in alerts {
            for appearance in WindowlessRender.Appearance.allCases {
                let alert = make()
                alert.window.appearance = NSAppearance(named: appearance.appKitName)
                alert.layout()
                let frame = try XCTUnwrap(alert.window.contentView?.superview ?? alert.window.contentView)
                let bitmap = try WindowlessRender.capture(frame)
                XCTAssertTrue(WindowlessRender.drawsContent(bitmap, step: 6), name)
                try WindowlessRender.writePNG(bitmap, to: directory.appending(path: "\(name)-\(appearance.suffix).png"))
            }
        }
    }

    private func session(_ harness: HarnessKind, title: String, providerSessionID: String? = nil) -> SessionRecord {
        SessionRecord(harness: harness, workspaceURL: URL(filePath: "/tmp/quit-update"),
                      runtimeExecutableURL: URL(filePath: "/tmp/agent"), title: title, status: .running,
                      providerSessionID: providerSessionID)
    }
}
