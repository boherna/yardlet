import AppKit
import SwiftUI
import YardletAgentTools
import YardletRemote

private struct YardletPresentSettingsKey: FocusedValueKey {
    typealias Value = WindowCommand
}

private struct YardletPresentCommandPaletteKey: FocusedValueKey {
    typealias Value = WindowCommand
}

private struct YardletPresentImportKey: FocusedValueKey {
    typealias Value = WindowCommand
}

private struct YardletRefreshFromOtherAppsKey: FocusedValueKey {
    typealias Value = WindowCommand
}

private struct YardletPresentOtherAppImportKey: FocusedValueKey {
    typealias Value = WindowCommand
}

extension FocusedValues {
    var yardletPresentCommandPalette: WindowCommand? {
        get { self[YardletPresentCommandPaletteKey.self] }
        set { self[YardletPresentCommandPaletteKey.self] = newValue }
    }
    var yardletPresentImport: WindowCommand? {
        get { self[YardletPresentImportKey.self] }
        set { self[YardletPresentImportKey.self] = newValue }
    }
    var yardletPresentOtherAppImport: WindowCommand? {
        get { self[YardletPresentOtherAppImportKey.self] }
        set { self[YardletPresentOtherAppImportKey.self] = newValue }
    }

    var yardletRefreshFromOtherApps: WindowCommand? {
        get { self[YardletRefreshFromOtherAppsKey.self] }
        set { self[YardletRefreshFromOtherAppsKey.self] = newValue }
    }
    var yardletPresentSettings: WindowCommand? {
        get { self[YardletPresentSettingsKey.self] }
        set { self[YardletPresentSettingsKey.self] = newValue }
    }
}

private struct YardletSettingsCommands: Commands {
    @FocusedValue(\.yardletPresentSettings) private var presentSettings
    @FocusedValue(\.yardletPresentCommandPalette) private var presentCommandPalette
    @FocusedValue(\.yardletPresentImport) private var presentImport
    @FocusedValue(\.yardletPresentOtherAppImport) private var presentOtherAppImport
    @FocusedValue(\.yardletRefreshFromOtherApps) private var refreshFromOtherApps

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(L10n.string("Settings…")) {
                presentSettings?()
            }
            .keyboardShortcut(MacShortcut.settings.menuBinding)
            .disabled(presentSettings == nil)
        }
        CommandGroup(after: .newItem) {
            Button(L10n.string("Search tasks and commands")) {
                presentCommandPalette?()
            }
            .keyboardShortcut(MacShortcut.palette.menuBinding)
            .disabled(presentCommandPalette == nil)
            Button(L10n.string("Import conversation…")) {
                presentImport?()
            }
            .disabled(presentImport == nil)
            Button(L10n.string("Import Conversations from Other Apps…")) {
                presentOtherAppImport?()
            }
            .disabled(presentOtherAppImport == nil)
            Button(L10n.string("Refresh from the Claude App and Codex")) {
                refreshFromOtherApps?()
            }
            .disabled(refreshFromOtherApps == nil)
        }
    }
}

struct YardletRelaunchAction: Equatable {
    let relaunch: @MainActor @Sendable () -> Void

    @MainActor func callAsFunction() { relaunch() }

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

private struct YardletRelaunchKey: EnvironmentKey {
    static let defaultValue: YardletRelaunchAction? = nil
}

extension EnvironmentValues {
    var yardletRelaunch: YardletRelaunchAction? {
        get { self[YardletRelaunchKey.self] }
        set { self[YardletRelaunchKey.self] = newValue }
    }
}

@MainActor
final class NativeHarnessClientAppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel? {
        didSet { openPendingLinks() }
    }
    private var pendingLinks: [URL] = []
    var remoteHosts: RemoteHostDirectory? {
        didSet {
            followSleep()
            openPendingLinks()
        }
    }
    private var sleepObservers: [NSObjectProtocol] = []
    let workActivity = RunningWorkActivity()
    let networkWatch = NetworkWatch()
    var menuBar: MenuBarStatusItem?
    private var reopensAfterQuit = false
    var terminationPrompt: (([SessionRecord]) -> Bool)?
    private var isShuttingDown = false
    private var isPromptingForTermination = false
    var hasStartedLaunch = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        if QABackground.isOn { QABackground.start() }
        MainThreadHangLog.start()
        NSWindow.allowsAutomaticWindowTabbing = false
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 200])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AttachmentCheck.redrawsPictures(with: AttachmentPictures.redraw)
        WindowTooltipRelease.start()
        InterfaceZoomCommands.watchAlternateZoomInKey()
