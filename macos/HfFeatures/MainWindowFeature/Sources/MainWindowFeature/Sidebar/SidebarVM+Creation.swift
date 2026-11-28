// MARK: - SidebarVM + Creation

extension SidebarVM {
    /// The single source of the dimmed rows' announced reason (`creationIsAvailable` is `creationBlock == nil`).
    /// Precedence: a runtime that is not ready is `.setup`; once it is ready, the task store gate wins over a listing
    /// error that `showsSetupGate` claims, as `MainWindowGate.classify` does for the main pane; then the setup gate.
    var creationBlock: SidebarCreationBlock? {
        if !runtimeSetupState.isReady { return .setup }
        if storeBlocksCreation { return .store }
        return showsSetupGate ? .setup : nil
    }
}
