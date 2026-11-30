from __future__ import annotations

import importlib.util
import json
import os
import signal
import subprocess
import sys
import textwrap
import time
from pathlib import Path

import pytest


SCRIPT = Path(__file__).parents[1] / "scripts" / "test-swift-package.py"
SPEC = importlib.util.spec_from_file_location("swift_package_runner", SCRIPT)
assert SPEC and SPEC.loader
runner = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = runner
SPEC.loader.exec_module(runner)


NORMAL = "MainWindowFeatureTests.ActivitySuite/testNormal()"
PARAM = "MainWindowFeatureTests.ActivitySuite/NestedSuite/testParameterized()"
EXPECTED = [NORMAL, PARAM]


def record(kind: str, payload: dict) -> str:
    return json.dumps({"version": "6.3.0", "kind": kind, "payload": payload})


def passing_events(expected: list[str] = EXPECTED, *, schema: str = "6.3.0", omit: str | None = None,
                   skip: str | None = None, issue: str | None = None) -> list[str]:
    suites = sorted({runner.suite_identity(test_id) for test_id in expected})
    lines = [
        record("test", {"kind": "suite", "id": suite})
        for suite in suites
    ]
    definitions = []
    for test_id in expected:
        full = test_id + "/source.swift:1"
        definitions.append((test_id, full))
        lines.append(record("test", {
            "kind": "function", "id": full, "isParameterized": test_id == PARAM,
        }))
    lines.append(record("event", {
        "kind": "runStarted", "messages": [{"text": "Testing Library Version: 1902"}],
    }))
    for suite in suites:
        lines.append(record("event", {"kind": "testStarted", "testID": suite}))
    for test_id, full in definitions:
        if test_id == omit:
            continue
        lines.append(record("event", {"kind": "testStarted", "testID": full}))
        if test_id == PARAM:
            lines.append(record("event", {"kind": "testCaseStarted", "testID": full}))
            lines.append(record("event", {"kind": "testCaseEnded", "testID": full}))
        if test_id == skip:
            lines.append(record("event", {"kind": "testSkipped", "testID": full}))
        elif test_id == issue:
            lines.append(record("event", {
                "kind": "issueRecorded", "testID": full,
                "messages": [{"symbol": "expectation"}],
            }))
        else:
            lines.append(record("event", {
                "kind": "testEnded", "testID": full,
                "messages": [{"symbol": "pass"}],
            }))
    for suite in reversed(suites):
        lines.append(record("event", {
            "kind": "testEnded", "testID": suite, "messages": [{"symbol": "pass"}],
        }))
    lines.append(record("event", {
        "kind": "runEnded", "messages": [{
            "symbol": "pass",
            "text": f"Test run with {len(expected)} tests in {len(suites)} suites passed after 0.1 seconds.",
        }],
    }))
    if schema != "6.3.0":
        lines[0] = lines[0].replace('"6.3.0"', json.dumps(schema))
    return lines


def stdout_summary(test_count: int = 2, suite_count: int = 2) -> str:
    return (
        f"Test run with {test_count} tests in {suite_count} suites passed after 0.1 seconds.\n"
        "Test Suite 'legacy' passed.\n\tExecuted 0 tests, with 0 failures (0 unexpected)\n"
    )


def test_parse_discovery_rejects_empty_malformed_and_duplicate_ids() -> None:
    with pytest.raises(runner.RunnerError, match="no test identifiers"):
        runner.parse_list_output("\n")
    with pytest.raises(runner.RunnerError, match="unrecognized"):
        runner.parse_list_output("not-a-swift-test-id\n")
    with pytest.raises(runner.RunnerError, match="duplicate"):
        runner.parse_list_output(f"{NORMAL}\n{NORMAL}\n")


def test_suite_filters_are_disjoint_and_exhaustive_for_nested_and_parameterized_ids() -> None:
    ids = runner.parse_list_output(f"{NORMAL}\n{PARAM}\n")
    partitions = runner.build_partitions(ids, "suites")
    runner.validate_partitions(ids, partitions)
    assert len(partitions) == 2
    assert all(partition.filter_expression.startswith("^") for partition in partitions)
    assert runner.suite_identity(PARAM).endswith("/NestedSuite")

    overlapping = [
        runner.Partition("outer", tuple(ids), runner.suite_filter("MainWindowFeatureTests.ActivitySuite")),
        runner.Partition("nested", (PARAM,), runner.suite_filter(runner.suite_identity(PARAM))),
    ]
    with pytest.raises(runner.RunnerError, match="filter mismatch|exactly one"):
        runner.validate_partitions(ids, overlapping)


def test_validate_event_lines_accepts_parameterized_logical_counts() -> None:
    result = runner.validate_event_lines(passing_events(), EXPECTED)
    assert result.ok
    assert result.tests == 2
    assert result.suites == 2


def test_validate_event_lines_rejects_forged_counts_without_identity_coverage() -> None:
    lines = [
        line for line in passing_events()
        if not (PARAM in line and '"kind": "function"' in line)
    ]
    result = runner.validate_event_lines(lines, EXPECTED)
    assert not result.ok
    assert any("missing function definition" in failure for failure in result.failures)


@pytest.mark.parametrize(
    "kwargs, message",
    [
        ({"omit": PARAM}, "missing execution"),
        ({"skip": NORMAL}, "was skipped"),
        ({"issue": NORMAL}, "issue recorded"),
        ({"schema": "9.9.9"}, "unsupported event-stream schema"),
    ],
)
def test_validate_event_lines_rejects_incomplete_or_unsafe_streams(kwargs: dict, message: str) -> None:
    result = runner.validate_event_lines(passing_events(**kwargs), EXPECTED)
    assert not result.ok
    assert any(message in failure for failure in result.failures)


def test_validate_event_lines_rejects_unknown_event_records() -> None:
    lines = passing_events()
    lines.insert(-1, record("event", {"kind": "futureEvent", "testID": NORMAL}))
    result = runner.validate_event_lines(lines, EXPECTED)
    assert not result.ok
    assert any("unrecognized event kind" in failure for failure in result.failures)


def test_validate_event_lines_rejects_duplicate_unfinished_and_malformed_records() -> None:
    duplicate = passing_events()
    duplicate.insert(-1, duplicate[7])
    duplicate_result = runner.validate_event_lines(duplicate, EXPECTED)
    assert not duplicate_result.ok
    assert any("duplicate testStarted" in failure for failure in duplicate_result.failures)

    unfinished = passing_events()
    unfinished = [line for line in unfinished if '"testEnded"' not in line or PARAM not in line]
    unfinished_result = runner.validate_event_lines(unfinished, EXPECTED)
    assert not unfinished_result.ok
    assert any("unfinished test" in failure for failure in unfinished_result.failures)

    malformed = passing_events()[:-1] + ["not-json"]
    malformed_result = runner.validate_event_lines(malformed, EXPECTED)
    assert not malformed_result.ok
    assert any("malformed JSON" in failure or "no runEnded" in failure for failure in malformed_result.failures)


def test_validate_stdout_requires_passing_summary_and_zero_legacy_xctest() -> None:
    assert runner.validate_stdout(stdout_summary(), 2, 2) == []
    assert runner.validate_stdout(stdout_summary(1, 2), 2, 2)
    assert runner.validate_stdout(stdout_summary().replace("0 failures", "1 failures"), 2, 2)
    assert runner.validate_stdout("Test run with 0 tests in 0 suites passed after 0.1 seconds.\n", 0, 0)
    assert runner.validate_stdout("Test run with 2 tests in 2 suites passed after 0.1 seconds.\n", 2, 2)


def test_validate_event_lines_rejects_unknown_testing_library_version() -> None:
    lines = passing_events()
    lines[4] = lines[4].replace("Testing Library Version: 1902", "Testing Library Version: 9999")
    result = runner.validate_event_lines(lines, EXPECTED)
    assert not result.ok
    assert any("unsupported Testing Library version" in failure for failure in result.failures)