#if DEBUG
        PerfBenchFixture.applicationDidFinishLaunching()
#endif
        if QABackground.isOn { return }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func followSleep() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in sleepObservers { center.removeObserver(observer) }
        sleepObservers = []
        guard remoteHosts != nil else { return }
        sleepObservers = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.remoteHosts?.pauseAutoConnect()
                    self?.model?.scheduledTasks.computerSleeps()
                }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.remoteHosts?.wakeAutoConnect()
                    self?.model?.scheduledTasks.computerWoke()
                }
            },
        ]
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingLinks += urls.filter { ["http", "https", "file", RemoteProtocol.pairingScheme].contains($0.scheme?.lowercased() ?? "") }
        openPendingLinks()
    }

    private func openPendingLinks() {
        for link in pendingLinks where RemoteAccountClient.isSignInCallback(link) {
            model?.remoteControl?.receiveSignInCallback(link)
        }
        pendingLinks.removeAll(where: RemoteAccountClient.isSignInCallback)
        if let remoteHosts {
            for link in pendingLinks where link.scheme?.lowercased() == RemoteProtocol.pairingScheme { remoteHosts.receive(link: link) }
            pendingLinks.removeAll { $0.scheme?.lowercased() == RemoteProtocol.pairingScheme }
        }
        guard let model, !pendingLinks.isEmpty, !pendingLinks.contains(where: { $0.scheme?.lowercased() == RemoteProtocol.pairingScheme })
        else { return }
        let links = pendingLinks
        pendingLinks = []
        model.openExternalLinks(links, elsewhere: { OutsideBrowser.open($0) })
        guard !QABackground.isOn, !NSApp.isHidden else { return }
        let windows = NSApp.windows.filter { $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeMain }
        guard !windows.contains(where: { $0.isVisible && !$0.isMiniaturized }) else { return }
        if let window = windows.first(where: \.isMiniaturized) {
            window.deminiaturize(nil)
        } else {
            TaskResourceUsageWindow.reopenMainWindow?()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model?.composerDrafts.persistNow()
        model?.taskWorkspaces.persistNow()
        model?.splits.persistNow()
        model?.mailbox.putWritingAside()
        remoteHosts?.persistNow()
        StateFileWriter.shared.flush()
        model?.sessionTools.keptRunWriter.flush()
        NativeSurfaceResourceRegistry.shared.stopAll()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else {
            startWhatTheQuitIsFor()
            return .terminateNow
        }

        if isShuttingDown { return .terminateLater }
        if isPromptingForTermination { return .terminateCancel }
        let activeSessions = model.usesVisualFixture ? [] : model.activeLocalSessions
        let background = model.usesVisualFixture ? [] : model.backgroundWorkQuitEnds
        if !activeSessions.isEmpty || !background.isEmpty {
            let shouldTerminate = promptingForTermination {
                terminationPrompt?(activeSessions) ?? {
                    QuitConfirmation(active: activeSessions, continuing: model.tasksContinuingAfterRestart(),
                                     background: background, enabledSchedules: model.scheduledTasks.enabledCount)
                        .alert().runModal() == .alertFirstButtonReturn
                }()
            }
            guard shouldTerminate else {
                reopensAfterQuit = false
                return .terminateCancel
            }
        }

        isShuttingDown = true
        model.followUps.stopForQuit()
        model.recordWorkForRestart(trigger: .quit)
        Task { @MainActor in
            NativeSurfaceResourceRegistry.shared.stopAll()
            await model.remoteControl?.shutdown()
            await model.shutdown()
            startWhatTheQuitIsFor()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func promptingForTermination<Answer>(_ ask: () -> Answer) -> Answer {
        isPromptingForTermination = true
        defer { isPromptingForTermination = false }
        return ask()
    }

    var requestTermination: @MainActor () -> Void = {
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }

    func relaunch() {
        Task { @MainActor in
            let deadline = ContinuousClock.now + .seconds(2)
            while NSApp.windows.contains(where: { $0.attachedSheet != nil }) {
                guard ContinuousClock.now < deadline else { return }
                try? await Task.sleep(for: .milliseconds(20))
            }
            reopensAfterQuit = true
            requestTermination()
        }
    }

    private func startWhatTheQuitIsFor() {
        let reopens = reopensAfterQuit
        reopensAfterQuit = false
        guard reopens else { return }
        do {
            try YardletRelauncher.launchReopener(target: Bundle.main.bundleURL, processID: ProcessInfo.processInfo.processIdentifier)
        } catch {
            NSLog("Yardlet could not arrange to open again: %@", error.localizedDescription)
        }
    }
}

@main
enum YardletMain {
    @MainActor static func main() {
        BrowserHostSelfCheck.runIfRequested()
        NativeHarnessClientApp.main()
    }
}

struct NativeHarnessClientApp: App {
    @NSApplicationDelegateAdaptor(NativeHarnessClientAppDelegate.self) private var appDelegate
    @State private var model = AppModel.live()
    @State private var remoteHosts = RemoteHostDirectory.live()

    var body: some Scene {
        WindowGroup(id: "main") { [model] in
            YardletWindowPreferences(usesVisualFixture: model.usesVisualFixture) {
                mainContent
                    .frame(minWidth: 760, minHeight: 560)
                    .background {
                        if !model.usesVisualFixture { MainWindowFrameAutosave() }
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .imageViewerHost()
                    .modifier(RemoteWindowOpening(directory: model.usesVisualFixture ? nil : remoteHosts))
            }
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .environment(\.yardletRelaunch, YardletRelaunchAction { [appDelegate] in appDelegate.relaunch() })
                .environment(\.yardletReportProblem, reportProblem)
                .environment(\.yardletSendFeedback, sendFeedback)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.resourceMonitor.setApplicationActive(true)
                    model.pullRequests.setApplicationActive(true)
                    Task { await model.refreshNotificationPermission() }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                    model.resourceMonitor.setApplicationActive(false)
                    model.pullRequests.setApplicationActive(false)
                }
                .task {
                    guard !appDelegate.hasStartedLaunch else { return }
                    appDelegate.hasStartedLaunch = true
                    if !model.usesVisualFixture { await BrowserFilledValueCleanup.runAtLaunch() }
                    await MacAgentToolService.prepare()
                    appDelegate.model = model
                    if !model.usesVisualFixture {
                        appDelegate.remoteHosts = remoteHosts
                        model.followRemoteHosts(remoteHosts)
                        remoteHosts.startAutoConnect()
                        remoteHosts.followNetwork(RemoteHostPlatform.current.watchNetwork)
                    }
                    if !model.usesVisualFixture, appDelegate.workActivity.lidHelper == nil {
                        let lidHelper = LidSleepHelper.live()
                        if Clamshell.hasLid() {
                            model.lidSleepHelper = lidHelper
                            appDelegate.workActivity.lidHelper = lidHelper
                        } else {
                            lidHelper.turnOff()
                        }
                    }
                    if !model.usesVisualFixture, model.launchAtLogin == nil {
                        model.launchAtLogin = .live()
                    }
                    appDelegate.workActivity.follow(model)
                    if !model.usesVisualFixture, appDelegate.menuBar == nil {
                        appDelegate.menuBar = MenuBarStatusItem.live(model: model)
                    }
                    model.agentTools = MacAgentToolService.shared.broker
                    MacAgentToolService.shared.tabs.prepareSession = { [weak model] id in
                        _ = model?.taskWorkspaces.state(for: id)
                    }
                    MacAgentToolService.shared.broker.suggestions = model
                    MacAgentToolService.shared.broker.sessions = model
                    MacAgentToolService.shared.broker.schedules = model
                    MacAgentToolService.shared.broker.approvals = model
                    MacAgentToolService.shared.broker.simulators = model
                    MacAgentToolService.shared.computerUse.isOn = { [weak model] in
                        ComputerUsePreference.isOn(in: model?.preferences ?? .yardlet)
                    }
                    MacAgentToolService.shared.computerUse.askPerson = { [weak model] card, task in
                        await model?.askPerson(title: card.title, detail: card.detail, actions: card.actions,
                                               callerID: task)
                    }
                    model.simulators.onOffersDevicesChanged = { [weak broker = MacAgentToolService.shared.broker] in
                        broker?.toolsMayHaveChanged()
                    }
                    MacAgentToolService.shared.broker.handoffs = model
                    if !model.usesVisualFixture, MacAgentToolService.shared.externalAgents == nil, !QABackground.isOn
                        || ProcessInfo.processInfo.environment[ExternalAgentToolCatalog.directoryVariable] != nil {
                        MacAgentToolService.shared.makeExternalAgentBridge(host: model)
                    }
                    model.settingsVault = MacAgentToolService.shared.vault
                    model.followBrowserWaits(of: MacBrowserHost.shared.client)
#if DEBUG
                    BrowserHostQAFixture.model = model
#endif
                    MacAgentToolService.shared.broker.isTaskInTurn = { [weak model] in model?.isInTurn($0) ?? false }
                    MacAgentToolService.shared.broker.callerProcessCheck = { [weak model] session, process in
                        guard let roots = model?.agentToolHarnessProcesses(for: session) else { return true }
                        guard let process else { return false }
                        return MacAgentToolService.process(process, descendsFromAnyOf: roots)
                    }
                    if !model.usesVisualFixture {
                        model.sessionTools.runDirectory = FileManager.default.homeDirectoryForCurrentUser
                            .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
                            .appending(path: "agent-runs", directoryHint: .isDirectory)
                    }
                    if model.connectorCenter == nil { model.connectorCenter = MacAgentToolService.shared.connectors }
                    model.connectorCenter?.googleWorkspaceResponder = { [weak model] in model?.googleWorkspaceResponder(for: $0) }
                    if !model.usesVisualFixture {
                        model.scheduledTasks.browserProfiles = MacBrowserHost.shared.profiles
                        MacBrowserHost.shared.profiles.parentOf = { [weak model] id in
                            if let parent = model?.store.sessions.first(where: { $0.id == id })?.startedFromTaskID {
                                return parent
                            }
                            return model?.sessionTools.runs[id]?.hostTaskID
                        }
                        MacBrowserHost.shared.keptTasks = { [weak model] in
                            guard let model, model.hasRestoredIndex else { return nil }
                            let running = model.sessionTools.runs.values.filter { !$0.state.isFinished }.map(\.id)
                            return Set(model.store.sessions.map(\.id)).union(running)
                        }
                    }
                    MacAgentToolService.shared.vault.describeTask = { [weak model] in model?.vaultTaskDescription($0) }
                    MacAgentToolService.shared.vault.notify = { [weak model] title, body, sessionID in
                        Task { await model?.postVaultNotification(title: title, body: body, sessionID: sessionID) }
                    }
                    MacAgentToolService.shared.connectors.setNativeHomes { [weak model] in
                        NativeMCPHome.all(connections: model?.connections.connections ?? [])
                    }
                    if !model.usesVisualFixture, model.yardletInstructions == nil {
                        model.yardletInstructions = YardletInstructionsStore.live()
                    }
                    if !model.usesVisualFixture, model.routingEvaluation == nil {
                        model.routingEvaluation = RoutingEvaluationStore.live()
                    }
#if DEBUG
                    MacAgentToolService.shared.writeQALaunchIfRequested()
                    MacAgentToolService.shared.runConnectorQAIfRequested()
                    if model.usesVisualFixture {
                        WindowTabsKeyQA.runIfRequested(model: model)
                        ShowcaseFixture.install(in: model)
                        PerfBenchFixture.install(in: model)
                    }
#endif
                    let newestRuntimes = Task { await model.runtimeSelections.findNewest() }
                    await model.restoreIndex(waitsForTitles: false)
                    if !model.usesVisualFixture, model.hasRestoredIndex {
                        MacBrowserHost.shared.startProfileMaintenance()
                        let usableRuntimes = Task {
                            await newestRuntimes.value
                            if model.cliUpdates == nil { model.cliUpdates = CLIUpdateCenter.live(model: model) }
                            await model.cliUpdates?.checkCutOffUpdates()
                        }
                        Task {
                            await usableRuntimes.value
                            await model.continueWorkInterruptedByRestart()
                        }
                        model.startHarnessMemorySaver()
                        model.followClaudeContextLimit()
                        appDelegate.networkWatch.start(reporting: model)
                        model.startRoutingEvaluationLoop()
                        model.resourceMonitor.setApplicationActive(NSApp.isActive)
                        model.resourceMonitor.start()
                        model.pullRequests.setApplicationActive(NSApp.isActive)
                        model.startPullRequestLookups()
                        Task {
                            await usableRuntimes.value
                            model.startScheduledTasks()
                            model.startAccountMoves()
                        }
                        await model.refreshNotificationPermission()
                        if !QABackground.isOn { model.startPersonalAgentWatch() }
                        if !QABackground.isOn { model.startMailbox() }
                        if !QABackground.isOn { model.startCalendar() }
                        model.startSimulators(defaults: model.preferences)
                        MacAgentToolService.shared.computerUse.followPreference(in: model.preferences)
                        if !QABackground.isOn, !model.usesVisualFixture {
                            model.startTokenUsage(defaults: model.preferences, watch: TokenUsageWatcher.watch)
                        }
                        await model.linkTasksStartedInTheClaudeAppOnce()
                        await model.mergeSubfolderProjectsIntoRepositoriesOnce()
                        await model.groupScheduledRunsFromTheClaudeApp()
                        if !QABackground.isOn { model.startClaudeAppActivityWatch() }
                        Task {
                            await newestRuntimes.value
                            await model.followSessionListsIfDue()
                        }
                        if model.remoteControl == nil {
                            let remote = RemoteControlService.live(model: model)
                            model.remoteControl = remote
                            await remote.start()
                        }
                        await usableRuntimes.value
                        model.cliUpdates?.start()
                    }
#if DEBUG
                    if model.usesVisualFixture,
                       let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-fixture-window=") }) {
                        let parts = argument.dropFirst("--ui-fixture-window=".count).split(separator: "x")
                        if parts.count == 2, let width = Double(parts[0]), let height = Double(parts[1]),
                           (760...1800).contains(width), (560...1200).contains(height) {
                            if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                                window.setContentSize(NSSize(width: width, height: height))
                                window.center()
                            }
                        }
                    }
#endif
                }
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            YardletSettingsCommands()
            YardletTaskCommands()
            InterfaceZoomCommands()
            YardletWindowLayerCommands()
            YardletTabCommands()
            YardletConversationFindCommands()
            TaskResourceUsageCommands()
            RemoteHostCommands(directory: remoteHosts)
            YardletHelpCommands(report: reportProblem, sendFeedback: sendFeedback)
        }

        WindowGroup(L10n.string("Remote Mac"), id: RemoteHostWindow.sceneID, for: String.self) { $hostID in
            YardletWindowPreferences(usesVisualFixture: model.usesVisualFixture) {
                RemoteHostWindow(hostID: hostID, directory: remoteHosts, onOpenLocalSettings: RemoteLocalSettingsAction {
                    model.isSettingsRequested = true
                    if !TaskResourceUsageWindow.bringMainWindowForward() { TaskResourceUsageWindow.reopenMainWindow?() }
                })
                .imageViewerHost()
                .environment(\.yardletFeedbackSurface, .remoteTask)
                .environment(\.yardletSendFeedback, sendFeedback)
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()

        Window(L10n.string("Connect to Mac"), id: RemoteConnectWindow.sceneID) {
            YardletWindowPreferences(usesVisualFixture: model.usesVisualFixture, appliesInterfaceSize: false) {
                RemoteConnectWindow(directory: remoteHosts, service: model.remoteControl)
            }
        }
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()

        Window(L10n.string("Task Resource Usage"), id: TaskResourceUsageWindow.sceneID) {
            YardletWindowPreferences(usesVisualFixture: model.usesVisualFixture, appliesInterfaceSize: false) {
                TaskResourceUsageWindow(monitor: model.resourceMonitor) { taskID in
                    model.revealTask(taskID)
                    TaskResourceUsageWindow.bringMainWindowForward()
                }
            }
        }
        .defaultSize(width: 720, height: 360)
        .handlesExternalEvents(matching: [])
        .commandsRemoved()
    }

    private var sendFeedback: YardletSendFeedbackAction? {
        model.usesVisualFixture ? nil : .presenting
    }

    private var reportProblem: YardletReportProblemAction {
        .opening(runtimeSelections: model.runtimeSelections)
    }

    @ViewBuilder
    private var mainContent: some View {
#if DEBUG
        if model.usesVisualFixture && CommandLine.arguments.contains("--ui-fixture=inline-output") {
            InlineOutputReadingFixtureView()
        } else if model.usesVisualFixture && CommandLine.arguments.contains("--ui-fixture=codex-reading") {
            CodexReadingFixtureView()
        } else if model.usesVisualFixture && CommandLine.arguments.contains("--ui-fixture=reading") {
            TranscriptReadingFixtureView()
        } else if model.usesVisualFixture && CommandLine.arguments.contains("--ui-fixture=home") {
            NewTaskHomeFixtureView()
        } else {
            MainWindow(model: model)
        }
#else
        MainWindow(model: model)
#endif
    }
}

struct YardletWindowPreferences<Content: View>: View {
    let usesVisualFixture: Bool
    var appliesInterfaceSize = true
    @ViewBuilder let content: Content
    @AppStorage(YardletPreferenceKeys.appearance) private var appearanceRawValue =
        YardletAppearancePreference.system.rawValue
    @AppStorage(MacColorTheme.key) private var themeData = Data()
    @AppStorage(YardletPreferenceKeys.accent) private var accent = YardletAccentPreference.system
    @AppStorage(YardletPreferenceKeys.interfaceSize) private var interfaceSizeRawValue =
        YardletInterfaceSizePreference.standard.rawValue
    @AppStorage(InterfaceZoom.key) private var zoom = 1.0
    @AppStorage(CodeFontPreference.nameKey) private var codeFontName = ""
    @AppStorage(CodeFontPreference.sizeKey) private var codeFontSize = String(CodeFontPreference.standardSize)

    var body: some View {
        if appliesInterfaceSize {
            content
                .modifier(MacThemeContent(theme: effectiveTheme))
                .preferredColorScheme(effectiveColorScheme)
                .environment(\.yardletInterfaceScale, effectiveInterfaceSize.scale * effectiveZoom)
                .environment(\.yardletCodeFont, effectiveCodeFont)
                .dynamicTypeSize(effectiveInterfaceSize.dynamicTypeSize)
        } else {
            content
                .modifier(MacThemeContent(theme: effectiveTheme))
                .preferredColorScheme(effectiveColorScheme)
                .environment(\.yardletCodeFont, effectiveCodeFont)
        }
    }

    private var effectiveTheme: MacColorTheme {
        usesVisualFixture ? MacColorTheme() : MacColorTheme.read(themeData, legacy: accent)
    }

    private var effectiveCodeFont: YardletCodeFont {
        guard !usesVisualFixture else { return .standard }
        return YardletCodeFont(name: codeFontName, points: CodeFontPreference.size(codeFontSize))
    }

    private var fixtureColorScheme: ColorScheme? {
#if DEBUG
        VisualFixtureAppearance.requested()?.colorScheme
#else
        nil
#endif
    }

    private var effectiveColorScheme: ColorScheme? {
        fixtureColorScheme
            ?? YardletAppearancePreference(rawValue: appearanceRawValue)?.colorScheme
    }

    private var effectiveInterfaceSize: YardletInterfaceSizePreference {
#if DEBUG
        if usesVisualFixture,
           let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-fixture-interface-size=") }),
           let size = YardletInterfaceSizePreference(rawValue: String(argument.dropFirst("--ui-fixture-interface-size=".count))) {
            return size
        }
#endif
        guard !usesVisualFixture else { return .standard }
        return YardletInterfaceSizePreference(rawValue: interfaceSizeRawValue) ?? .standard
    }

    private var effectiveZoom: CGFloat {
#if DEBUG
        if usesVisualFixture,
           let argument = CommandLine.arguments.first(where: { $0.hasPrefix("--ui-fixture-interface-zoom=") }),
           let level = Double(argument.dropFirst("--ui-fixture-interface-zoom=".count)) {
            return InterfaceZoom.level(level)
        }
#endif
        return usesVisualFixture ? 1 : InterfaceZoom.level(zoom)
    }
}
