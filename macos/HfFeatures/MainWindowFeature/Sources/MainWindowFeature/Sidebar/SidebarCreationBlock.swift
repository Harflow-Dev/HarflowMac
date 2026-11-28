// MARK: - SidebarCreationBlock

/// Why the New task and Workflows rows are dimmed. `nil` where the rows are enabled.
///
/// Precedence: a runtime that is not ready is `.setup`; once it is ready, a task store block is `.store`, which wins
/// over a listing error the setup gate claims (as `MainWindowGate.classify` does for the main pane); otherwise the
/// setup gate is `.setup`.
enum SidebarCreationBlock: Equatable, Sendable {
    /// The runtime is not ready, or the setup gate holds the sidebar.
    case setup
    /// The task store gate (`storeBlocksCreation`).
    case store

    /// The VoiceOver value of a dimmed creation row, for either reason.
    static let accessibilityValue = "Unavailable"

    /// The VoiceOver hint that gives the reason.
    var accessibilityHint: String {
        switch self {
        case .setup: "Available after Harflow finishes setting up."
        case .store: "Available after the task store is fixed in Settings."
        }
    }
}
