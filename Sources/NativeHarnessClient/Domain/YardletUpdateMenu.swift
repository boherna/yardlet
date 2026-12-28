#if os(Windows)
import Foundation

enum YardletUpdateMenu: Hashable {
    case install
    case checkForUpdates
    case waiting
    case cancelWaiting

    static func items(isWaiting: Bool, checksForUpdates: Bool = false) -> [Self] {
        isWaiting ? [.waiting, .cancelWaiting] : [checksForUpdates ? .checkForUpdates : .install]
    }

    var title: String {
        switch self {
        case .install: L10n.string("Install Update…")
        case .checkForUpdates: L10n.string("Check for Updates…")
        case .waiting: L10n.string("Waiting to Update")
        case .cancelWaiting: L10n.string("Cancel Update")
        }
    }

    func isEnabled(canCheckForUpdates: Bool = true) -> Bool {
        switch self {
        case .waiting: false
        case .checkForUpdates: canCheckForUpdates
        case .install, .cancelWaiting: true
        }
    }

    var help: String? {
        self == .waiting ? L10n.string("Yardlet installs the update and restarts once no task is running.") : nil
    }
}

extension MenuBarMenu {
    enum UpdateLine: Equatable, Sendable {
        case ready(build: String?)
        case waiting

        var title: String {
            switch self {
            case .ready: L10n.string("Restart to update")
            case .waiting: L10n.string("Waiting to Update")
            }
        }

        var help: String {
            switch self {
            case let .ready(build): [title, build].compactMap { $0 }.joined(separator: " · ")
            case .waiting: L10n.string("Yardlet installs the update and restarts once no task is running.")
            }
        }
    }
}
#endif