def make_fake_swift(tmp_path: Path, mode: str = "success") -> Path:
    tmp_path.mkdir(parents=True, exist_ok=True)
    fake = tmp_path / "fake-swift.py"
    payload = json.dumps(passing_events())
    script = textwrap.dedent(
        f"""
        #!/usr/bin/env python3
        import json, os, re, sys, time
        from pathlib import Path
        mode = {mode!r}
        args = sys.argv[1:]
        if args[:2] == ["build", "--build-tests"]:
            sys.exit(0)
        if args[:3] == ["test", "list", "--skip-build"]:
            print({NORMAL!r})
            print({PARAM!r})
            sys.exit(0)
        if args[:2] != ["test", "--skip-build"]:
            sys.exit(2)
        if mode == "timeout":
            time.sleep(10)
        event_path = Path(args[args.index("--event-stream-output-path") + 1])
        lines = json.loads({payload!r})
        if "--filter" in args:
            expression = args[args.index("--filter") + 1]
            all_ids = [{NORMAL!r}, {PARAM!r}]
            selected = [test_id for test_id in all_ids if re.search(expression, test_id)]
            selected_suites = set()
            for test_id in selected:
                suite = test_id.rsplit('/', 1)[0]
                while suite:
                    selected_suites.add(suite)
                    suite = suite.rsplit('/', 1)[0] if '/' in suite else ''
            selected_full = {{test_id + '/source.swift:1' for test_id in selected}}
            filtered = []
            for line in lines:
                item = json.loads(line)
                payload_item = item.get('payload', {{}})
                item_id = payload_item.get('id') or payload_item.get('testID')
                item_kind = payload_item.get('kind')
                if item_kind == 'runStarted':
                    filtered.append(line)
                elif item_kind == 'runEnded':
                    summary = f'Test run with {{len(selected)}} tests in {{len(selected_suites)}} suites passed after 0.1 seconds.'
                    payload_item['messages'][0]['text'] = summary
                    filtered.append(json.dumps(item))
                elif item_kind == 'suite':
                    if item_id in selected_suites:
                        filtered.append(line)
                elif item_kind == 'function':
                    if item_id in selected_full:
                        filtered.append(line)
                elif item_id in selected_suites or item_id in selected_full:
                    filtered.append(line)
            lines = filtered
        if mode == "partial":
            lines = [line for line in lines if {PARAM!r} not in line]
        if mode == "unknown-schema":
            lines[0] = lines[0].replace("6.3.0", "9.9.9")
        event_path.write_text("\\n".join(lines) + "\\n", encoding="utf-8")
        if mode == "nonzero":
            sys.exit(7)
        selected_count = 2
        selected_suites_count = 2
        if "--filter" in args:
            selected_count = len([test_id for test_id in [{NORMAL!r}, {PARAM!r}]
                                  if re.search(args[args.index("--filter") + 1], test_id)])
            selected_suites_count = 1 if selected_count == 1 and {NORMAL!r} in [
                test_id for test_id in [{NORMAL!r}, {PARAM!r}]
                if re.search(args[args.index("--filter") + 1], test_id)
            ] else 2
        print({stdout_summary()!r}.replace("2 tests in 2 suites", f"{{selected_count}} tests in {{selected_suites_count}} suites"), end="")
        sys.exit(0)
        """
    )
    fake.write_text(script.lstrip(), encoding="utf-8")
    fake.chmod(0o755)
    package = tmp_path / "package"
    package.mkdir()
    (package / "Package.swift").write_text("// fake package\n", encoding="utf-8")
    return fake


def test_run_package_rejects_zero_exit_partial_and_unknown_event_streams(tmp_path: Path) -> None:
    for mode, expected in [("partial", "missing function definition"), ("unknown-schema", "unsupported event-stream")]:
        fake = make_fake_swift(tmp_path / mode, mode)
        result = runner.run_package(
            str(fake.parent / "package"), "suites", swift=str(fake), partition_timeout=2,
        )
        assert not result.ok
        failures = [failure for partition in result.partitions for failure in partition.failures]
        assert any(expected in failure for failure in failures), (mode, result.failures, failures)


def test_run_package_suites_executes_each_discovered_suite_once(tmp_path: Path) -> None:
    fake = make_fake_swift(tmp_path / "success", "success")
    result = runner.run_package(
        str(fake.parent / "package"), "suites", swift=str(fake), partition_timeout=2,
    )
    assert result.ok, result.failures
    assert result.discovered_tests == 2
    assert result.discovered_suites == 2
    assert len(result.partitions) == 2
    assert [partition.expected_tests for partition in result.partitions] == [1, 1]
    assert all(partition.ok for partition in result.partitions)


def test_run_package_rejects_nonzero_partition_exit_even_with_valid_output(tmp_path: Path) -> None:
    fake = make_fake_swift(tmp_path / "nonzero", "nonzero")
    result = runner.run_package(
        str(fake.parent / "package"), "suites", swift=str(fake), partition_timeout=2,
    )
    assert not result.ok
    assert any("swift-test exited with 7" in failure
               for partition in result.partitions for failure in partition.failures)


def test_run_package_timeout_does_not_signal_unrelated_process(tmp_path: Path) -> None:
    unrelated = __import__("subprocess").Popen([sys.executable, "-c", "import time; time.sleep(60)"])
    try:
        fake = make_fake_swift(tmp_path / "timeout", "timeout")
        result = runner.run_package(
            str(fake.parent / "package"), "suites", swift=str(fake), partition_timeout=0.1,
        )
        assert not result.ok
        assert any(partition.timed_out for partition in result.partitions)
        assert unrelated.poll() is None
    finally:
        unrelated.terminate()
        unrelated.wait(timeout=2)


def test_run_process_times_out_and_signals_only_its_owned_group(tmp_path: Path) -> None:
    child_pid = tmp_path / "child.pid"
    script = tmp_path / "sleep.py"
    script.write_text(
        "import os, signal, subprocess, sys, time\n"
        "child = subprocess.Popen([sys.executable, '-c', 'import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(30)'])\n"
        "open(sys.argv[1], 'w').write(str(child.pid))\n"
        "signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))\n"
        "time.sleep(30)\n",
        encoding="utf-8",
    )
    stdout = tmp_path / "out.log"
    stderr = tmp_path / "err.log"
    child: int | None = None
    try:
        returncode, timed_out, _ = runner.run_process(
            [sys.executable, str(script), str(child_pid)], str(tmp_path), 0.5, str(stdout), str(stderr)
        )
        assert timed_out
        assert returncode is not None
        assert child_pid.exists(), "leader should have written its child PID before timeout"
        child = int(child_pid.read_text())
        deadline = time.monotonic() + 2
        while time.monotonic() < deadline:
            try:
                os.kill(child, 0)
            except ProcessLookupError:
                break
            time.sleep(0.02)
        else:
            pytest.fail("runner left a TERM-ignoring child in its owned process group")
    finally:
        if child is not None:
            try:
                os.kill(child, signal.SIGKILL)
            except ProcessLookupError:
                pass


