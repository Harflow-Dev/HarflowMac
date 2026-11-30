import Foundation
@testable import HfRepository
import MonitorCore
import Testing

// MARK: - PreferenceIsolationTests

@Suite(.serialized) struct PreferenceIsolationTests {

    // MARK: - Helpers

    private func makeHome() throws -> URL {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).standardizedFileURL
        let home = base.appendingPathComponent("harflow-isolation-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func isolatedPath(home: URL, name: String) -> String {
        home.appendingPathComponent("Library/Application Support/\(name)/isolated-preferences").path
    }

    // MARK: - Decision matrix

    @Test func givenTheShippedIdentity_whenDecided_thenItUsesTheStandardDomainEvenWithoutHome() throws {
        // given / when
        let mode = try PreferenceIsolation.decide(bundleIdentifier: "dev.harflow.mac", environment: [:])

        // then
        #expect(mode == .production)
    }

    @Test func givenTheShippedIdentity_whenResolved_thenTheDefaultsAreTheStandardDomain() throws {
        // given / when
        let sut = try PreferenceIsolation.resolve(bundleIdentifier: "dev.harflow.mac", environment: [:])

        // then
        #expect(sut.defaults === UserDefaults.standard)
        #expect(!sut.isIsolated)
    }

    @Test(arguments: [
        "dev.harflow.mac.check", "dev.harflow.benchmark.abc123", "dev.harflow.m12fixture.abc123",
        "dev.harflow.testhost.abc123", "com.apple.dt.xctest.tool", "dev.harflow.macx", "DEV.HARFLOW.MAC"
    ])
    func givenAnyOtherIdentity_whenDecided_thenItIsIsolatedUnderHome(bundleIdentifier: String) throws {
        // given
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        // when
        let mode = try PreferenceIsolation.decide(bundleIdentifier: bundleIdentifier, environment: ["HOME": home.path])

        // then
        #expect(mode == .isolated(suiteName: isolatedPath(home: home, name: bundleIdentifier)))
    }

    @Test func givenNoBundleIdentifier_whenDecided_thenItIsIsolatedAsUnbundled() throws {
        // given
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        // when
        let mode = try PreferenceIsolation.decide(bundleIdentifier: nil, environment: ["HOME": home.path])

        // then
        #expect(mode == .isolated(suiteName: isolatedPath(home: home, name: "unbundled")))
    }

