//
//  SidebarVMTests+SetupGate.swift
//  MainWindowFeatureTests
//
//  The contract and capability gates replace the sidebar body with the setup line. Same harness and suite as
//  SidebarVMTests.
//

import Combine
import Foundation
import HfCommon
import HfRepository
import HfTestUtilities
@testable import MainWindowFeature
import Mockable
import MonitorCore
import Testing

@MainActor
extension SidebarVMTests {

    // MARK: - Setup gate

    func givenContractError() -> ToolError { .unsupportedVersion(tool: "harflow-ctl", version: "2") }

    @Test func givenAContractRefusal_whenListed_thenTheSetupGateShowsAndNoListErrorLinePrints() async {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.didAppear()
        await sut.waitForPresentation()
        #expect(!sut.showsSetupGate)
        // when
        harness.listErrorSubject.send(givenContractError())
        await waitUntil { sut.showsSetupGate }
        // then
        #expect(sut.listErrorMessage == nil)
        #expect(sut.runtimeSetupState.isReady)
    }

    @Test func givenAContractGate_whenTheErrorClears_thenTheSetupGateHides() async {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.didAppear()
        harness.listErrorSubject.send(givenContractError())
        await waitUntil { sut.showsSetupGate }
        // when
        harness.listErrorSubject.send(nil)
        await waitUntil { !sut.showsSetupGate }
        // then
        #expect(!sut.showsSetupGate)
        #expect(sut.listErrorMessage == nil)
    }

    @Test func givenACapabilityRefusal_whenListed_thenTheSetupGateShows() async {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.didAppear()
        // when
        harness.listErrorSubject.send(WireEnvelope.incompatibility(WireEnvelope.Detail.missingContract("events.v1")))
        await waitUntil { sut.showsSetupGate }
        // then
        #expect(sut.listErrorMessage == nil)
    }

    @Test func givenAnotherListingFailure_whenNothingIsListedYet_thenNoSetupGateShowsAndTheLineKeepsItsMessage() async {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.didAppear()
        let error = ToolError.timedOut(tool: "harflow-ctl task-list-page", seconds: 30)
        // when
        harness.listErrorSubject.send(error)
        await waitUntil { sut.listErrorMessage != nil }
        // then
        #expect(!sut.showsSetupGate)
        #expect(sut.listErrorMessage == error.message)
    }

    @Test func givenASetupGate_whenNewSessionAndNewWorkflowAreTapped_thenRoutingIsNotCalled() async {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.didAppear()
        harness.listErrorSubject.send(givenContractError())
        await waitUntil { sut.showsSetupGate }
        // when
        sut.didTapNewSession()
        sut.didTapNewWorkflow()
        // then
        verify(harness.routing).openNewSession().called(0)
        verify(harness.routing)
.select(.matching { destination in
            if case .newWorkflow = destination { return true }
            return false
        })
.called(0)
    }

    @Test func givenNoGate_whenNewSessionIsTapped_thenRoutingOpensIt() async {
        // given
        let harness = makeSUT()
        harness.sut.didAppear()
        // when
        harness.sut.didTapNewSession()
        // then
        verify(harness.routing).openNewSession().called(1)
    }

    @Test func givenAStandingContractError_whenTheSidebarIsCreated_thenTheSetupGateShowsBeforeAnyEmission() {
        // given
        let useCase = MockSidebarUseCase()
        let routing = MockSidebarRouting()
        given(useCase).connectionLine.willReturn("connecting…")
        given(useCase).backendCatalog.willReturn(.empty)
        given(useCase).listError.willReturn(givenContractError())
        given(useCase).hasListed.willReturn(false)
        stubAppearance(useCase)
        given(routing).selection.willReturn(nil)
        given(routing).retryLoadingWork().willReturn()
        // when
        let sut = SidebarVM(useCase: useCase, routing: routing, visibility: FakeMonitorVisibility(), scheduler: CapturingScheduler())
        // then
        #expect(sut.showsSetupGate)
    }

    // MARK: - Update failed

    func givenUpdateFailed() -> RuntimeSetupState {
        .updateFailed(message: "Package verification failed.", installedVersion: "0.0.13", requiredVersion: "0.0.14")
    }

    @Test func givenAFailedUpdateAndNothingListed_whenObserved_thenTheSetupLineShowsAndCreationIsBlocked() async {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.didAppear()
        // when
        sut.applyRuntimeSetup(givenUpdateFailed())
        // then
        #expect(sut.showsSetupGate)
        #expect(!sut.creationIsAvailable)
    }

    @Test func givenAFailedUpdateAndAListing_whenObserved_thenThePopulatedSidebarStaysWithCreationBlocked() async {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.didAppear()
        harness.hasListedSubject.send(true)
        await waitUntil { sut.latestHasListed }
        // when
        sut.applyRuntimeSetup(givenUpdateFailed())
        sut.didTapNewSession()
        sut.didTapNewWorkflow()
        sut.didSelect(.newSession)
        sut.didSelect(.task("abc123"))
        // then
        #expect(!sut.showsSetupGate)
        #expect(!sut.creationIsAvailable)
        verify(harness.routing).openNewSession().called(0)
        verify(harness.routing).select(.value(.newSession)).called(0)
        verify(harness.routing).select(.value(.task("abc123"))).called(1)
    }

