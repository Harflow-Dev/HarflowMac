import AppKit
import HfTestUtilities
import SwiftUI
import Testing

// MARK: - NativeAXTreeTests

extension NativeAXSuites {

@MainActor @Suite(.serialized, EnhancedAccessibilityTrait()) struct NativeAXTreeTests {
    @Test func givenCyclesAndSharedChildren_whenWalked_thenEachObjectAppearsOnceInDocumentOrder() throws {
        // given
        let first = FakeNode()
        let second = FakeNode()
        let shared = FakeNode()
        first.identifier = "first"; second.identifier = "second"; shared.identifier = "shared"
        first.kids = [shared, second]
        second.kids = [shared, first] // cycle back to first
        let root = HostView()
        root.fakeChildren = [first, second]
        let window = mountedWindow(root)
        defer { window.close() }

        // when
        let tree = NativeAXTree(root: root)

        // then
        let ids = tree.elements.compactMap { NativeAXTree.string($0, .identifier) }
        #expect(ids == ["first", "shared", "second"])
        #expect(tree.elements.first === root)
        #expect(Set(tree.elements.map(ObjectIdentifier.init)).count == tree.elements.count)
    }

    @Test func givenViewsAndAccessibilityChildren_whenWalked_thenViewPreOrderWithEachAccessibilitySubtreeIsKept() throws {
        // given
        let root = HostView()
        let first = HostView()
        let second = HostView()
        let node = FakeNode()
        node.identifier = "fake-in-first"
        first.fakeChildren = [node]
        root.addSubview(first)
        root.addSubview(second)
        let window = mountedWindow(root)
        defer { window.close() }

        // when
        let tree = NativeAXTree(root: root)

        // then
        #expect(tree.elements.map { ObjectIdentifier($0) } == [root, first, node, second].map { ObjectIdentifier($0) })
    }

    @Test func givenTooDeepATree_whenWalked_thenAnIssueNamesThePathAndNothingIsSilentlyTruncated() throws {
        // given a chain of fake nodes deeper than the bound
        let root = HostView()
        var previous: FakeNode?
        var nodes: [FakeNode] = []
        for index in 0 ..< 12 {
            let node = FakeNode()
            node.identifier = "n\(index)"
            previous?.kids = [node]
            previous = node
            nodes.append(node)
        }
        root.fakeChildren = [nodes[0]]
        let window = mountedWindow(root)
        defer { window.close() }

        // when / then
        let deep = NativeAXTree.capturingIssues { NativeAXTree(root: root, limits: .init(maxDepth: 5, maxNodes: 1_000)) }
        #expect(deep.issues.count == 1, "exceeding the depth bound is reported once")
        #expect(deep.issues.first?.contains("deeper than 5") == true)
        #expect(deep.issues.first?.contains("FakeNode") == true, "the message names the path")
        let large = NativeAXTree.capturingIssues { NativeAXTree(root: root, limits: .init(maxDepth: 100, maxNodes: 4)) }
        #expect(large.issues.count == 1)
        #expect(large.issues.first?.contains("more than 4 elements") == true)
        let unbounded = NativeAXTree.capturingIssues { NativeAXTree(root: root) }
        #expect(unbounded.issues.isEmpty)
        #expect(unbounded.result.elements.count == 13, "the root view and twelve nodes; nothing dropped")
    }

    @Test func givenAttributedAndPlainStrings_whenMatched_thenBothAreRead() throws {
        // given
        let attributedTitle = FakeNode()
        attributedTitle.title = NSAttributedString(string: "Lane actions")
        let attributedLabel = FakeNode()
        attributedLabel.label = NSAttributedString(string: "Attributed label")
        let attributedValue = FakeNode()
        attributedValue.value = NSAttributedString(string: "Attributed value")
        let plain = FakeNode()
        plain.label = "Plain"
        let number = FakeNode()
        number.value = NSNumber(value: 1)
        let root = HostView()
        root.fakeChildren = [attributedTitle, attributedLabel, attributedValue, plain, number]
        let window = mountedWindow(root)
        defer { window.close() }

        // when
        let tree = NativeAXTree(root: root)

        // then
        #expect(tree.element("Lane actions") === attributedTitle)
        #expect(tree.element("Attributed label") === attributedLabel)
        #expect(tree.element("Attributed value") === attributedValue)
        #expect(tree.element("Plain") === plain)
        #expect(tree.element("1") == nil, "a numeric value is not text")
        #expect(NativeAXTree.rawValue(number) as? NSNumber == 1)
    }

    @Test func givenSeveralFieldsMatch_whenLookedUp_thenFirstInDocumentOrderWinsAndIdentifierLookupReadsIdentifiersOnly() throws {
        // given
        let byLabel = FakeNode()
        byLabel.label = "Send"
        let byIdentifier = FakeNode()
        byIdentifier.identifier = "Send"
        let root = HostView()
        root.fakeChildren = [byLabel, byIdentifier]
        let window = mountedWindow(root)
        defer { window.close() }

        // when
        let tree = NativeAXTree(root: root)

        // then
        #expect(tree.element("Send") === byLabel)
        #expect(tree.elements(matching: "Send").count == 2)
        #expect(tree.element(identifier: "Send") === byIdentifier)
        #expect(tree.elements(identifier: "Missing").isEmpty)
    }

    @Test func givenTheTextInteractionPair_whenDistinctMatchesAreCounted_thenTheNodeIsFoldedIntoItsView() throws {
        // given — a text-interaction view and its own child node carry the same string
        let view = FakeAppKitTextInteractionView()
        let node = FakeNode()
        node.value = "selectable text"
        node.parent = view
        view.fakeChildren = [node]
        let root = HostView()
        root.addSubview(view)
        let window = mountedWindow(root)
        defer { window.close() }

        // when
        let tree = NativeAXTree(root: root)

        // then
        #expect(tree.elements(matching: "selectable text").count == 2)
        #expect(tree.distinctElements(matching: "selectable text").count == 1)
        #expect(tree.distinctElements(matching: "selectable text").first === view)
    }

    @Test func givenTwoGenuineMatchingNodes_whenDistinctMatchesAreCounted_thenBothStayDistinct() throws {
        // given — a parent and child that both match, neither a text-interaction view
        let parent = FakeNode()
        let child = FakeNode()
        parent.label = "Same"
        child.label = "Same"
        child.parent = parent
        parent.kids = [child]
        let root = HostView()
        root.fakeChildren = [parent]
        let window = mountedWindow(root)
        defer { window.close() }

        // when
        let tree = NativeAXTree(root: root)

        // then
        #expect(tree.distinctElements(matching: "Same").count == 2)
    }

    @Test func givenAnAccessibilitySubtree_whenCollected_thenSubviewsAreNotWalked() throws {
        // given
        let root = HostView()
        let node = FakeNode()
        node.identifier = "own-child"
        root.fakeChildren = [node]
        let subview = HostView()
        let hidden = FakeNode()
        hidden.identifier = "subview-child"
        subview.fakeChildren = [hidden]
        root.addSubview(subview)
        let window = mountedWindow(root)
        defer { window.close() }

        // when
        let subtree = NativeAXTree.accessibilitySubtree(of: root)

        // then
        #expect(subtree.map { ObjectIdentifier($0) } == [root, node].map { ObjectIdentifier($0) })
        #expect(NativeAXTree(root: root).elements.count == 4)
    }

    @Test func givenValueOnlyStaticText_whenCollected_thenItsStringIsReturned() throws {
        // given
        let text = FakeNode()
        text.role = NSAccessibility.Role.staticText.rawValue
        text.value = "Only a value"
        let other = FakeNode()
        other.role = NSAccessibility.Role.button.rawValue
        other.value = "Not text"
        let root = HostView()
        root.fakeChildren = [text, other]
        let window = mountedWindow(root)
        defer { window.close() }

        // when
        let tree = NativeAXTree(root: root)

        // then
        #expect(tree.staticTexts() == ["Only a value"])
        #expect(tree.elements(role: NSAccessibility.Role.button.rawValue).count == 1)
    }

    @Test func givenTheSelectableTextMarker_whenLabelAndTitleAreRead_thenOnlyIdentifierAndValueAreTouched() throws {
        // given
        FakeAppKitTextInteractionView.forbiddenReads = 0
        let root = HostView()
        let selectable = FakeAppKitTextInteractionView()
        root.addSubview(selectable)
        let window = mountedWindow(root)
        defer { window.close() }

        // when
        let tree = NativeAXTree(root: root)
        _ = tree.element("label")
        _ = tree.element("title")
        _ = NativeAXTree.string(selectable, .label)
        _ = NativeAXTree.string(selectable, .title)

        // then
        #expect(FakeAppKitTextInteractionView.forbiddenReads == 0)
        #expect(tree.element("selectable text") === selectable)
        #expect(tree.element(identifier: "selectable-id") === selectable)
        #expect(tree.staticTexts() == ["selectable text"])
    }

    @Test func givenAWindowAwayFromTheOrigin_whenFramesAreRead_thenWindowAndScreenCoordinatesDiffer() throws {
        // given
        let root = NSView()
        let child = NSView(frame: CGRect(x: 10, y: 20, width: 50, height: 30))
        root.addSubview(child)
        let window = mountedWindow(root)
        defer { window.close() }
        window.setFrameOrigin(CGPoint(x: 120, y: 340))

        // when
        let tree = NativeAXTree(root: root)

        // then — the content view fills the borderless-less window's content area, so its child sits at (10, 20) there.
        let inWindow = try #require(tree.frame(of: child))
        let onScreen = try #require(tree.screenFrame(of: child))
        let contentOrigin = window.convertToScreen(CGRect(origin: .zero, size: .zero)).origin
        #expect(inWindow == CGRect(x: 10, y: 20, width: 50, height: 30))
        #expect(onScreen.origin.x == contentOrigin.x + 10)
        #expect(onScreen.origin.y == contentOrigin.y + 20)
        #expect(onScreen.origin != inWindow.origin)
    }

    @Test func givenATreeThatChangesBetweenPolls_whenWalkedAgain_thenTheNewTreeIsSeen() throws {
        // given
        let root = HostView()
        let node = FakeNode()
        node.identifier = "late"
        let window = mountedWindow(root)
        defer { window.close() }
        #expect(NativeAXTree(root: root).element("late") == nil)

        // when
        root.fakeChildren = [node]

        // then
        #expect(NativeAXTree(root: root).element("late") === node)
        root.fakeChildren = []
        #expect(NativeAXTree(root: root).element("late") == nil)
    }

    @Test func givenAnAccessibilityPress_whenPerformed_thenTheHandlerReportsIt() throws {
        // given
        final class Pressable: NSObject {
            var pressed = false
            @objc func accessibilityPerformPress() -> Bool { pressed = true; return true }
        }
        let target = Pressable()

        // then
        #expect(NativeAXTree.press(NSObject()) == false)
        #expect(NativeAXTree.press(target))
        #expect(target.pressed)
    }
}

// MARK: - NativeAXTreeSwiftUITests

@MainActor @Suite(.serialized, EnhancedAccessibilityTrait()) struct NativeAXTreeSwiftUITests {
    private struct Selectable: View {
        @State var phase = 0
        var body: some View {
            VStack(alignment: .leading) {
                Text("Selectable alpha \(phase)").textSelection(.enabled)
                Text("Plain beta")
                Button("Bump") { phase += 1 }.accessibilityIdentifier("bump-id")
            }
            .padding()
        }
    }

    private func mount(_ view: some View) -> (NSHostingView<AnyView>, NSWindow) {
        let host = NSHostingView(rootView: AnyView(view))
        return (host, mountedWindow(host))
    }

    @Test func givenSelectableText_whenReadColdAndAfterAStateChange_thenItsTextIsFoundWithoutReadingLabels() throws {
        // given
        let (host, window) = mount(Selectable())
        defer { window.close() }
        pump()

        // when — a cold read, then a state change through the accessibility press
        let cold = NativeAXTree(root: host)
        #expect(cold.element("Selectable alpha 0") != nil)
        #expect(cold.staticTexts().filter { $0 == "Selectable alpha 0" }.count == 1)
        let bump = try #require(cold.element(identifier: "bump-id"))
        #expect(cold.press(bump))
        pump()

        // then
        let changed = NativeAXTree(root: host)
        #expect(changed.element("Selectable alpha 1") != nil)
        #expect(changed.element("Selectable alpha 0") == nil)
        #expect(changed.element("Plain beta") != nil)
        #expect(changed.staticTexts().filter { $0 == "Selectable alpha 1" }.count == 1)
    }

    @Test func givenATableHostedSwiftUIRow_whenWalked_thenItsTextIsReachable() throws {
        // given
        final class Source: NSObject, NSTableViewDataSource, NSTableViewDelegate {
            func numberOfRows(in tableView: NSTableView) -> Int { 2 }
            func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
                NSHostingView(rootView: Text(row == 0 ? "Table row alpha" : "Table row beta"))
            }
        }
        let source = Source()
        let table = NSTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c"))
        column.width = 280
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 28
        table.dataSource = source
        table.delegate = source
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        scroll.documentView = table
        let window = mountedWindow(scroll, size: CGSize(width: 300, height: 200))
        defer { window.close(); _ = source }
        table.reloadData()
        pump()

        // when
        let tree = NativeAXTree(root: scroll)

        // then
        #expect(tree.element("Table row alpha") != nil)
        #expect(tree.element("Table row beta") != nil)
        #expect(tree.element("Table row gamma") == nil)
    }
}