    @Test func givenAnIsolatedIdentityWithoutAUsableHome_whenDecided_thenItIsRefused() {
        // given / when / then
        #expect(throws: PreferenceIsolation.ResolutionError.missingHome) {
            try PreferenceIsolation.decide(bundleIdentifier: "dev.harflow.mac.check", environment: [:])
        }
        #expect(throws: PreferenceIsolation.ResolutionError.missingHome) {
            try PreferenceIsolation.decide(bundleIdentifier: "dev.harflow.mac.check", environment: ["HOME": ""])
        }
        #expect(throws: PreferenceIsolation.ResolutionError.relativeHome("relative/home")) {
            try PreferenceIsolation.decide(bundleIdentifier: nil, environment: ["HOME": "relative/home"])
        }
    }

    @Test(arguments: ["a/b", "..", "."])
    func givenABundleIdentifierThatCannotNameADirectory_whenDecided_thenItIsRefused(bundleIdentifier: String) throws {
        // given
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        // when / then
        #expect(throws: PreferenceIsolation.ResolutionError.invalidBundleIdentifier(bundleIdentifier)) {
            try PreferenceIsolation.decide(bundleIdentifier: bundleIdentifier, environment: ["HOME": home.path])
        }
    }

    // MARK: - Resolution

    @Test func givenAnIsolatedIdentity_whenResolved_thenThePrivateDirectoryExistsAndTheSuiteIsNotTheStandardDomain() throws {
        // given
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }

        // when
        let sut = try PreferenceIsolation.resolve(bundleIdentifier: "dev.harflow.mac.check", environment: ["HOME": home.path])
        sut.defaults.set("value", forKey: "isolation.probe")
        sut.defaults.synchronize()

        // then
        let directory = home.appendingPathComponent("Library/Application Support/dev.harflow.mac.check")
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        #expect(sut.isIsolated)
        #expect(sut.defaults !== UserDefaults.standard)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect(UserDefaults.standard.object(forKey: "isolation.probe") == nil)
    }

    @Test func givenAnUnwritableHome_whenResolved_thenItFailsInsteadOfFallingBack() throws {
        // given
        let home = try makeHome()
        let blocker = home.appendingPathComponent("Library")
        try Data().write(to: blocker)
        defer { try? FileManager.default.removeItem(at: home) }

        // when / then
        #expect(throws: (any Error).self) {
            try PreferenceIsolation.resolve(bundleIdentifier: "dev.harflow.mac.check", environment: ["HOME": home.path])
        }
    }

    // MARK: - Consumers on the isolated store

    @Test func givenAnIsolatedStore_whenSettingsAreBuilt_thenRegisteredDefaultsAreHonoredAndWritesStayInTheSuite() throws {
        // given
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let isolation = try PreferenceIsolation.resolve(bundleIdentifier: "dev.harflow.mac.check", environment: ["HOME": home.path])

        // when
        let sut = SettingsRepositoryImpl(defaults: isolation.defaults)
        sut.setNotifyOnFinish(false)

        // then
        #expect(sut.openWindowOnStart == true)
        #expect(isolation.defaults.object(forKey: SettingsRepositoryImpl.notifyOnFinishKey) as? Bool == false)
    }

    @Test func givenAnIsolatedStore_whenAgentUsageIsRecorded_thenItPersistsInTheSuiteOnly() async throws {
        // given
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let isolation = try PreferenceIsolation.resolve(bundleIdentifier: "dev.harflow.mac.check", environment: ["HOME": home.path])
        let sut = AgentUsageRepositoryImpl(defaults: isolation.defaults)

        // when
        await sut.record(AgentUsageIdentity(backend: "codex", model: "gpt"), acknowledgementID: "ack-1")

        // then
        #expect(isolation.defaults.data(forKey: AgentUsageRepositoryImpl.storageKey) != nil)
        #expect(AgentUsageRepositoryImpl(defaults: isolation.defaults).snapshot.counts.count == 1)
    }

    @Test func givenAConflictingPersistedValueAndAnArgumentOverride_whenSettingsAreBuilt_thenTheArgumentWins() throws {
        // given
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let isolation = try PreferenceIsolation.resolve(bundleIdentifier: "dev.harflow.mac.check", environment: ["HOME": home.path])
        isolation.defaults.set(true, forKey: SettingsRepositoryImpl.notifyOnFinishKey)
        let standard = UserDefaults.standard
        let previous = standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var scoped = previous
        scoped[SettingsRepositoryImpl.notifyOnFinishKey] = false
        standard.setVolatileDomain(scoped, forName: UserDefaults.argumentDomain)
        defer { standard.setVolatileDomain(previous, forName: UserDefaults.argumentDomain) }

        // when
        let sut = SettingsRepositoryImpl(defaults: isolation.defaults)

        // then
        #expect(sut.notifyOnFinish == false)
    }

    // MARK: - Window restoration overrides

    @Test func givenAnIsolatedIdentity_whenRestorationSettingsApplied_thenTheArgumentDomainIsMerged() throws {
        // given
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let isolation = try PreferenceIsolation.resolve(bundleIdentifier: "dev.harflow.mac.check", environment: ["HOME": home.path])
        let standard = UserDefaults.standard
        let previous = standard.volatileDomain(forName: UserDefaults.argumentDomain)
        var seeded = previous
        seeded["existing.argument"] = "kept"
        standard.setVolatileDomain(seeded, forName: UserDefaults.argumentDomain)
        defer { standard.setVolatileDomain(previous, forName: UserDefaults.argumentDomain) }

        // when
        isolation.applyRestorationSettings()

        // then
        let domain = standard.volatileDomain(forName: UserDefaults.argumentDomain)
        #expect(domain["ApplePersistenceIgnoreState"] as? Bool == true)
        #expect(domain["NSQuitAlwaysKeepsWindows"] as? Bool == false)
        #expect(domain["existing.argument"] as? String == "kept")
    }

    @Test func givenTheShippedIdentity_whenRestorationSettingsApplied_thenTheArgumentDomainIsUntouched() throws {
        // given
        let sut = try PreferenceIsolation.resolve(bundleIdentifier: "dev.harflow.mac", environment: [:])
        let standard = UserDefaults.standard
        let before = standard.volatileDomain(forName: UserDefaults.argumentDomain)

        // when
        sut.applyRestorationSettings()

        // then
        let after = standard.volatileDomain(forName: UserDefaults.argumentDomain)
        #expect(NSDictionary(dictionary: after).isEqual(to: before))
    }

    // MARK: - Default construction and the ledger

    @Test func givenNoStoreArgument_whenConsumersAreBuilt_thenTheyUseTheStandardDomain() {
        // given / when
        let settings = SettingsRepositoryImpl()
        let usage = AgentUsageRepositoryImpl()
        let notifier = InteractionEventNotifier(
            tooling: NullToolEnvironmentRepository(), install: NullInstallRepository(), settings: NullSettingsRepository(),
            scheduler: NullScheduling(), center: GatedCenter()
        )

        // then
        #expect(settings.defaults === UserDefaults.standard)
        #expect(usage.defaults === UserDefaults.standard)
        #expect(notifier.defaults === UserDefaults.standard)
    }

    @Test func givenAnIsolatedStore_whenTheLedgerRecordsAndTheProcessRestarts_thenDeliveryIsStillDeduplicated() async throws {
        // given
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let environment = ["HOME": home.path]
        let first = try PreferenceIsolation.resolve(bundleIdentifier: "dev.harflow.mac.check", environment: environment)
        let delivered = try #require(InteractionNotificationEvent([
            "event_id": .string("answered-1"), "state": .string("answered"), "kind": .string("question"),
            "title": .string("Release checklist"), "answer": .string("Use staging."), "question": .string("Which target?"),
            "answered_by": .string("caller"), "occurred_at": .number(200), "workflow_run_id": .string("run12345"),
            "source_workflow_run_id": .string("run67890"), "interaction_id": .string("point-1")
        ]))
        let ledger = InteractionNotificationLedger(defaults: first.defaults, stateRoot: "/fixture/state", now: 100)
        await ledger.record(delivered)
        first.defaults.synchronize()

        // when — a restart opens the same suite path again
        let second = try PreferenceIsolation.resolve(bundleIdentifier: "dev.harflow.mac.check", environment: environment)
        let restarted = InteractionNotificationLedger(defaults: second.defaults, stateRoot: "/fixture/state", now: 300)

        // then
        #expect(await restarted.contains(delivered))
        #expect(UserDefaults.standard.dictionary(forKey: "interaction-notifications.v1:/fixture/state") == nil)
    }
}
