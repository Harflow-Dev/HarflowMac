//
//  MainWindowConfiguratorTests.swift
//  HarflowTests
//
//  Decision 6 ("Full screen"): a pure-function test for
//  `MainWindowConfigurator.fullScreenCollectionBehavior(_:)`. A bitmask test can't prove the SwiftUI
//  window itself was configured — that's the manual ⌃⌘F check in the settled plan — but it does
//  prove the logic: incompatible flags are removed, `.fullScreenPrimary` is inserted, unrelated flags
//  survive, and applying it twice is a no-op past the first application.
//

import AppKit
@testable import Harflow
import Testing

@Suite struct MainWindowConfiguratorTests {

    @Test func givenFullScreenAuxiliary_whenApplied_thenItIsRemovedAndPrimaryIsInserted() {
        // given
        let behavior: NSWindow.CollectionBehavior = [.fullScreenAuxiliary]

        // when
        let result = MainWindowConfigurator.fullScreenCollectionBehavior(behavior)

        // then
        #expect(!result.contains(.fullScreenAuxiliary))
        #expect(result.contains(.fullScreenPrimary))
    }

    @Test func givenFullScreenNone_whenApplied_thenItIsRemovedAndPrimaryIsInserted() {
        // given
        let behavior: NSWindow.CollectionBehavior = [.fullScreenNone]

        // when
        let result = MainWindowConfigurator.fullScreenCollectionBehavior(behavior)

        // then
        #expect(!result.contains(.fullScreenNone))
        #expect(result.contains(.fullScreenPrimary))
    }

    @Test func givenUnrelatedFlags_whenApplied_thenTheySurvive() {
        // given
        let behavior: NSWindow.CollectionBehavior = [.moveToActiveSpace, .managed, .fullScreenAuxiliary]

        // when
        let result = MainWindowConfigurator.fullScreenCollectionBehavior(behavior)

        // then
        #expect(result.contains(.moveToActiveSpace))
        #expect(result.contains(.managed))
        #expect(result.contains(.fullScreenPrimary))
        #expect(!result.contains(.fullScreenAuxiliary))
    }

    @Test func givenTheResult_whenAppliedAgain_thenItIsANoOp() {
        // given
        let behavior: NSWindow.CollectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .fullScreenNone]
        let once = MainWindowConfigurator.fullScreenCollectionBehavior(behavior)

        // when
        let twice = MainWindowConfigurator.fullScreenCollectionBehavior(once)

        // then
        #expect(twice == once)
    }

    @MainActor
    @Test func givenAWindow_whenConfigured_thenItGetsTheFullScreenFix() {
        // given
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.collectionBehavior = [.fullScreenAuxiliary]

        // when
        MainWindowConfigurator.configure(window, isolated: false)

        // then
        #expect(window.collectionBehavior.contains(.fullScreenPrimary))
        #expect(!window.collectionBehavior.contains(.fullScreenAuxiliary))
    }
}

// MARK: - Frame autosave clearing

extension MainWindowConfiguratorTests {

    @MainActor
    private func makeWindowWithSplitView(autosaveName: String) -> (window: NSWindow, split: NSSplitView) {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        let container = NSView()
        let split = NSSplitView()
        split.autosaveName = autosaveName
        container.addSubview(split)
        window.contentView = container
        // The window's own autosave name is deliberately not set here: AppKit saves the frame into
        // UserDefaults.standard as soon as a name is set, which would write into the test runner's domain.
        return (window, split)
    }

    @MainActor
    @Test func givenAnIsolatedIdentity_whenAutosaveIsDisabled_thenSplitViewNamesAreCleared() {
        // given
        let (window, split) = makeWindowWithSplitView(autosaveName: "SidebarNavigationSplitView")

        // when
        MainWindowConfigurator.disableFrameAutosave(in: window, isolated: true)

        // then
        #expect(window.frameAutosaveName.isEmpty)
        #expect((split.autosaveName ?? "").isEmpty)
    }

    @MainActor
    @Test func givenTheProductionIdentity_whenAutosaveIsDisabled_thenTheSplitViewNameStaysUntouched() {
        // given
        let (window, split) = makeWindowWithSplitView(autosaveName: "SidebarNavigationSplitView")

        // when
        MainWindowConfigurator.disableFrameAutosave(in: window, isolated: false)

        // then
        #expect(split.autosaveName == "SidebarNavigationSplitView")
    }
}