@pytest.mark.parametrize("use_stop_file", [False, True], ids=["signals", "stop-file"])
def test_run_process_interrupt_during_spawn_stops_term_ignoring_descendant(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, use_stop_file: bool,
) -> None:
    child_pid_path = tmp_path / "child.pid"
    stop_file = tmp_path / "stop"
    child_source = (
        "import os, signal, sys, time\n"
        "signal.signal(signal.SIGTERM, signal.SIG_IGN)\n"
        "with open(sys.argv[1] + '.new', 'w') as handle:\n"
        "    handle.write(str(os.getpid()))\n"
        "os.replace(sys.argv[1] + '.new', sys.argv[1])\n"
        "time.sleep(30)\n"
    )
    leader_source = (
        "import signal, subprocess, sys, time\n"
        "signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))\n"
        "subprocess.Popen([sys.executable, '-c', sys.argv[1], sys.argv[2]])\n"
        "time.sleep(30)\n"
    )
    command = [sys.executable, "-c", leader_source, child_source, str(child_pid_path)]
    original_popen = runner.subprocess.Popen
    leader = None

    def interrupt_before_spawn_returns(argv, *args, **kwargs):
        nonlocal leader
        process = original_popen(argv, *args, **kwargs)
        if argv == command:
            leader = process
            deadline = time.monotonic() + 5
            while not child_pid_path.exists() and time.monotonic() < deadline:
                time.sleep(0.01)
            assert child_pid_path.exists(), "descendant never installed its TERM handler"
            if use_stop_file:
                stop_file.touch()
            else:
                os.kill(os.getpid(), signal.SIGINT)
                os.kill(os.getpid(), signal.SIGTERM)
        return process

    monkeypatch.setattr(runner.subprocess, "Popen", interrupt_before_spawn_returns)
    monkeypatch.setattr(runner, "TERM_GRACE_SECONDS", 0.5)
    monkeypatch.setattr(runner, "owned_stop_requested", stop_file.exists)
    try:
        interrupt = "SIGTERM" if use_stop_file else "SIGINT"
        with pytest.raises(KeyboardInterrupt, match=f"received {interrupt}"):
            runner.run_process(command, str(tmp_path), 10, str(tmp_path / "out"), str(tmp_path / "err"))
        child_pid = int(child_pid_path.read_text())
        state = subprocess.run(
            ["ps", "-p", str(child_pid), "-o", "stat="], capture_output=True, text=True, timeout=2,
        ).stdout.strip()
        assert not state or state.startswith("Z")
        assert leader is not None and leader.returncode == 0
        assert not runner.owned_cleanup_unverified
    finally:
        if leader is not None and leader.returncode is None:
            try:
                os.killpg(leader.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            leader.wait(timeout=2)


def test_run_process_refuses_to_certify_cleanup_when_group_probe_fails(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    def fail_probe(pgid, timeout):
        raise subprocess.CalledProcessError(1, ["ps"])

    monkeypatch.setattr(runner, "owned_cleanup_unverified", False)
    monkeypatch.setattr(runner, "_group_status", fail_probe)
    monkeypatch.setattr(runner, "TERM_GRACE_SECONDS", 0.1)
    with pytest.raises(runner.RunnerCleanupUnverified, match="cannot verify cleanup of owned group"):
        runner.run_process(
            [sys.executable, "-c", "import time; time.sleep(30)"],
            str(tmp_path), 2, str(tmp_path / "out"), str(tmp_path / "err"),
        )
    assert runner.owned_cleanup_unverified


@pytest.mark.parametrize(
    "probe_failure",
    [
        subprocess.CalledProcessError(1, ["ps"]),
        ValueError("malformed ps row"),
        subprocess.TimeoutExpired(["ps"], 0.1),
    ],
    ids=["ps-exit", "ps-malformed", "ps-timeout"],
)
def test_run_process_records_exit_probe_failures_and_cleans_owned_group(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, probe_failure: BaseException,
) -> None:
    original_run = runner.subprocess.run
    probe_calls = 0

    def fail_first_ps_probe(command, *args, **kwargs):
        nonlocal probe_calls
        if command[:2] == ["ps", "-axo"]:
            probe_calls += 1
            if probe_calls == 1:
                raise probe_failure
        return original_run(command, *args, **kwargs)

    monkeypatch.setattr(runner.subprocess, "run", fail_first_ps_probe)
    monkeypatch.setattr(runner, "TERM_GRACE_SECONDS", 0.01)
    stdout_path = tmp_path / "stdout.log"
    stderr_path = tmp_path / "stderr.log"
    returncode, timed_out, _ = runner.run_process(
        [sys.executable, "-c", "import time; time.sleep(30)"],
        cwd=str(tmp_path), timeout=2, stdout_path=str(stdout_path), stderr_path=str(stderr_path),
    )

    assert probe_calls >= 1
    assert returncode not in (None, 0)
    assert not timed_out
    assert "exit probe" in stderr_path.read_text(encoding="utf-8").lower()


APPROVAL_SUITE = "MainWindowFeatureTests.ActivityFeedApprovalHostedTests"
TAIL_INSERT_SUITE = "MainWindowFeatureTests.ActivityFeedNativeTailInsertHostedTests"
OBSERVATION_SUITE = "MainWindowFeatureTests.ObservationHostedTests"
ACCESS_OPTION_SUITE = "MainWindowFeatureTests.AccessOptionRowTests"
M04_STATE_MATRIX_SUITE = "MainWindowFeatureTests.M04StateMatrixHostedTests"
M05_STATUS_MATRIX_SUITE = "MainWindowFeatureTests.M05StatusStateMatrixHostedTests"
M05_ACTIONS_MATRIX_SUITE = "MainWindowFeatureTests.M05ActionsTopBarStateMatrixHostedTests"
M05_PANE_MATRIX_SUITE = "MainWindowFeatureTests.M05PaneStateMatrixHostedTests"
M05_CHANGES_MATRIX_SUITE = "MainWindowFeatureTests.M05ChangesStateMatrixHostedTests"
M05_TRANSCRIPT_MATRIX_SUITE = "MainWindowFeatureTests.M05TranscriptStateMatrixHostedTests"
TRANSCRIPT_STYLE_SUITE = "MainWindowFeatureTests.ActivityFeedTranscriptStyleHostedTests"
MESSAGE_BOX_STYLE_SUITE = "MainWindowFeatureTests.MessageBoxTranscriptStyleHostedTests"
NEW_SESSION_COMPOSER_SUITE = "MainWindowFeatureTests.NewSessionComposerHostedTests"
CENTERED_COMPOSER_SUITE = "MainWindowFeatureTests.CenteredComposerHostedTests"
SIDEBAR_UNIFIED_SUITE = "MainWindowFeatureTests.SidebarUnifiedHostedTests"
SIDEBAR_RAIL_AX_SUITE = "MainWindowFeatureTests.SidebarNavigationRailFocusedAXHostedTests"
SIDEBAR_BASELINE_SUITE = "MainWindowFeatureTests.SidebarNativeParityBaselineTests"
LAYER_MOTION_ANIMATION_SUITE = "MainWindowFeatureTests.LayerMotionAnimationHostedTests"
LAYER_MOTION_FEED_SUITE = "MainWindowFeatureTests.LayerMotionFeedHostedTests"
LAYER_MOTION_LOOK_SUITE = "MainWindowFeatureTests.LayerMotionLookHostedTests"
LAYER_MOTION_NO_LOOP_SUITE = "MainWindowFeatureTests.LayerMotionNoLoopHostedTests"
ARRIVAL_SUITE = "MainWindowFeatureTests.ActivityFeedArrivalHostedTests"
ARRIVAL_NO_LOOP_SUITE = "MainWindowFeatureTests.ActivityFeedArrivalNoLoopHostedTests"
TASK_PANE_SUITE = "MainWindowFeatureTests.TaskPaneHostedTests"
TASK_PANE_CAPTURE_SUITE = "MainWindowFeatureTests.TaskPaneCaptureHostedTests"
TASK_PANE_ESCAPE_SUITE = "MainWindowFeatureTests.TaskPaneEscapeHostedTests"
SUMMARY_ENTRY_FEED_SUITE = "MainWindowFeatureTests.ActivityFeedSummaryEntryHostedTests"
SUMMARY_ENTRY_PANE_SUITE = "MainWindowFeatureTests.TaskPaneSummaryEntryHostedTests"
SUMMARY_ENTRY_CAPTURE_SUITE = "MainWindowFeatureTests.TaskPaneSummaryEntryCaptureHostedTests"
CHANGES_TAB_SUITE = "MainWindowFeatureTests.TaskChangesTabHostedTests"
CHANGES_CAPTURE_SUITE = "MainWindowFeatureTests.TaskChangesCaptureHostedTests"
CHANGES_TEXT_SUITE = "MainWindowFeatureTests.TaskChangesTextHostedTests"
CHANGES_TEXT_CAPTURE_SUITE = "MainWindowFeatureTests.TaskChangesTextCaptureHostedTests"
TASK_STOP_SUITE = "MainWindowFeatureTests.TaskStopConfirmationHostedTests"
TASK_OVERFLOW_SUITE = "MainWindowFeatureTests.TaskDetailOverflowHostedTests"
TOP_BAR_SUITE = "MainWindowFeatureTests.TaskTopBarHostedTests"
TOP_BAR_INTEGRATED_SUITE = "MainWindowFeatureTests.TaskTopBarIntegratedHostedTests"
TOP_BAR_CAPTURE_SUITE = "MainWindowFeatureTests.TaskTopBarCaptureHostedTests"
TASK_DRAFT_COMPOSER_SUITE = "MainWindowFeatureTests.TaskDraftComposerHostedTests"
PARALLEL_GROUP_TOP_BAR_SUITE = "MainWindowFeatureTests.ParallelGroupTopBarHostedTests"
PARALLEL_GROUP_LOADING_SUITE = "MainWindowFeatureTests.ParallelGroupLoadingHostedTests"
PARALLEL_GROUP_MINIMUM_SUITE = "MainWindowFeatureTests.ParallelGroupMinimumHostedTests"
HOSTED_SUITE_NAMES = (
    "MainWindowFeatureTests.WorkflowDiscardHostedTests",
    "MainWindowFeatureTests.WorkflowDeleteHostedTests",
    "MainWindowFeatureTests.WorkflowRunSidebarVisibilityHostedTests",
    "MainWindowFeatureTests.WorkflowRunSidebarHostedTests",
    "MainWindowFeatureTests.WorkflowNativeActivityLiveFollowTests",
    "MainWindowFeatureTests.ActivityFeedScopedApprovalRevealHostedTests",
    "MainWindowFeatureTests.WorkflowSteeringHostedTests",
    "MainWindowFeatureTests.WorkflowSteeringApprovalHostedTests",
    "MainWindowFeatureTests.WorkflowMessageLocksHostedTests",
    "MainWindowFeatureTests.PresentationEscapeHostedTests",
    "MainWindowFeatureTests.WorkflowLibraryHostedTests",
    "MainWindowFeatureTests.WorkflowValidationHostedTests",
    "MainWindowFeatureTests.NeedsYouQuestionCardHostedTests",
    "MainWindowFeatureTests.WorkMessageBubblesHostedTests",
    APPROVAL_SUITE,
    PARALLEL_GROUP_TOP_BAR_SUITE,
    PARALLEL_GROUP_LOADING_SUITE,
    PARALLEL_GROUP_MINIMUM_SUITE,
    TAIL_INSERT_SUITE,
    OBSERVATION_SUITE,
    ACCESS_OPTION_SUITE,
    M04_STATE_MATRIX_SUITE,
    M05_STATUS_MATRIX_SUITE,
    M05_ACTIONS_MATRIX_SUITE,
    M05_PANE_MATRIX_SUITE,
    M05_CHANGES_MATRIX_SUITE,
    M05_TRANSCRIPT_MATRIX_SUITE,
    TRANSCRIPT_STYLE_SUITE,
    MESSAGE_BOX_STYLE_SUITE,
    NEW_SESSION_COMPOSER_SUITE,
    CENTERED_COMPOSER_SUITE,
    SIDEBAR_UNIFIED_SUITE,
    SIDEBAR_RAIL_AX_SUITE,
    SIDEBAR_BASELINE_SUITE,
    LAYER_MOTION_ANIMATION_SUITE,
    LAYER_MOTION_FEED_SUITE,
    LAYER_MOTION_LOOK_SUITE,
    LAYER_MOTION_NO_LOOP_SUITE,
    "MainWindowFeatureTests.HfUILayerMotionHostedTests",
    ARRIVAL_SUITE,
    ARRIVAL_NO_LOOP_SUITE,
    TASK_PANE_SUITE,
    "MainWindowFeatureTests.TaskHeaderCleanupHostedTests",
    "MainWindowFeatureTests.TaskStateTreatmentHostedTests",
    "MainWindowFeatureTests.TaskStoppingHostedTests",
    "MainWindowFeatureTests.TaskSettlingHostedTests",
    "MainWindowFeatureTests.TaskStatusUnavailableHostedTests",
    "MainWindowFeatureTests.TaskContinuationHostedTests",
    TASK_PANE_CAPTURE_SUITE,
    TASK_PANE_ESCAPE_SUITE,
    SUMMARY_ENTRY_FEED_SUITE,
    SUMMARY_ENTRY_PANE_SUITE,
    SUMMARY_ENTRY_CAPTURE_SUITE,
    CHANGES_TAB_SUITE,
    CHANGES_CAPTURE_SUITE,
    CHANGES_TEXT_SUITE,
    CHANGES_TEXT_CAPTURE_SUITE,
    TASK_OVERFLOW_SUITE,
    TASK_STOP_SUITE,
    TOP_BAR_SUITE,
    TOP_BAR_INTEGRATED_SUITE,
    TOP_BAR_CAPTURE_SUITE,
    "MainWindowFeatureTests.TaskTopBarLoadingHostedTests",
    "MainWindowFeatureTests.TaskTopBarLoadingMetricsHostedTests",
    TASK_DRAFT_COMPOSER_SUITE,
    "MainWindowFeatureTests.ParallelLaneRevealHostedTests",
    "MainWindowFeatureTests.PendingLaunchesTopBarHostedTests",
    "MainWindowFeatureTests.StatusGlyphCaptureHostedTests",
    "MainWindowFeatureTests.ModelPickerStatesHostedTests",
)
HOSTED_NORMAL = APPROVAL_SUITE + "/testApproval()"
HOSTED_SECOND = APPROVAL_SUITE + "/testBlockedApproval()"


def hosted_partition(*ids: str, suite: str = APPROVAL_SUITE) -> runner.Partition:
    return runner.Partition(suite, tuple(ids), runner.suite_filter(suite))


@pytest.mark.parametrize("suite", HOSTED_SUITE_NAMES)
def test_appkit_host_allowlist_is_exact_and_aggregate_is_rejected(tmp_path: Path, suite: str) -> None:
    assert runner.HOSTED_SUITES == frozenset(HOSTED_SUITE_NAMES)
    package = str(tmp_path / runner.HOSTED_PACKAGE)
    ids = (suite + "/testFirst()", suite + "/testSecond()")
    ordinary = runner.Partition("ordinary", (NORMAL,), runner.suite_filter(runner.suite_identity(NORMAL)))
    assert not runner.requires_appkit_host(package, ordinary)
    assert runner.requires_appkit_host(package, hosted_partition(*ids, suite=suite))

    with pytest.raises(runner.RunnerError, match="unsupported package"):
        runner.requires_appkit_host(str(tmp_path / "OtherPackage"), hosted_partition(*ids, suite=suite))
    for partition in [
        runner.Partition("aggregate", ids, None),
        runner.Partition(suite, (ids[0], NORMAL), runner.suite_filter(suite)),
        runner.Partition(suite, (NORMAL,), runner.suite_filter(suite)),
        runner.Partition(suite, (), runner.suite_filter(suite)),
        runner.Partition(suite, (ids[0], next(other for other in HOSTED_SUITE_NAMES if other != suite) + "/testOther()"),
                         runner.suite_filter(suite)),
        runner.Partition(next(other for other in HOSTED_SUITE_NAMES if other != suite), ids, runner.suite_filter(suite)),
    ]:
        with pytest.raises(runner.RunnerError, match="aggregate or mixed"):
            runner.requires_appkit_host(package, partition)
    for expression in ["wrong-filter", runner.suite_filter(suite)[:-1], runner.suite_filter(APPROVAL_SUITE if suite == OBSERVATION_SUITE else OBSERVATION_SUITE)]:
        with pytest.raises(runner.RunnerError, match="inconsistent filter"):
            runner.requires_appkit_host(package, runner.Partition(suite, ids, expression))


@pytest.mark.parametrize("suite", HOSTED_SUITE_NAMES)
def test_appkit_host_allowlist_does_not_match_prefixes_or_nested_suites(tmp_path: Path, suite: str) -> None:
    for identity in [suite + "Extra", suite + "/Nested"]:
        partition = runner.Partition(identity, (identity + "/testOrdinary()",), runner.suite_filter(identity))
        assert not runner.requires_appkit_host(str(tmp_path / runner.HOSTED_PACKAGE), partition)


@pytest.mark.parametrize("suite", HOSTED_SUITE_NAMES)
def test_appkit_partition_requires_prepared_host_without_ordinary_fallback(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, suite: str) -> None:
    def unexpected_run(*args, **kwargs):
        pytest.fail("host admission refusal must not launch any fallback process")
    monkeypatch.setattr(runner, "run_process", unexpected_run)
    partition = hosted_partition(suite + "/testFirst()", suite=suite)
    with pytest.raises(runner.RunnerError, match="no fallback"):
        runner._execute_partition("swift", str(tmp_path / runner.HOSTED_PACKAGE), partition, 5, str(tmp_path), 1)


def test_appkit_probe_and_host_summary_keep_evidence_separate() -> None:
    assert runner.validate_legacy_probe("Test Suite 'legacy' passed.\nExecuted 0 tests, with 0 failures\n") == []
    assert runner.validate_legacy_probe("") == ["no legacy XCTest execution report on probe stdout"]
    assert runner.validate_legacy_probe("Executed 1 test, with 0 failures\n")
    assert runner.validate_legacy_probe("Executed 0 tests, with 1 failures\n")

    summary = "Test run with 2 tests in 1 suites passed after 0.1 seconds.\n"
    assert runner.validate_host_summary(summary, 2, 1) == []
    assert runner.validate_host_summary(
        "Test run with 1 test in 1 suites passed after 0.1 seconds.\n", 2, 1
    )
    assert runner.validate_host_summary(
        "Test run with 2 tests in 1 suites failed after 0.1 seconds.\n", 2, 1
    )


def _run_fake_host_partition(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    *,
    suite: str = APPROVAL_SUITE,
    probe_stdout: str = "Executed 0 tests, with 0 failures\n",
    host_stderr: str | None = None,
    event_lines: list[str] | None = None,
    host_returncode: int = 0,
    host_timed_out: bool = False,
    defaults_line: str | None = runner.HOST_DEFAULTS_RECEIPT,
) -> tuple[runner.PartitionResult, list[tuple[list[str], float]]]:
    package = tmp_path / runner.HOSTED_PACKAGE
    package.mkdir()
    output = tmp_path / "logs"
    output.mkdir()
    ids = (suite + "/testApproval()", suite + "/testBlockedApproval()")
    partition = hosted_partition(*ids, suite=suite)
    host = runner.AppKitHost("/fake-host", "/fake-tests.xctest", "/fake/Testing", {})
    calls: list[tuple[list[str], float]] = []
    events = event_lines if event_lines is not None else passing_events(list(ids))

    def fake_run_process(argv, cwd, timeout, stdout_path, stderr_path, env=None):
        del cwd, env
        calls.append((list(argv), timeout))
        if "--disable-swift-testing" in argv:
            Path(stdout_path).write_text(probe_stdout, encoding="utf-8")
            Path(stderr_path).write_text("legacy stderr\n", encoding="utf-8")
            return 0, False, 0.01
        Path(stdout_path).write_text("host stdout is intentionally separate\n", encoding="utf-8")
        summary = (host_stderr if host_stderr is not None else
                   "Test run with 2 tests in 1 suites passed after 0.1 seconds.\n")
        Path(stderr_path).write_text(
            summary + (defaults_line + "\n" if defaults_line is not None else ""), encoding="utf-8",
        )
        Path(argv[-1]).write_text("\n".join(events) + "\n", encoding="utf-8")
        return host_returncode, host_timed_out, 0.02

    monkeypatch.setattr(runner, "run_process", fake_run_process)
    result = runner._execute_partition(
        "swift", str(package), partition, 5, str(output), 1, host=host,
    )
    return result, calls


@pytest.mark.parametrize("suite", HOSTED_SUITE_NAMES)
def test_appkit_partition_validates_real_probe_host_stderr_and_events(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, suite: str,
) -> None:
    result, calls = _run_fake_host_partition(monkeypatch, tmp_path, suite=suite)
    assert result.ok, result.failures
    assert result.backend == "appkit-host"
    assert result.legacy_probe_returncode == 0
    assert len(calls) == 2
    assert "--disable-swift-testing" in calls[0][0]
    assert calls[1][0][0] == "/fake-host"
    assert calls[1][0][-2] == runner.suite_filter(suite)
    assert calls[0][0][-1] == runner.suite_filter(suite)
    assert result.stdout_log and "host stdout is intentionally separate" in Path(result.stdout_log).read_text()
    assert result.stderr_log and "Test run with 2 tests" in Path(result.stderr_log).read_text()


@pytest.mark.parametrize(
    ("kwargs", "expected"),
    [
        ({"probe_stdout": ""}, "no legacy XCTest execution report"),
        ({"probe_stdout": "Executed 1 test, with 0 failures\n"}, "nonzero tests or failures"),
        ({"host_stderr": ""}, "host stderr has no Swift Testing completion summary"),
        ({"event_lines": passing_events([HOSTED_NORMAL])}, "missing function definition"),
        ({"event_lines": passing_events([HOSTED_NORMAL, HOSTED_SECOND], skip=HOSTED_NORMAL)}, "was skipped"),
    ],
)
def test_appkit_partition_fails_closed_for_probe_summary_identity_and_skip_errors(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, kwargs: dict, expected: str,
) -> None:
    result, _ = _run_fake_host_partition(monkeypatch, tmp_path, **kwargs)
    assert not result.ok
    assert any(expected in failure for failure in result.failures), result.failures


@pytest.mark.parametrize(
    ("defaults_line", "expected", "unexpected"),
    [
        (None, "no defaults receipt", "host persisted settings"),
        ("APPKIT_DEFAULTS persistent=non-empty keys=NSQuitAlwaysKeepsWindows", "host persisted settings", "no defaults receipt"),
        ("APPKIT_DEFAULTS effective=invalid ApplePersistenceIgnoreState is unset, expected true",
         "host defaults check failed", "no defaults receipt"),
    ],
)
def test_appkit_partition_requires_the_defaults_receipt_even_when_tests_pass(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, defaults_line: str | None, expected: str, unexpected: str,
) -> None:
    result, _ = _run_fake_host_partition(monkeypatch, tmp_path, defaults_line=defaults_line)
    assert not result.ok
    assert any(expected in failure for failure in result.failures), result.failures
    assert not any(unexpected in failure for failure in result.failures), result.failures


def test_appkit_partition_nonzero_host_exit_with_receipt_reports_only_the_exit(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    result, _ = _run_fake_host_partition(monkeypatch, tmp_path, host_returncode=1)
    assert not result.ok
    assert any("exited with 1" in failure for failure in result.failures), result.failures
    assert [failure for failure in result.failures if "defaults" in failure or "persisted" in failure] == []


def test_appkit_partition_timeout_without_receipt_fails_with_both_reasons(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    result, _ = _run_fake_host_partition(monkeypatch, tmp_path, host_timed_out=True, defaults_line=None)
    assert not result.ok
    assert any("timed out" in failure for failure in result.failures), result.failures
    assert any("no defaults receipt" in failure for failure in result.failures), result.failures


def test_appkit_partition_nonzero_host_exit_remains_failure_with_valid_evidence(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    result, _ = _run_fake_host_partition(monkeypatch, tmp_path, host_returncode=9)
    assert not result.ok
    assert any("appkit-host exited with 9" in failure for failure in result.failures)


def test_appkit_partition_shares_one_deadline_between_probe_and_host(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    result, calls = _run_fake_host_partition(monkeypatch, tmp_path, host_timed_out=True)
    assert not result.ok
    assert result.timed_out
    assert len(calls) == 2
    assert 0 < calls[1][1] < calls[0][1]
    assert any("timed out" in failure for failure in result.failures)


def _fake_host_setup_environment(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    *,
    include_bundle: bool = True,
    include_resource_bundle: bool = True,
    include_testing_image: bool = True,
    version_mismatch: bool = False,
    selected_swift_mismatch: bool = False,
    activation_receipt: str = "APPKIT_ACTIVATION active=true key=true",
    activation_returncode: int = 0,
    activation_defaults: str | None = runner.HOST_DEFAULTS_RECEIPT,
    exception_receipt: str = "APPKIT_EXCEPTION name=NSInvalidArgumentException reason=AppKitTestHost exception self-test",
    exception_returncode: int = -6,
    exception_timed_out: bool = False,
) -> tuple[str, Path, dict]:
    package = tmp_path / runner.HOSTED_PACKAGE
    package.mkdir(parents=True)
    toolchain = tmp_path / "toolchain"
    compiler = toolchain / "swiftc"
    swift = toolchain / "swift"
    compiler.parent.mkdir()
    compiler.touch()
    swift.touch()
    platform = tmp_path / "platform"
    framework = platform / "Developer" / "Library" / "Frameworks" / "Testing.framework"
    modules = framework / "Modules" / "Testing.swiftmodule"
    modules.mkdir(parents=True)
    (modules / "arm64.swiftinterface").write_text("-user-module-version 1902\n", encoding="utf-8")
    testing_image = framework / "Testing"
    if include_testing_image:
        testing_image.touch()
    sdk = tmp_path / "sdk"
    build = tmp_path / "build"
    bundle = build / "MainWindowFeaturePackageTests.xctest" / "Contents" / "MacOS" / "MainWindowFeaturePackageTests"
    if include_bundle:
        bundle.parent.mkdir(parents=True)
        bundle.touch()
    module_resources = build / runner.HOSTED_RESOURCE_BUNDLE
    if include_resource_bundle:
        module_resources.mkdir(parents=True)
        (module_resources / "SidebarNavigationIcon.pdf").write_text("%PDF-fixture\n", encoding="utf-8")
    outputs = {
        "compiler": str(compiler), "swift": str(swift), "platform": str(platform),
        "sdk": str(sdk), "build": str(build), "version": "Swift version 6.3.3",
        "testing": str(testing_image), "bundle": str(bundle),
    }

    def fake_run_process(argv, cwd, timeout, stdout_path, stderr_path, env=None):
        del cwd, timeout, env
        if argv[:1] == ["codesign"]:
            app_path = Path(argv[-1])
            outputs["codesign_app"] = str(app_path)
            outputs["resources_at_signing"] = sorted(
                str(entry.relative_to(app_path)) for entry in app_path.rglob("*")
            )
        text = ""
        if argv[:2] == ["xcrun", "--find"]:
            text = outputs["compiler"] if argv[2] == "swiftc" else outputs["swift"]
        elif argv[:2] == ["xcrun", "--show-sdk-platform-path"]:
            text = outputs["platform"]
        elif argv[:2] == ["xcrun", "--show-sdk-path"]:
            text = outputs["sdk"]
        elif len(argv) >= 2 and argv[1] == "build":
            text = outputs["build"]
        elif argv[:2] == [str(compiler), "--version"]:
            text = outputs["version"]
        elif argv[:2] == [str(swift), "--version"]:
            text = "Swift version 6.3.4" if version_mismatch else outputs["version"]
        elif "--activation-self-test" in argv:
            text = activation_receipt
        elif "--exception-self-test" in argv:
            Path(stdout_path).write_text("", encoding="utf-8")
            Path(stderr_path).write_text(exception_receipt + "\n", encoding="utf-8")
            return exception_returncode, exception_timed_out, 0.01
        Path(stdout_path).write_text(text + ("\n" if text else ""), encoding="utf-8")
        Path(stderr_path).write_text(
            (activation_defaults + "\n") if "--activation-self-test" in argv and activation_defaults else "",
            encoding="utf-8",
        )
        return (activation_returncode if "--activation-self-test" in argv else 0), False, 0.01

    monkeypatch.setattr(runner, "run_process", fake_run_process)
    monkeypatch.setattr(runner.shutil, "which", lambda _: str(tmp_path / "other-swift") if selected_swift_mismatch else str(swift))
    return str(swift), package, outputs


def test_prepare_appkit_host_rejects_missing_bundle_and_testing_image(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    swift, package, _ = _fake_host_setup_environment(
        tmp_path / "missing-bundle", monkeypatch, include_bundle=False,
    )
    (tmp_path / "missing-bundle" / "logs").mkdir()
    with pytest.raises(runner.RunnerError, match="bundle is missing"):
        runner.prepare_appkit_host(swift, str(package), str(tmp_path / "missing-bundle" / "logs"),
                                   time.monotonic() + 10, {})

    swift, package, _ = _fake_host_setup_environment(
        tmp_path / "missing-testing", monkeypatch, include_testing_image=False,
    )
    (tmp_path / "missing-testing" / "logs").mkdir()
    with pytest.raises(runner.RunnerError, match="Testing Library 1902"):
        runner.prepare_appkit_host(swift, str(package), str(tmp_path / "missing-testing" / "logs"),
                                   time.monotonic() + 10, {})


def test_prepare_appkit_host_rejects_missing_module_resource_bundle(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    root = tmp_path / "missing-resource-bundle"
    swift, package, _ = _fake_host_setup_environment(root, monkeypatch, include_resource_bundle=False)
    (root / "logs").mkdir()
    with pytest.raises(runner.RunnerError, match="resource bundle is missing"):
        runner.prepare_appkit_host(swift, str(package), str(root / "logs"), time.monotonic() + 10, {})


def test_prepare_appkit_host_copies_module_resources_into_the_app_before_signing(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    root = tmp_path / "resource-copy"
    swift, package, outputs = _fake_host_setup_environment(root, monkeypatch)
    (root / "logs").mkdir()
    evidence: dict = {}
    host = runner.prepare_appkit_host(swift, str(package), str(root / "logs"), time.monotonic() + 10, evidence)
    app = Path(host.executable).parents[2]
    recorded = evidence["host-resource-bundle"]
    assert recorded["source"] == str(Path(outputs["build"]) / runner.HOSTED_RESOURCE_BUNDLE)
    assert recorded["destination"] == str(app / "Contents" / "Resources" / runner.HOSTED_RESOURCE_BUNDLE)
    assert recorded["entries"] == ["SidebarNavigationIcon.pdf"]
    assert (Path(recorded["destination"]) / "SidebarNavigationIcon.pdf").is_file()
    assert outputs["codesign_app"] == str(app)
    signed_at = outputs["resources_at_signing"]
    assert f"Contents/Resources/{runner.HOSTED_RESOURCE_BUNDLE}/SidebarNavigationIcon.pdf" in signed_at
    assert list(evidence).index("host-resource-bundle") < list(evidence).index("host-sign")


def test_prepare_appkit_host_rejects_toolchain_version_and_path_mismatches(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    swift, package, _ = _fake_host_setup_environment(
        tmp_path / "version", monkeypatch, version_mismatch=True,
    )
    (tmp_path / "version" / "logs").mkdir()
    with pytest.raises(runner.RunnerError, match="versions differ"):
        runner.prepare_appkit_host(swift, str(package), str(tmp_path / "version" / "logs"),
                                   time.monotonic() + 10, {})

    swift, package, _ = _fake_host_setup_environment(
        tmp_path / "path", monkeypatch, selected_swift_mismatch=True,
    )
    (tmp_path / "path" / "logs").mkdir()
    with pytest.raises(runner.RunnerError, match="selected xcrun toolchain"):
        runner.prepare_appkit_host(swift, str(package), str(tmp_path / "path" / "logs"),
                                   time.monotonic() + 10, {})


@pytest.mark.parametrize(
    ("receipt", "returncode", "message"),
    [
        ("APPKIT_ACTIVATION active=false key=true", 0, "activation self-test"),
        ("APPKIT_ACTIVATION active=true key=false", 0, "activation self-test"),
        ("APPKIT_ACTIVATION active=true key=true", 7, "host-activation failed"),
    ],
)
def test_prepare_appkit_host_rejects_activation_readiness_and_nonzero_setup(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, receipt: str, returncode: int, message: str,
) -> None:
    root = tmp_path / "activation"
    swift, package, _ = _fake_host_setup_environment(
        root, monkeypatch, activation_receipt=receipt, activation_returncode=returncode,
    )
    (root / "logs").mkdir()
    with pytest.raises(runner.RunnerError, match=message):
        runner.prepare_appkit_host(swift, str(package), str(root / "logs"), time.monotonic() + 10, {})


@pytest.mark.parametrize(
    ("defaults", "returncode", "message"),
    [
        (None, 0, "no defaults receipt"),
        ("APPKIT_DEFAULTS persistent=non-empty keys=X", 1, "host persisted settings"),
        ("APPKIT_DEFAULTS effective=invalid K is unset, expected true", 1, "host defaults check failed"),
    ],
)
def test_prepare_appkit_host_requires_the_activation_defaults_receipt(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, defaults: str | None, returncode: int, message: str,
) -> None:
    root = tmp_path / "activation-defaults"
    swift, package, _ = _fake_host_setup_environment(
        root, monkeypatch, activation_defaults=defaults, activation_returncode=returncode)
    (root / "logs").mkdir()
    with pytest.raises(runner.RunnerError, match=message):
        runner.prepare_appkit_host(swift, str(package), str(root / "logs"), time.monotonic() + 10, {})


def test_prepare_appkit_host_rejects_expired_setup_budget(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    root = tmp_path / "expired"
    swift, package, _ = _fake_host_setup_environment(root, monkeypatch)
    (root / "logs").mkdir()
    with pytest.raises(runner.RunnerError, match="setup exhausted the build budget"):
        runner.prepare_appkit_host(swift, str(package), str(root / "logs"), time.monotonic() - 1, {})


def test_prepare_appkit_host_runs_the_exception_self_test(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    root = tmp_path / "exception"
    swift, package, _ = _fake_host_setup_environment(root, monkeypatch)
    (root / "logs").mkdir()
    evidence: dict = {}
    host = runner.prepare_appkit_host(swift, str(package), str(root / "logs"), time.monotonic() + 10, evidence)
    assert host.executable and host.bundle
    assert "--exception-self-test" in evidence["host-exception"]["argv"]
    assert evidence["host-exception"]["returncode"] != 0
    assert not evidence["host-exception"]["timed_out"]


@pytest.mark.parametrize(
    ("kwargs", "expected"),
    [
        ({"exception_returncode": 0}, "exception self-test exited zero"),
        (
            {"exception_receipt": "unrelated stderr", "exception_returncode": 1},
            "without abnormal termination and the expected identity",
        ),
        ({"exception_timed_out": True}, "exception self-test timed out"),
        (
            {"exception_receipt": "APPKIT_EXCEPTION_RAISING", "exception_returncode": 3},
            "watchdog: the exception was swallowed",
        ),
        (
            {"exception_receipt": "APPKIT_EXCEPTION_RAISING", "exception_returncode": 1},
            "without abnormal termination and the expected identity",
        ),
        # An unrelated segfault signal with unrelated stderr is not the self-test's identity.
        (
            {"exception_receipt": "unrelated stderr", "exception_returncode": -11},
            "without abnormal termination and the expected identity",
        ),
        # A signal exit is not enough either: the identity must follow the raise.
        (
            {"exception_receipt": "APPKIT_EXCEPTION_RAISING", "exception_returncode": -6},
            "without abnormal termination and the expected identity",
        ),
        # The identity text alone cannot redeem a plain nonzero exit: only abnormal
        # termination together with the identity qualifies.
        ({"exception_returncode": 1}, "without abnormal termination and the expected identity"),
    ],
)
def test_prepare_appkit_host_rejects_a_silent_or_successful_exception_self_test(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, kwargs: dict, expected: str,
) -> None:
    root = tmp_path / "exception-failure"
    swift, package, _ = _fake_host_setup_environment(root, monkeypatch, **kwargs)
    (root / "logs").mkdir()
    with pytest.raises(runner.RunnerError, match=expected):
        runner.prepare_appkit_host(swift, str(package), str(root / "logs"), time.monotonic() + 10, {})


def test_execution_order_is_stable_and_preserves_partition_objects(tmp_path: Path) -> None:
    ids = [NORMAL, PARAM] + [suite + "/testFirst()" for suite in HOSTED_SUITE_NAMES]
    partitions = runner.build_partitions(ids, "suites")
    original = list(partitions)
    ordered = runner.order_partitions_for_execution(str(tmp_path / runner.HOSTED_PACKAGE), partitions)
    assert partitions == original
    expected = [part for part in original if part.name in HOSTED_SUITE_NAMES]
    expected += [part for part in original if part.name not in HOSTED_SUITE_NAMES]
    assert len(ordered) == len(expected)
    assert all(actual is wanted for actual, wanted in zip(ordered, expected))
    assert sorted(id(part) for part in ordered) == sorted(id(part) for part in original)
    runner.validate_partitions(ids, ordered)
    ordinary = runner.build_partitions([NORMAL, PARAM], "aggregate")
    assert runner.order_partitions_for_execution(str(tmp_path / "OtherPackage"), ordinary) == ordinary


@pytest.mark.parametrize("suite", HOSTED_SUITE_NAMES)
@pytest.mark.parametrize("invalid", ["aggregate", "mixed", "both-hosted", "wrong-package", "filter"])
def test_execution_order_preserves_host_admission_refusals(tmp_path: Path, suite: str, invalid: str) -> None:
    package = str(tmp_path / runner.HOSTED_PACKAGE)
    ids = (suite + "/testFirst()",)
    name, expression = suite, runner.suite_filter(suite)
    if invalid == "aggregate":
        name, expression = "aggregate", None
    elif invalid == "mixed":
        ids += (NORMAL,)
    elif invalid == "both-hosted":
        other = next(value for value in HOSTED_SUITE_NAMES if value != suite)
        ids += (other + "/testOther()",)
    elif invalid == "wrong-package":
        package = str(tmp_path / "OtherPackage")
    else:
        expression = "wrong-filter"
    with pytest.raises(runner.RunnerError):
        runner.order_partitions_for_execution(package, [runner.Partition(name, ids, expression)])


def test_run_package_executes_hosted_first_after_preflight(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    package = tmp_path / runner.HOSTED_PACKAGE
    package.mkdir()
    (package / "Package.swift").write_text("// fixture\n")
    ids = [NORMAL, PARAM] + [suite + "/testFirst()" for suite in HOSTED_SUITE_NAMES]
    canonical = runner.build_partitions(ids, "suites")
    calls = []
    prepared_host = object()

    def fake_process(argv, cwd, timeout, stdout_path, stderr_path, **kwargs):
        Path(stdout_path).write_text("\n".join(ids) if "list" in argv else "")
        Path(stderr_path).write_text("")
        return 0, False, 0.01

    def prepare(*args):
        calls.append("preflight")
        return prepared_host

    def execute(swift, package, partition, timeout, output_dir, index, *, host=None):
        calls.append(partition)
        assert host is (prepared_host if partition.name in HOSTED_SUITE_NAMES else None)
        return runner.PartitionResult(partition.name, partition.filter_expression, len(partition.ids), ok=True)

    monkeypatch.setattr(runner, "run_process", fake_process)
    monkeypatch.setattr(runner, "build_partitions", lambda discovered, mode: canonical)
    monkeypatch.setattr(runner, "prepare_appkit_host", prepare)
    monkeypatch.setattr(runner, "_execute_partition", execute)
    result = runner.run_package(str(package), "suites", output_dir=str(tmp_path / "logs"),
                                guard=quiet_guard(tmp_path / "prefs"))
    assert result.ok, result.failures
    assert calls[0] == "preflight"
    expected = runner.order_partitions_for_execution(str(package), canonical)
    assert len(calls[1:]) == len(expected)
    assert all(actual is wanted for actual, wanted in zip(calls[1:], expected))
    assert [part.name for part in result.partitions] == [part.name for part in expected]


# MARK: - Preferences guard around hosted launches

def quiet_guard(directory: Path, **kwargs) -> "runner.prefs_guard.PrefsGuard":
    """A guard on a temporary Preferences directory with no waiting; never the real folder."""
    root = directory / "Preferences"
    (root / "ByHost").mkdir(parents=True, exist_ok=True)
    return runner.prefs_guard.PrefsGuard(root, directory / "state", leak_classes=True, min_wait=0.0, window=0.5,
                                         step=0.5, sleep=lambda _: None, **kwargs)


def guarded_hosted_run(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, guard, execute):
    package = tmp_path / runner.HOSTED_PACKAGE
    package.mkdir()
    (package / "Package.swift").write_text("// fixture\n")
    suite = HOSTED_SUITE_NAMES[0]
    ids = [suite + "/testFirst()"]
    canonical = runner.build_partitions(ids, "suites")

    def fake_process(argv, cwd, timeout, stdout_path, stderr_path, **kwargs):
        Path(stdout_path).write_text("\n".join(ids) if "list" in argv else "")
        Path(stderr_path).write_text("")
        return 0, False, 0.01

    monkeypatch.setattr(runner, "run_process", fake_process)
    monkeypatch.setattr(runner, "build_partitions", lambda discovered, mode: canonical)
    monkeypatch.setattr(runner, "prepare_appkit_host", lambda *args: object())
    monkeypatch.setattr(runner, "_execute_partition", execute)
    return runner.run_package(str(package), "suites", output_dir=str(tmp_path / "logs"), guard=guard)


def leaking_execute(guard_root: Path, *, timed_out: bool = False, interrupt: bool = False):
    def execute(swift, package, partition, timeout, output_dir, index, *, host=None):
        (guard_root / "dev.harflow.m12fixture.leaked.plist").write_bytes(b"leak")
        if interrupt:
            raise KeyboardInterrupt
        result = runner.PartitionResult(partition.name, partition.filter_expression, len(partition.ids), ok=not timed_out)
        result.timed_out = timed_out
        if timed_out:
            result.failures.append("partition timed out")
        return result
    return execute


def test_guard_finding_fails_a_hosted_partition_after_a_normal_exit(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    guard = quiet_guard(tmp_path / "prefs")
    result = guarded_hosted_run(tmp_path, monkeypatch, guard, leaking_execute(guard.root))
    assert not result.ok
    assert any("dev.harflow.m12fixture.leaked.plist" in failure
               for partition in result.partitions for failure in partition.failures)


def test_guard_finding_still_fails_after_a_timeout(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    guard = quiet_guard(tmp_path / "prefs")
    result = guarded_hosted_run(tmp_path, monkeypatch, guard, leaking_execute(guard.root, timed_out=True))
    assert not result.ok
    failures = [failure for partition in result.partitions for failure in partition.failures]
    assert any("timed out" in failure for failure in failures)
    assert any("preferences guard" in failure for failure in failures)


def test_guard_finding_is_recorded_before_an_interruption_propagates(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    guard = quiet_guard(tmp_path / "prefs")
    with pytest.raises(KeyboardInterrupt):
        guarded_hosted_run(tmp_path, monkeypatch, guard, leaking_execute(guard.root, interrupt=True))
    manifest = json.loads((tmp_path / "logs" / "manifest.json").read_text())
    assert not manifest["passed"]
    assert any("preferences guard" in failure and "dev.harflow.m12fixture.leaked.plist" in failure
               for failure in manifest["failures"])


def test_guard_drift_from_a_previous_run_blocks_the_next_launch(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    guard = quiet_guard(tmp_path / "prefs")
    guard.snapshot()
    guard.check()
    (guard.root / "dev.harflow.late.plist").write_bytes(b"late")
    calls = []

    def execute(*args, **kwargs):
        calls.append(1)
        raise AssertionError("no launch is allowed after drift")

    result = guarded_hosted_run(tmp_path, monkeypatch, guard, execute)
    assert not result.ok and not calls
    assert any("late write by a previous run" in failure for failure in result.failures)


def test_guard_new_leak_class_file_fails_the_partition(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    guard = quiet_guard(tmp_path / "prefs")

    def execute(swift, package, partition, timeout, output_dir, index, *, host=None):
        (guard.root / "TaskChromeFixture-abc.plist").write_bytes(b"x")
        return runner.PartitionResult(partition.name, partition.filter_expression, len(partition.ids), ok=True)

    result = guarded_hosted_run(tmp_path, monkeypatch, guard, execute)
    assert not result.ok


def test_guard_error_fails_closed(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    guard = quiet_guard(tmp_path / "prefs")
    guard.root = tmp_path / "missing"
    result = guarded_hosted_run(tmp_path, monkeypatch, guard,
                                lambda *a, **k: (_ for _ in ()).throw(AssertionError("must not launch")))
    assert not result.ok
    assert any("preferences guard" in failure for failure in result.failures)


def test_ordinary_packages_do_not_create_a_guard(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(runner, "make_prefs_guard", lambda *a, **k: (_ for _ in ()).throw(AssertionError("guard created")))
    fake = make_fake_swift(tmp_path / "ordinary", "success")
    result = runner.run_package(str(fake.parent / "package"), "suites", swift=str(fake), partition_timeout=2)
    assert result.ok, result.failures


# MARK: - Guard coverage of activation, setup, interruption and the final check

def hosted_package(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, prepare, execute=None):
    package = tmp_path / runner.HOSTED_PACKAGE
    package.mkdir()
    (package / "Package.swift").write_text("// fixture\n")
    ids = [HOSTED_SUITE_NAMES[0] + "/testFirst()", NORMAL]
    canonical = runner.build_partitions(ids, "suites")

    def fake_process(argv, cwd, timeout, stdout_path, stderr_path, **kwargs):
        Path(stdout_path).write_text("\n".join(ids) if "list" in argv else "")
        Path(stderr_path).write_text("")
        return 0, False, 0.01

    def default_execute(swift, package, partition, timeout, output_dir, index, *, host=None):
        return runner.PartitionResult(partition.name, partition.filter_expression, len(partition.ids), ok=True)

    monkeypatch.setattr(runner, "run_process", fake_process)
    monkeypatch.setattr(runner, "build_partitions", lambda discovered, mode: canonical)
    monkeypatch.setattr(runner, "prepare_appkit_host", prepare)
    monkeypatch.setattr(runner, "_execute_partition", execute or default_execute)
    return package


def test_guard_finding_at_host_activation_stops_the_run(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    guard = quiet_guard(tmp_path / "prefs")
    launched = []

    def prepare(*args):
        (guard.root / "dev.harflow.testhost.activation.plist").write_bytes(b"x")
        return object()

    package = hosted_package(tmp_path, monkeypatch, prepare,
                             lambda *a, **k: launched.append(1) or (_ for _ in ()).throw(AssertionError("launched")))
    result = runner.run_package(str(package), "suites", output_dir=str(tmp_path / "logs"), guard=guard)
    assert not result.ok and not launched
    assert any("host activation" in failure and "dev.harflow.testhost.activation.plist" in failure
               for failure in result.failures)


def test_guard_checks_after_a_host_setup_failure(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    guard = quiet_guard(tmp_path / "prefs")

    def prepare(*args):
        (guard.root / "dev.harflow.testhost.partial.plist").write_bytes(b"x")
        raise runner.RunnerError("activation failed")

    package = hosted_package(tmp_path, monkeypatch, prepare)
    result = runner.run_package(str(package), "suites", output_dir=str(tmp_path / "logs"), guard=guard)
    assert not result.ok
    assert any("host setup rejected" in failure for failure in result.failures)
    assert any("dev.harflow.testhost.partial.plist" in failure for failure in result.failures)


def test_guard_checks_when_host_setup_is_interrupted(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    guard = quiet_guard(tmp_path / "prefs")

    def prepare(*args):
        (guard.root / "dev.harflow.testhost.interrupted.plist").write_bytes(b"x")
        raise KeyboardInterrupt

    package = hosted_package(tmp_path, monkeypatch, prepare)
    with pytest.raises(KeyboardInterrupt):
        runner.run_package(str(package), "suites", output_dir=str(tmp_path / "logs"), guard=guard)
    manifest = json.loads((tmp_path / "logs" / "manifest.json").read_text())
    assert not manifest["passed"]
    assert any("dev.harflow.testhost.interrupted.plist" in failure for failure in manifest["failures"])


@pytest.mark.parametrize("stage", ["host setup", "partition"])
def test_unverified_cleanup_leaves_guard_snapshot_pending(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, stage: str,
) -> None:
    guard = quiet_guard(tmp_path / "prefs")

    def unverified(*args, **kwargs):
        raise runner.RunnerCleanupUnverified("group still live")

    def premature_check(*args, **kwargs):
        pytest.fail("preferences checked without proof that the test processes stopped")

    prepare = unverified if stage == "host setup" else lambda *args: object()
    execute = unverified if stage == "partition" else None
    package = hosted_package(tmp_path, monkeypatch, prepare, execute)
    original_check = guard.check
    checks = []

    def check():
        checks.append(True)
        if stage == "partition" and len(checks) == 1:
            return original_check()  # Successful setup still checks activation.
        premature_check()

    monkeypatch.setattr(guard, "check", check)
    with pytest.raises(runner.RunnerCleanupUnverified, match="group still live"):
        runner.run_package(str(package), "suites", output_dir=str(tmp_path / "logs"), guard=guard)
    assert len(checks) == (1 if stage == "partition" else 0)


def test_final_check_catches_a_write_by_an_ordinary_partition(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    guard = quiet_guard(tmp_path / "prefs")

    def execute(swift, package, partition, timeout, output_dir, index, *, host=None):
        if host is None:
            (guard.root / "dev.harflow.mac.check.plist").write_bytes(b"x")
        return runner.PartitionResult(partition.name, partition.filter_expression, len(partition.ids), ok=True)

    package = hosted_package(tmp_path, monkeypatch, lambda *a: object(), execute)
    result = runner.run_package(str(package), "suites", output_dir=str(tmp_path / "logs"), guard=guard)
    assert not result.ok
    assert any("after the last partition" in failure and "dev.harflow.mac.check.plist" in failure for failure in result.failures)


def test_ordinary_partitions_run_under_a_scratch_home(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    fake = make_fake_swift(tmp_path / "scratch-home", "success")
    seen = []
    original = runner.run_process

    def spy(argv, cwd, timeout, stdout_path, stderr_path, env=None):
        if "--event-stream-output-path" in argv:
            seen.append(env)
        return original(argv, cwd, timeout, stdout_path, stderr_path, env=env)

    monkeypatch.setattr(runner, "run_process", spy)
    logs = tmp_path / "logs"
    result = runner.run_package(str(fake.parent / "package"), "suites", swift=str(fake), partition_timeout=2,
                                output_dir=str(logs))
    assert result.ok, result.failures
    assert seen and all(env is not None for env in seen)
    for env in seen:
        for key in ("HOME", "CFFIXED_USER_HOME", "TMPDIR"):
            assert env[key].startswith(str(logs / "ordinary-scratch")), (key, env[key])
        assert env["HOME"] != os.path.expanduser("~")
