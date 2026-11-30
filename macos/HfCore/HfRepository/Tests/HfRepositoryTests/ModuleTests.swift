import Foundation
@testable import HfRepository
import SwiftEnvironment
import Testing

// MARK: - ModuleTests

/// `.serialized` because this suite is the one place in this package that touches the process-global
/// `GlobalValues` registry (F11's rule) — there is no public `GlobalValues.reset()` to save/restore
/// around (unlike `ApplicationModulesTests`, which never touches it), so registrations made here are
/// process-lifetime. Nothing else in this package reads from `GlobalValues` (every other test
/// constructs its repository directly), so this is safe without a reset.
@Suite(.serialized)
@MainActor
struct ModuleTests {

    @Test func givenAFreshModule_whenInitializing_thenItMarksItselfInitialized() {
        // given
        let sut = Module()

        // when
        sut.initializeModule()

        // then
        #expect(sut.isInitialized)
    }

    @Test func givenModuleInitialized_whenReadingGlobalValues_thenEveryRepositoryResolvesToItsRealImplementation() {
        // given
        let sut = Module()

        // when
        sut.initializeModule()

        // then — every `@GlobalEntry` now resolves to a real impl, not the `Null*` default.
        #expect(GlobalValues.scheduling is SystemScheduler)
        #expect(GlobalValues.settingsRepository is SettingsRepositoryImpl)
        #expect(GlobalValues.toolEnvironmentRepository is ManagedToolEnvironmentRepository)
        #expect(GlobalValues.taskSnapshotRepository is TaskSnapshotRepositoryImpl)
        #expect(GlobalValues.eventStreamRepository is RecoveryEventStreamRepository)
        #expect(GlobalValues.taskChangesRepository is TaskChangesRepositoryImpl)
        #expect(GlobalValues.needsYouNotifier is InteractionEventNotifier)
        #expect(GlobalValues.taskListRepository is TaskListRepositoryImpl)
        #expect(GlobalValues.taskActionRepository is TaskActionRepositoryImpl)
        #expect(GlobalValues.taskContinuationRepository is TaskContinuationRepositoryImpl)
        #expect(GlobalValues.harnessRepository is HarnessRepositoryImpl)
        #expect(GlobalValues.installRepository is ManagedInstallRepository)
        #expect(GlobalValues.takeoverService is TakeoverServiceImpl)
        #expect(GlobalValues.backendsRepository is BackendsRepositoryImpl)
        #expect(GlobalValues.modelCatalogRepository is ModelCatalogRepositoryImpl)
    }

    @Test func givenModuleInitialized_whenConsumersWrite_thenTheyUseTheProcessPreferenceStore() async throws {
        // given — the test runner is never the shipped identity, so its writes must go to the isolated suite.
        try #require(PreferenceIsolation.current.isIsolated)
        let sut = Module()
        let store = PreferenceIsolation.current.defaults
        let usageKey = AgentUsageRepositoryImpl.storageKey
        let settingKey = SettingsRepositoryImpl.notifyOnNeedsYouKey
        let previousSetting = store.object(forKey: settingKey)
        let previousUsage = store.data(forKey: usageKey)
        defer {
            if let previousSetting { store.set(previousSetting, forKey: settingKey) } else { store.removeObject(forKey: settingKey) }
            if let previousUsage { store.set(previousUsage, forKey: usageKey) } else { store.removeObject(forKey: usageKey) }
        }

        // when
        sut.initializeModule()
        GlobalValues.settingsRepository.setNotifyOnNeedsYou(false)
        await GlobalValues.agentUsageRepository.record(AgentUsageIdentity(backend: "codex", model: "gpt"), acknowledgementID: "module-ack")

        // then
        #expect((GlobalValues.settingsRepository as? SettingsRepositoryImpl)?.defaults === store)
        #expect((GlobalValues.agentUsageRepository as? AgentUsageRepositoryImpl)?.defaults === store)
        #expect((GlobalValues.needsYouNotifier as? InteractionEventNotifier)?.defaults === store)
        #expect(store.object(forKey: settingKey) as? Bool == false)
        #expect(store.data(forKey: usageKey) != nil)
    }
}
