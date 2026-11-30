import AppKit
import SwiftUI

// MARK: - IsolatedNavigationSplit

/// SwiftUI's navigation split installs a scene-derived autosave name as it builds its native split.
/// This app-owned split keeps AppKit's sidebar behavior with its default, unnamed autosave state.
struct IsolatedNavigationSplit<Sidebar: View, Detail: View>: NSViewControllerRepresentable {
    let isSidebarCollapsed: Bool
    let sidebar: Sidebar
    let detail: Detail

    init(isSidebarCollapsed: Bool, @ViewBuilder sidebar: () -> Sidebar, @ViewBuilder detail: () -> Detail) {
        self.isSidebarCollapsed = isSidebarCollapsed
        self.sidebar = sidebar()
        self.detail = detail()
    }

    func makeNSViewController(context: Context) -> NSSplitViewController {
        let sidebarHost = NSHostingController(rootView: AnyView(sidebar.environment(\.self, context.environment)))
        let detailHost = NSHostingController(rootView: AnyView(detail.environment(\.self, context.environment)))
        sidebarHost.sizingOptions = []
        detailHost.sizingOptions = []

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarHost)
        sidebarItem.minimumThickness = 264
        sidebarItem.automaticMaximumThickness = 264
        sidebarItem.maximumThickness = 320
        // The shell owns collapse state and shows the rail when it toggles.
        sidebarItem.canCollapse = false
        sidebarItem.isCollapsed = isSidebarCollapsed

        let detailItem = NSSplitViewItem(viewController: detailHost)
        detailItem.automaticallyAdjustsSafeAreaInsets = true

        let controller = NSSplitViewController()
        controller.splitView.isVertical = true
        controller.splitView.dividerStyle = .thin
        controller.addSplitViewItem(sidebarItem)
        controller.addSplitViewItem(detailItem)
        return controller
    }

    func updateNSViewController(_ controller: NSSplitViewController, context: Context) {
        let sidebarItem = controller.splitViewItems[0]
        let detailItem = controller.splitViewItems[1]
        // Reuse both hosting roots so changes to the sidebar leave detail state mounted.
        (sidebarItem.viewController as? NSHostingController<AnyView>)?.rootView = AnyView(sidebar.environment(\.self, context.environment))
        (detailItem.viewController as? NSHostingController<AnyView>)?.rootView = AnyView(detail.environment(\.self, context.environment))
        if sidebarItem.isCollapsed != isSidebarCollapsed {
            sidebarItem.isCollapsed = isSidebarCollapsed
        }
    }
}
