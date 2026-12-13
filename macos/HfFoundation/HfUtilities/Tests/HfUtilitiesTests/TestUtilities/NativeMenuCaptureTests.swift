import AppKit
import HfTestUtilities
import SwiftUI
import Testing

extension NativeAXSuites {

// MARK: - NativeMenuCaptureTests

@MainActor @Suite(.serialized, EnhancedAccessibilityTrait()) struct NativeMenuCaptureTests {
    private struct MenuView: View {
        var body: some View {
            Menu {
                Button("Item one") {}
                Button("Item two") {}
            } label: { Label("Lane actions", systemImage: "ellipsis") }
                .accessibilityLabel("Lane actions")
        }
    }

    @Test func givenASwiftUIMenu_whenItsAccessibilityNodeIsPressed_thenTheRealMenuItemsAreCaptured() throws {
        // given
        let host = NSHostingView(rootView: MenuView())
        let window = mountedWindow(host)
        defer { window.close() }
        pump()
        let tree = NativeAXTree(root: host)
        let node = try #require(tree.elements(role: NSAccessibility.Role.menuButton.rawValue).first)

        // when
        let capture = NativeMenuCapture()
        let menu = capture.open(pressing: node)

        // then
        #expect(!capture.timedOut)
        #expect(menu?.items.map(\.title) == ["Item one", "Item two"])
    }

    @Test func givenAnElementThatRefusesThePress_whenOpened_thenNothingIsCapturedAndNoTimeoutIsReported() throws {
        // given
        let capture = NativeMenuCapture()

        // when
        let outcome = NativeAXTree.capturingIssues { capture.open(pressing: NSObject(), timeout: 0.2) }

        // then
        #expect(outcome.result == nil)
        #expect(outcome.issues.isEmpty)
        #expect(!capture.timedOut)
    }

    @Test func givenAPressableElementWhoseWindowIsNotKey_whenItOpensNoMenu_thenNoEscapeIsPosted() throws {
        // given — a node that resolves to a window which is not the key window
        final class Inert: NSObject {
            weak var owner: NSView?
            @objc func accessibilityPerformPress() -> Bool { true }
            @objc func accessibilityParent() -> Any? { owner }
        }
        let content = NSView()
        let window = mountedWindow(content)
        defer { window.close() }
        let other = mountedWindow(NSView())
        defer { other.close() }
        other.makeKey()
        let node = Inert()
        node.owner = content
        let capture = NativeMenuCapture()

        // when
        let outcome = NativeAXTree.capturingIssues { capture.open(pressing: node, timeout: 0.2) }

        // then
        #expect(outcome.result == nil)
        #expect(capture.timedOut)
        #expect(outcome.issues.count == 1)
        #expect(!capture.sentEscape, "the Escape fallback is aimed only at the element's own window, and only when that is key")
        #expect(NativeMenuCapture.owningWindow(of: node) === window)
    }

    @Test func givenAMenuThatOpensAfterTheDeadline_whenOpened_thenItIsCancelledAndTheRunDoesNotHang() throws {
        // given — a pressable element whose real NSMenu begins tracking only after the timeout
        @MainActor final class LateOpener: NSObject {
            let view: NSView
            private(set) var returnedFromTracking = false
            private var timer: Timer?
            init(view: NSView) { self.view = view }
            @objc func accessibilityPerformPress() -> Bool {
                let delayed = Timer(timeInterval: 0.35, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        let menu = NSMenu()
                        menu.addItem(NSMenuItem(title: "Late", action: nil, keyEquivalent: ""))
                        menu.popUp(positioning: nil, at: .zero, in: self.view)
                        self.returnedFromTracking = true
                    }
                }
                RunLoop.main.add(delayed, forMode: .common)
                timer = delayed
                return true
            }

            func cancel() { timer?.invalidate() }
        }
        let content = NSView()
        let window = mountedWindow(content)
        defer { window.close() }
        let node = LateOpener(view: content)
        defer { node.cancel() }
        let capture = NativeMenuCapture()

        // when
        let outcome = NativeAXTree.capturingIssues { capture.open(pressing: node, in: window, timeout: 0.2) }
        for _ in 0 ..< 50 where !node.returnedFromTracking { pump(1) }

        // then — the timeout outcome stands, and the late menu was cancelled rather than left tracking
        #expect(outcome.result == nil)
        #expect(capture.timedOut)
        #expect(node.returnedFromTracking, "the late menu began tracking and was cancelled")
    }

    @Test func givenAPressableElementThatOpensNoMenu_whenOpened_thenTheTimeoutIsBoundedAndReported() throws {
        // given
        final class Inert: NSObject {
            @objc func accessibilityPerformPress() -> Bool { true }
        }
        let capture = NativeMenuCapture()

        // when
        let started = Date()
        let outcome = NativeAXTree.capturingIssues { capture.open(pressing: Inert(), timeout: 0.3) }

        // then
        #expect(outcome.result == nil)
        #expect(capture.timedOut)
        #expect(outcome.issues.count == 1)
        #expect(outcome.issues.first?.contains("opened no menu") == true)
        #expect(Date().timeIntervalSince(started) < 3)
    }