// MARK: - NativeAXTreeEnhancedScopeTests

@MainActor @Suite(.serialized) struct NativeAXTreeEnhancedScopeTests {
    private let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")

    private func setBaseline(_ enabled: Bool) {
        _ = NSApplication.shared
        NSApplication.shared.accessibilitySetValue(enabled, forAttribute: attribute)
    }

    @Test func givenAScopeThatThrows_whenItExits_thenThePreviousSettingIsRestored() throws {
        // given
        setBaseline(false)
        #expect(!NativeAXTree.isEnhancedAccessibilityEnabled)

        // when
        #expect(throws: Boom.self) {
            try NativeAXTree.withEnhancedAccessibility {
                #expect(NativeAXTree.isEnhancedAccessibilityEnabled)
                throw Boom()
            }
        }

        // then
        #expect(!NativeAXTree.isEnhancedAccessibilityEnabled)
    }

    @Test func givenAnUnsetBaseline_whenAScopeExits_thenTheSettingIsOffAgain() throws {
        // given — the attribute has never been written, so it reads back as nil
        _ = NSApplication.shared
        NSApplication.shared.accessibilitySetValue(nil, forAttribute: attribute)

        // when
        NativeAXTree.withEnhancedAccessibility { #expect(NativeAXTree.isEnhancedAccessibilityEnabled) }

        // then
        #expect(!NativeAXTree.isEnhancedAccessibilityEnabled)
    }

    @Test func givenAnEnabledBaseline_whenAScopeExits_thenItStaysEnabled() throws {
        // given
        setBaseline(true)
        defer { setBaseline(false) }

        // when
        NativeAXTree.withEnhancedAccessibility { #expect(NativeAXTree.isEnhancedAccessibilityEnabled) }

        // then
        #expect(NativeAXTree.isEnhancedAccessibilityEnabled)
    }

    @Test func givenOverlappingScopes_whenReleasedOutOfOrder_thenTheSettingReturnsOnlyAfterTheLastRelease() throws {
        // given
        setBaseline(false)
        let first = NativeAXTree.enableEnhancedAccessibility()
        let second = NativeAXTree.enableEnhancedAccessibility()
        #expect(NativeAXTree.isEnhancedAccessibilityEnabled)

        // when
        first.release()
        first.release() // idempotent
        #expect(NativeAXTree.isEnhancedAccessibilityEnabled, "the second claim is still held")
        second.release()

        // then
        #expect(!NativeAXTree.isEnhancedAccessibilityEnabled)
    }

    @Test func givenNestedScopes_whenInnerExits_thenOuterStillHolds() async throws {
        // given
        setBaseline(false)

        // when / then
        await NativeAXTree.withEnhancedAccessibility {
            await NativeAXTree.withEnhancedAccessibility {}
            #expect(NativeAXTree.isEnhancedAccessibilityEnabled)
        }
        #expect(!NativeAXTree.isEnhancedAccessibilityEnabled)
    }

    @Test func givenEnhancedAccessibilityOff_whenATreeIsBuilt_thenAnIssueIsRecorded() throws {
        // given
        setBaseline(false)
        let view = NSView()

        // when / then
        let captured = NativeAXTree.capturingIssues { NativeAXTree(root: view) }
        #expect(captured.issues.count == 1)
        #expect(captured.issues.first?.contains("AXEnhancedUserInterface") == true)
    }
}
}