    @Test func givenAFailedUpdateWithAListing_whenTheListingIsLostOrSetupBecomesReady_thenTheGateFollows() async {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.didAppear()
        harness.hasListedSubject.send(true)
        await waitUntil { sut.latestHasListed }
        sut.applyRuntimeSetup(givenUpdateFailed())
        #expect(!sut.showsSetupGate)
        // when
        sut.applyRuntimeSetup(.installing)
        // then
        #expect(sut.showsSetupGate)
        // when
        sut.applyRuntimeSetup(givenUpdateFailed())
        sut.applyRuntimeSetup(.ready)
        // then
        #expect(!sut.showsSetupGate)
        #expect(sut.creationIsAvailable)
    }

    @Test func givenAFailedUpdateWithAListing_whenAContractGateOwnsTheListingError_thenTheSetupLineShows() async {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.didAppear()
        harness.hasListedSubject.send(true)
        await waitUntil { sut.latestHasListed }
        sut.applyRuntimeSetup(givenUpdateFailed())
        #expect(!sut.showsSetupGate)
        // when
        harness.listErrorSubject.send(givenContractError())
        await waitUntil { sut.showsSetupGate }
        // then
        #expect(!sut.creationIsAvailable)
    }

    @Test func givenAFailedUpdateWithoutAListing_whenTheFirstListingArrives_thenThePopulatedSidebarShows() async {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.didAppear()
        sut.applyRuntimeSetup(givenUpdateFailed())
        #expect(sut.showsSetupGate)
        // when
        harness.hasListedSubject.send(true)
        await waitUntil { !sut.showsSetupGate }
        // then
        #expect(!sut.creationIsAvailable)
    }

    // MARK: - Task store gate (the sidebar body stays; creation is blocked)

    func givenStoreRefusal() -> StoreRecoveryState {
        .incompatible(.structuredRefusal(
            code: "state_incompatible", message: "Unsupported state root: foreign store marker",
            data: ["reason": .string("foreign_store"), "state_root": .string("/tmp/harflow-state")]
        ))
    }

    @Test func givenAStoreRefusal_whenObserved_thenTheBodyStaysAndCreationIsBlocked() {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        #expect(sut.creationIsAvailable)
        // when
        sut.applyStoreRecovery(givenStoreRefusal())
        // then
        #expect(!sut.showsSetupGate)
        #expect(sut.storeNeedsAttention)
        #expect(!sut.creationIsAvailable)
    }

    @Test(arguments: [MonitorDestination.newSession, .workflowLibrary, .workflow("draft")])
    func givenAStoreRefusal_whenACreationRowIsSelected_thenSelectionIsUnchangedAndNothingIsRouted(destination: MonitorDestination) {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.applyStoreRecovery(givenStoreRefusal())
        let before = sut.selection
        // when
        sut.didSelect(destination)
        sut.didTapNewSession()
        sut.didTapNewWorkflow()
        // then
        #expect(sut.selection == before)
        verify(harness.routing).select(.any).called(0)
        verify(harness.routing).openNewSession().called(0)
    }

    @Test func givenAStoreRefusal_whenANonCreationRowIsSelected_thenItStillRoutes() {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.applyStoreRecovery(givenStoreRefusal())
        // when
        sut.didSelect(.statistics)
        // then
        #expect(sut.selection == .statistics)
        verify(harness.routing).select(.value(.statistics)).called(1)
    }

    @Test func givenAStoreRefusal_whenTheStoreClears_thenCreationIsRestored() {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.applyStoreRecovery(givenStoreRefusal())
        // when
        sut.applyStoreRecovery(.idle)
        sut.didTapNewSession()
        sut.didSelect(.newSession)
        // then
        #expect(sut.creationIsAvailable)
        verify(harness.routing).openNewSession().called(1)
        verify(harness.routing).select(.value(.newSession)).called(1)
    }

    @Test func givenAnInspectionInFlight_whenObserved_thenCreationIsNotBlocked() {
        // given
        let sut = makeSUT().sut
        // when
        sut.applyStoreRecovery(.inspecting)
        // then
        #expect(sut.storeNeedsAttention)
        #expect(sut.creationIsAvailable)
    }

    @Test func givenCreationBlockedByTheStore_whenTheNavigationEntriesAreBuilt_thenOnlyCreationRowsAreDisabled() {
        // given / when
        let entries = SidebarNavigationEntry.unifiedEntries(badge: .none, creationBlock: .store)
        // then
        #expect(entries.filter { !$0.isEnabled }.map(\.destination) == [.newSession, .workflowLibrary])
        #expect(SidebarNavigationEntry.unifiedEntries(badge: .none).filter { !$0.isEnabled }.isEmpty)
        let disabled = SidebarListEntry(id: "navigation:new-task", content: .navigation(entries[0]))
        #expect(disabled.destination == nil)
    }

