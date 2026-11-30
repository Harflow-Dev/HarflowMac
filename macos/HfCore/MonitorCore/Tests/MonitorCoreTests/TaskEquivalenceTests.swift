import Foundation
@testable import MonitorCore
import Testing

// MARK: - TaskEquivalenceTests

/// Polling equivalence ignores ctl responder identity and duration drift for nonterminal tasks
/// with the same start time.
@Suite struct TaskEquivalenceTests {

    func running(_ id: String, duration: Double, startedAt: String = "2026-10-17T10:00:00+00:00") -> TaskInfo {
        TaskInfo(.object([
            "task_id": .string(id), "status": .string("running"), "backend": .string("claude"),
            "started_at": .string(startedAt), "duration_seconds": .number(duration)
        ]))!
    }

    private func processIdentity(pid: Int, startTime: String, markers: [JSONValue]? = nil) -> JSONValue {
        var identity: [String: JSONValue] = ["pid": .number(Double(pid)), "start_time": .string(startTime)]
        identity["markers"] = markers.map(JSONValue.array)
        return .object(identity)
    }

    @Test(arguments: ["completed", "running"])
    func givenATerminalOrStartlessTask_whenTheResponderChanges_thenPollingTreatsItAsEquivalent(status: String) {
        // given
        var raw = running("t1", duration: 12).raw
        raw["status"] = .string(status)
        if status == "running" { raw["started_at"] = nil }
        raw["responding_server"] = processIdentity(pid: 101, startTime: "Mon Nov 30 10:00:00 2026")
        let before = TaskInfo(.object(raw))!

        // when
        raw["responding_server"] = processIdentity(pid: 102, startTime: "Mon Nov 30 10:00:01 2026")
        let after = TaskInfo(.object(raw))!
        raw["duration_seconds"] = .number(13)
        let withChangedDuration = TaskInfo(.object(raw))!

        // then
        #expect(before.isEquivalent(to: after))
        #expect(before.raw != after.raw)
        #expect(before != after)
        #expect(!before.isEquivalent(to: withChangedDuration))
    }

    @Test func givenARunningTaskWithAStart_whenTheResponderAndDurationChange_thenTheyAreEquivalent() {
        // given
        var raw = running("t1", duration: 12).raw
        raw["responding_server"] = processIdentity(pid: 101, startTime: "Mon Nov 30 10:00:00 2026")
        let before = TaskInfo(.object(raw))!

        // when
        raw["responding_server"] = processIdentity(pid: 102, startTime: "Mon Nov 30 10:00:01 2026")
        raw["duration_seconds"] = .number(13)
        let after = TaskInfo(.object(raw))!

        // then
        #expect(before.isEquivalent(to: after))
    }

    @Test(arguments: [
        "status", "owner", "dispatch_origin", "observing_process", "observer_state", "supervision"
    ])
    func givenResponderAndDurationDrift_whenTaskEvidenceAlsoChanges_thenObservationsDiffer(field: String) {
        // given
        var raw = running("t1", duration: 12).raw
        raw["responding_server"] = processIdentity(pid: 101, startTime: "Mon Nov 30 10:00:00 2026")
        let before = TaskInfo(.object(raw))!

        // when
        raw["responding_server"] = processIdentity(pid: 102, startTime: "Mon Nov 30 10:00:01 2026")
        raw["duration_seconds"] = .number(13)
        switch field {
        case "status":
            raw[field] = .string("cancelling")
        case "observer_state":
            raw[field] = .string("alive")
        case "supervision":
            raw[field] = .object(["owner_state": .string("alive"), "process_state": .string("alive")])
        case "owner":
            raw[field] = processIdentity(pid: 100, startTime: "Mon Nov 30 09:00:00 2026", markers: [])
        default:
            raw[field] = processIdentity(pid: 100, startTime: "Mon Nov 30 09:00:00 2026")
        }
        let after = TaskInfo(.object(raw))!

        // then
        #expect(!before.isEquivalent(to: after))
    }

    @Test func givenARunningTaskWithAStart_whenOnlyTheDurationChanges_thenTheyAreEquivalent() {
        // given / when / then
        #expect(running("t1", duration: 12).isEquivalent(to: running("t1", duration: 13)))
        #expect(running("t1", duration: 12) != running("t1", duration: 13))
    }

    @Test(arguments: ["completed", "failed", "timed_out", "cancelled"])
    func givenATerminalTask_whenOnlyTheDurationChanges_thenTheyAreNotEquivalent(status: String) {
        // given
        let task = { (duration: Double) in
            TaskInfo(.object([
                "task_id": .string("t1"), "status": .string(status), "backend": .string("claude"),
                "started_at": .string("2026-10-17T10:00:00+00:00"), "duration_seconds": .number(duration)
            ]))!
        }
        // when / then — a settled duration is recorded state, not presentation drift.
        #expect(!task(12).isEquivalent(to: task(13)))
    }

    @Test func givenARunningTaskWithoutAStart_whenOnlyTheDurationChanges_thenTheyAreNotEquivalent() {
        // given — the duration is the only clock this task has (the sidebar's layout-test fixture).
        let task = { (duration: Double) in
            TaskInfo(.object([
                "task_id": .string("t1"), "status": .string("running"), "backend": .string("claude"),
                "duration_seconds": .number(duration)
            ]))!
        }
        // when / then
        #expect(!task(61).isEquivalent(to: task(62)))
    }

    @Test func givenEquivalentRunningTasks_whenAnotherFieldChanges_thenTheyAreNotEquivalent() {
        // given
        var raw: [String: JSONValue] = [
            "task_id": .string("t1"), "status": .string("running"), "backend": .string("claude"),
            "started_at": .string("2026-10-17T10:00:00+00:00"), "duration_seconds": .number(12)
        ]
        let before = TaskInfo(.object(raw))!
        raw["summary"] = .string("finished while polling")
        raw["duration_seconds"] = .number(13)
        let after = TaskInfo(.object(raw))!
        // when / then — a real field change is never masked by the duration exemption.
        #expect(!before.isEquivalent(to: after))
    }

    @Test func givenOptionalEquivalence_thenNilAgainstATaskIsNeverEquivalent() {
        // given
        let some: TaskInfo? = running("t1", duration: 12)
        let none: TaskInfo? = nil
        // when
        let bothNil = none.isEquivalent(to: none)
        let nilAgainstTask = none.isEquivalent(to: some)
        let taskAgainstNil = some.isEquivalent(to: none)
        // then
        #expect(bothNil)
        #expect(!nilAgainstTask)
        #expect(!taskAgainstNil)
    }

    @Test func givenDictionaryEquivalence_thenOnlyDurationDriftIsIgnored() {
        // given
        let before = ["a": running("a", duration: 12), "b": running("b", duration: 5)]
        let drifted = ["a": running("a", duration: 13), "b": running("b", duration: 6)]
        var changed = before
        changed["a"] = TaskInfo(.object([
            "task_id": .string("a"), "status": .string("failed"), "backend": .string("claude"),
            "started_at": .string("2026-10-17T10:00:00+00:00"), "duration_seconds": .number(13)
        ]))!
        // when / then
        #expect(before.isEquivalent(to: drifted))
        #expect(!before.isEquivalent(to: changed))
        #expect(!before.isEquivalent(to: ["a": running("a", duration: 12)]))
    }
}