    @Test func givenTheDeadlinePassesBeforeTheTimerRuns_whenTheMenuOpensLate_thenItIsTreatedAsLate() throws {
        // given — the press blocks the main thread past the deadline, so the timeout timer cannot have run when the menu begins
        @MainActor final class BlockingOpener: NSObject {
            let view: NSView
            private(set) var returnedFromTracking = false
            private var timer: Timer?
            init(view: NSView) { self.view = view }
            @objc func accessibilityPerformPress() -> Bool {
                let delayed = Timer(timeInterval: 0.01, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        let menu = NSMenu()
                        menu.addItem(NSMenuItem(title: "Blocked", action: nil, keyEquivalent: ""))
                        menu.popUp(positioning: nil, at: .zero, in: self.view)
                        self.returnedFromTracking = true
                    }
                }
                RunLoop.main.add(delayed, forMode: .common)
                timer = delayed
                Thread.sleep(forTimeInterval: 0.35)
                return true
            }

            func cancel() { timer?.invalidate() }
        }
        let content = NSView()
        let window = mountedWindow(content)
        defer { window.close() }
        let node = BlockingOpener(view: content)
        defer { node.cancel() }
        let capture = NativeMenuCapture()

        // when
        let outcome = NativeAXTree.capturingIssues { capture.open(pressing: node, in: window, timeout: 0.2) }
        for _ in 0 ..< 50 where !node.returnedFromTracking { pump(1) }

        // then — the menu began after the deadline: it is cancelled and never returned as a success
        #expect(outcome.result == nil)
        #expect(capture.timedOut)
        #expect(outcome.issues.count == 1)
        #expect(node.returnedFromTracking)
    }

    private func hostedPopUp(pullsDown: Bool) -> (button: NSPopUpButton, window: NSWindow) {
        let button = NSPopUpButton(frame: CGRect(x: 20, y: 100, width: 200, height: 26), pullsDown: pullsDown)
        button.addItems(withTitles: ["Title", "Item one", "Item two"])
        let content = NSView()
        let window = mountedWindow(content)
        content.addSubview(button)
        window.makeKeyAndOrderFront(nil)
        pump()
        return (button, window)
    }

    @Test(arguments: [true, false])
    func givenARealPopUpButtonInAKeyWindow_whenItIsPressed_thenItsMenuIsCapturedAndTrackingIsCancelled(pullsDown: Bool) throws {
        // given
        let (button, window) = hostedPopUp(pullsDown: pullsDown)
        defer { window.close() }
        let capture = NativeMenuCapture()

        // when
        let outcome = NativeAXTree.capturingIssues { capture.open(pressing: button, in: window, timeout: 3) }

        // then
        #expect(outcome.issues.isEmpty, "\(outcome.issues)")
        #expect(!capture.timedOut)
        #expect(outcome.result === button.menu)
        #expect(outcome.result?.items.map(\.title) == button.menu?.items.map(\.title))
        #expect(outcome.result?.items.map(\.title) == ["Title", "Item one", "Item two"])
    }

    @Test func givenAPopUpButtonInsideAContainerView_whenTheContainerIsOpened_thenTheButtonsMenuIsCaptured() throws {
        // given
        let (button, window) = hostedPopUp(pullsDown: false)
        defer { window.close() }
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let wrapper = NSView(frame: container.bounds)
        container.addSubview(wrapper)
        button.removeFromSuperview()
        wrapper.addSubview(button)
        window.contentView?.addSubview(container)
        let capture = NativeMenuCapture()

        // when
        let outcome = NativeAXTree.capturingIssues { capture.open(pressing: container, in: window, timeout: 3) }

        // then
        #expect(outcome.issues.isEmpty, "\(outcome.issues)")
        #expect(outcome.result === button.menu)
    }

    @Test func givenAPopUpButtonsCell_whenItIsOpened_thenTheButtonsMenuIsCaptured() throws {
        // given
        let (button, window) = hostedPopUp(pullsDown: false)
        defer { window.close() }
        let cell = try #require(button.cell as? NSPopUpButtonCell)
        let capture = NativeMenuCapture()

        // when
        let outcome = NativeAXTree.capturingIssues { capture.open(pressing: cell, in: window, timeout: 3) }

        // then
        #expect(outcome.issues.isEmpty, "\(outcome.issues)")
        #expect(outcome.result === button.menu)
    }

    @Test func givenADisabledPopUpButton_whenItIsOpened_thenTheTimeoutIsBoundedAndReported() throws {
        // given
        let (button, window) = hostedPopUp(pullsDown: false)
        defer { window.close() }
        button.isEnabled = false
        let capture = NativeMenuCapture()

        // when
        let started = Date()
        let outcome = NativeAXTree.capturingIssues { capture.open(pressing: button, in: window, timeout: 0.3) }

        // then
        #expect(outcome.result == nil)
        #expect(capture.timedOut)
        #expect(outcome.issues.count == 1)
        #expect(Date().timeIntervalSince(started) < 3)
    }

    @Test func givenAContainerWithTwoPopUpButtons_whenItIsOpened_thenNothingIsOpenedAndNoIssueIsRecorded() throws {
        // given
        let (first, window) = hostedPopUp(pullsDown: false)
        defer { window.close() }
        let second = NSPopUpButton(frame: CGRect(x: 20, y: 60, width: 200, height: 26), pullsDown: false)
        second.addItems(withTitles: ["Other"])
        let container = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        first.removeFromSuperview()
        container.addSubview(first)
        container.addSubview(second)
        window.contentView?.addSubview(container)
        let capture = NativeMenuCapture()

        // when
        let outcome = NativeAXTree.capturingIssues { capture.open(pressing: container, in: window, timeout: 0.3) }

        // then
        #expect(outcome.result == nil)
        #expect(!capture.timedOut)
        #expect(outcome.issues.isEmpty, "\(outcome.issues)")
    }
}
}