    // MARK: - Unavailable cue

    private func creationEntries(for sut: SidebarVM) -> [SidebarNavigationEntry] {
        SidebarNavigationEntry.unifiedEntries(badge: .none, creationBlock: sut.creationBlock)
            .filter { [.newSession, .workflowLibrary].contains($0.destination) }
    }

    @Test func givenTheCueConstants_whenRead_thenTheyEqualTheApprovedWording() {
        // given / when / then
        #expect(SidebarCreationBlock.accessibilityValue == "Unavailable")
        #expect(SidebarCreationBlock.setup.accessibilityHint == "Available after Harflow finishes setting up.")
        #expect(SidebarCreationBlock.store.accessibilityHint == "Available after the task store is fixed in Settings.")
    }

    @Test func givenSetupIsNotFinished_whenTheEntriesAreBuilt_thenCreationRowsCarryTheSetupReason() {
        // given
        let sut = makeSUT().sut
        // when
        sut.applyRuntimeSetup(givenUpdateFailed())
        let entries = creationEntries(for: sut)
        // then
        #expect(sut.creationBlock == .setup)
        #expect(entries.count == 2)
        #expect(entries.allSatisfy { !$0.isEnabled && $0.unavailableReason == .setup })
        #expect(entries.allSatisfy { $0.unavailableReason?.accessibilityHint == "Available after Harflow finishes setting up." })
    }

    @Test func givenAStoreRefusal_whenTheEntriesAreBuilt_thenCreationRowsCarryTheStoreReason() {
        // given
        let sut = makeSUT().sut
        // when
        sut.applyStoreRecovery(givenStoreRefusal())
        let entries = creationEntries(for: sut)
        // then
        #expect(sut.creationBlock == .store)
        #expect(entries.count == 2)
        #expect(entries.allSatisfy { !$0.isEnabled && $0.unavailableReason == .store })
        #expect(entries.allSatisfy { $0.unavailableReason?.accessibilityHint == "Available after the task store is fixed in Settings." })
    }

    @Test func givenARuntimeThatIsNotReadyAndTheStoreGate_whenTheReasonIsRead_thenSetupWins() {
        // given
        let sut = makeSUT().sut
        sut.applyStoreRecovery(givenStoreRefusal())
        // when
        sut.applyRuntimeSetup(givenUpdateFailed())
        // then
        #expect(sut.storeBlocksCreation)
        #expect(sut.creationBlock == .setup)
        #expect(!sut.creationIsAvailable)
    }

    @Test func givenAReadyRuntimeWithTheStoreGateAndAContractGate_whenTheReasonIsRead_thenStoreWins() async {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.didAppear()
        harness.listErrorSubject.send(givenContractError())
        await waitUntil { sut.showsSetupGate }
        // when
        sut.applyStoreRecovery(givenStoreRefusal())
        // then
        #expect(sut.runtimeSetupState.isReady)
        #expect(sut.storeBlocksCreation)
        #expect(sut.creationBlock == .store)
    }

    @Test func givenAReadyRuntimeWithOnlyAContractGate_whenTheReasonIsRead_thenSetup() async {
        // given
        let harness = makeSUT()
        let sut = harness.sut
        sut.didAppear()
        // when
        harness.listErrorSubject.send(givenContractError())
        await waitUntil { sut.showsSetupGate }
        // then
        #expect(sut.creationBlock == .setup)
    }

    @Test func givenThePreviewMockWithTheStoreGate_whenTheEntriesAreBuilt_thenCreationRowsAreDisabledWithTheStoreReason() {
        // given
        let mock = SidebarViewModelMock()
        // when
        mock.forcesCreationBlocked = true
        let entries = SidebarNavigationEntry.unifiedEntries(badge: .none, creationBlock: mock.creationBlock)
        // then
        #expect(mock.creationBlock == .store)
        #expect(!mock.creationIsAvailable)
        #expect(entries.filter { !$0.isEnabled }.map(\.destination) == [.newSession, .workflowLibrary])
        #expect(entries.filter { !$0.isEnabled }.allSatisfy { $0.unavailableReason == .store })
        mock.forcesCreationBlocked = false
        #expect(mock.creationBlock == nil)
        #expect(mock.creationIsAvailable)
    }

    @Test func givenNothingBlocks_whenTheEntriesAreBuilt_thenNoRowHasAReason() {
        // given
        let sut = makeSUT().sut
        // when
        let entries = SidebarNavigationEntry.unifiedEntries(badge: .none, creationBlock: sut.creationBlock)
        // then
        #expect(sut.creationBlock == nil)
        #expect(sut.creationIsAvailable)
        #expect(entries.allSatisfy { $0.isEnabled && $0.unavailableReason == nil })
    }
}
