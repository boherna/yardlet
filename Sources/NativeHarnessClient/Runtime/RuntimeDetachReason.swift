import Foundation

enum RuntimeDetachReason: String, Sendable, CaseIterable {
    case taskRemoved = "task-removed"
    case accountChange = "account-change"
    case workspaceRecovery = "workspace-recovery"
    case contextLimit = "context-limit"
    case permissionMode = "permission-mode"
    case memorySaver = "memory-saver"
    case nextMessageSuggestions = "next-message-suggestions"
    case cliChanged = "cli-changed"
    case signIn = "sign-in"
    case streamEnded = "stream-ended"
    case conversationEdit = "conversation-edit"

    var keepsConversation: Bool {
        switch self {
        case .taskRemoved, .conversationEdit: false
        case .accountChange, .workspaceRecovery, .contextLimit, .permissionMode, .memorySaver, .nextMessageSuggestions,
             .cliChanged, .signIn, .streamEnded: true
        }
    }
}
