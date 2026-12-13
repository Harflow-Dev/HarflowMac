from __future__ import annotations

import importlib.util
import json
import os
import re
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


@pytest.fixture(autouse=True)
def stub_testing_profile(monkeypatch: pytest.MonkeyPatch) -> None:
    """Never reach the real xcrun: fixtures model the Testing Library 1902 profile."""
    profile = runner.TOOLCHAIN_PROFILES["1902"]
    monkeypatch.setattr(runner, "detect_testing_profile",
                        lambda: (profile, {"profile": "1902", "interfaces": {}}))


REAL_DETECT = runner.detect_testing_profile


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


def restamp(lines: list[str], *, schema: str | None = None, library: str | None = None,
            only: "callable | None" = None) -> list[str]:
    """Rewrite the schema and/or library version of the selected records (default: all)."""
    out = []
    for index, line in enumerate(lines):
        if only is None or only(index, line):
            if schema is not None:
                line = re.sub(r'"version": "[^"]*"', f'"version": "{schema}"', line, count=1)
            if library is not None:
                line = line.replace("Testing Library Version: 1902", f"Testing Library Version: {library}")
        out.append(line)
    return out


def stamped_events(profile: str, backend: str, expected: list[str] = EXPECTED) -> list[str]:
    """A passing stream carrying the evidence the given toolchain profile and backend produce."""
    chosen = runner.TOOLCHAIN_PROFILES[profile]
    schema = chosen.hosted_schema if backend == "appkit-host" else chosen.ordinary_schema
    return restamp(passing_events(expected), schema=schema, library=profile)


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
    "MainWindowFeatureTests.WorkflowOrchestratorAttentionHostedTests",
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
    profile: str = "1902",
    probe_stderr: str = "legacy stderr\n",
    probe_returncode: int = 0,
) -> tuple[runner.PartitionResult, list[tuple[list[str], float]]]:
    package = tmp_path / runner.HOSTED_PACKAGE
    package.mkdir()
    output = tmp_path / "logs"
    output.mkdir()
    ids = (suite + "/testApproval()", suite + "/testBlockedApproval()")
    partition = hosted_partition(*ids, suite=suite)
    host = runner.AppKitHost("/fake-host", "/fake-tests.xctest", "/fake/Testing", {})
    calls: list[tuple[list[str], float]] = []
    events = event_lines if event_lines is not None else stamped_events(profile, "appkit-host", list(ids))

    def fake_run_process(argv, cwd, timeout, stdout_path, stderr_path, env=None):
        del cwd, env
        calls.append((list(argv), timeout))
        if "--disable-swift-testing" in argv:
            Path(stdout_path).write_text(probe_stdout, encoding="utf-8")
            Path(stderr_path).write_text(probe_stderr, encoding="utf-8")
            return probe_returncode, False, 0.01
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
        profile=runner.TOOLCHAIN_PROFILES[profile],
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


ACTIVATION_RECEIPT = (
    "APPKIT_ACTIVATION active=true key=true\n"
    "APPKIT_WINDOW_UNCONSTRAINED ok=true topOnScreen=true requested=1324x968 actual=1324x968\n"
    "APPKIT_KEYBOARD fullKeyboardAccess=false"
)


def _fake_host_setup_environment(
    tmp_path: Path,
    monkeypatch: pytest.MonkeyPatch,
    *,
    include_bundle: bool = True,
    include_resource_bundle: bool = True,
    include_testing_image: bool = True,
    version_mismatch: bool = False,
    selected_swift_mismatch: bool = False,
    activation_receipt: str = ACTIVATION_RECEIPT,
    activation_returncode: int = 0,
    activation_defaults: str | None = runner.HOST_DEFAULTS_RECEIPT,
    exception_receipt: str = "APPKIT_EXCEPTION name=NSInvalidArgumentException reason=AppKitTestHost exception self-test",
    exception_returncode: int = -6,
    exception_timed_out: bool = False,
    bundle_name: str = "MainWindowFeaturePackageTests.xctest",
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
    bundle = build / bundle_name / "Contents" / "MacOS" / bundle_name.removesuffix(".xctest")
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
        if "-parse-as-library" in argv:
            outputs["compile_argv"] = list(argv)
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
        ("APPKIT_ACTIVATION active=false key=true\n" + ACTIVATION_RECEIPT.split("\n", 1)[1], 0, "activation self-test"),
        ("APPKIT_ACTIVATION active=true key=false\n" + ACTIVATION_RECEIPT.split("\n", 1)[1], 0, "activation self-test"),
        (ACTIVATION_RECEIPT, 7, "host-activation failed"),
        ("APPKIT_ACTIVATION active=false key=false\n" + ACTIVATION_RECEIPT, 0, "activation self-test"),
        (ACTIVATION_RECEIPT + "\nAPPKIT_ACTIVATION active=true key=true", 0, "activation self-test"),
        ("APPKIT_ACTIVATION active=true key=true", 0, "window frames"),
        (ACTIVATION_RECEIPT.replace("ok=true", "ok=false"), 0, "window frames"),
        (ACTIVATION_RECEIPT.replace("topOnScreen=true", "topOnScreen=false"), 0, "window frames"),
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

    def execute(swift, package, partition, timeout, output_dir, index, *, host=None, profile=None):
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
    def execute(swift, package, partition, timeout, output_dir, index, *, host=None, profile=None):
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

    def execute(swift, package, partition, timeout, output_dir, index, *, host=None, profile=None):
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

    def default_execute(swift, package, partition, timeout, output_dir, index, *, host=None, profile=None):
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

    def execute(swift, package, partition, timeout, output_dir, index, *, host=None, profile=None):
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


# MARK: - Toolchain profiles (Testing Library 1902 and 2403)

P1902 = runner.TOOLCHAIN_PROFILES["1902"]
P2403 = runner.TOOLCHAIN_PROFILES["2403"]
NO_REPORT_STDOUT = (
    "\U00100000  Test run started.\n"
    "\U00100000  Testing Library Version: 2403\n"
    "Test run with 2 tests in 2 suites passed after 0.001 seconds.\n"
)
LEGACY_REPORT = "Test Suite 'legacy' passed.\n\tExecuted 0 tests, with 0 failures (0 unexpected)\n"
WARNING = runner.NO_MATCHING_TESTS_WARNING


def test_the_real_xcrun_is_never_reached_under_the_autouse_stub(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    assert runner.detect_testing_profile is not REAL_DETECT
    original_run = subprocess.run

    def refuse_xcrun(argv, *args, **kwargs):
        assert argv[:1] != ["xcrun"], "real xcrun was invoked"
        return original_run(argv, *args, **kwargs)

    monkeypatch.setattr(runner.subprocess, "run", refuse_xcrun)
    fake = make_fake_swift(tmp_path / "ok", "success")
    result = runner.run_package(str(fake.parent / "package"), "suites", swift=str(fake), partition_timeout=2)
    assert result.ok, result.failures


def test_manifest_records_toolchain_evidence_and_rejection(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    fake = make_fake_swift(tmp_path / "ok", "success")
    result = runner.run_package(str(fake.parent / "package"), "suites", swift=str(fake), partition_timeout=2)
    manifest = json.loads(Path(result.manifest_path).read_text(encoding="utf-8"))
    assert manifest["toolchain"] == {"profile": "1902", "interfaces": {}}

    def reject():
        raise runner.RunnerError("unsupported Testing Library version '9999'")

    monkeypatch.setattr(runner, "detect_testing_profile", reject)
    rejected = runner.run_package(str(fake.parent / "package"), "suites", swift=str(fake),
                                  output_dir=str(tmp_path / "rejected"))
    assert not rejected.ok
    assert any("toolchain rejected" in failure and "9999" in failure for failure in rejected.failures)
    assert rejected.partitions == []
    assert json.loads(Path(rejected.manifest_path).read_text(encoding="utf-8"))["toolchain"] == {}


@pytest.mark.parametrize("profile, backend", [
    ("1902", "swift-test"), ("1902", "appkit-host"), ("2403", "swift-test"), ("2403", "appkit-host"),
])
def test_each_profile_accepts_its_own_schema_and_library_per_backend(profile: str, backend: str) -> None:
    result = runner.validate_event_lines(stamped_events(profile, backend), EXPECTED,
                                         runner.TOOLCHAIN_PROFILES[profile], backend)
    assert result.ok, result.failures
    assert result.testing_library_version == profile


@pytest.mark.parametrize("profile, backend, schema", [
    ("1902", "swift-test", "6.4.0"),
    ("1902", "appkit-host", "6.4.0"),
    ("2403", "swift-test", "6.3.0"),
    ("2403", "appkit-host", "6.4.0"),
    ("2403", "swift-test", "9.9.9"),
])
@pytest.mark.parametrize("record_kind", ["definition", "event", "all"])
def test_schema_mismatch_fails_per_backend_and_profile_in_definition_and_event_records(
    profile: str, backend: str, schema: str, record_kind: str,
) -> None:
    lines = stamped_events(profile, backend)
    selector = {
        "definition": lambda i, line: i == 0,
        "event": lambda i, line: '"testEnded"' in line and i == len(lines) - 2,
        "all": None,
    }[record_kind]
    mutated = restamp(lines, schema=schema, only=selector)
    assert mutated != lines
    result = runner.validate_event_lines(mutated, EXPECTED, runner.TOOLCHAIN_PROFILES[profile], backend)
    assert not result.ok
    assert any("unsupported event-stream schema version" in failure and repr(schema) in failure
               for failure in result.failures), result.failures


@pytest.mark.parametrize("profile, backend", [("2403", "swift-test"), ("2403", "appkit-host"), ("1902", "swift-test")])
def test_mixed_schemas_within_one_stream_fail_even_when_each_is_known(profile: str, backend: str) -> None:
    lines = stamped_events(profile, backend)
    expected_schema = lines[0].split('"version": "')[1].split('"')[0]
    other = "6.4.0" if expected_schema == "6.3.0" else "6.3.0"
    mixed = restamp(lines, schema=other, only=lambda i, line: i == 3)
    result = runner.validate_event_lines(mixed, EXPECTED, runner.TOOLCHAIN_PROFILES[profile], backend)
    assert not result.ok
    assert sum("unsupported event-stream schema version" in failure for failure in result.failures) == 1


@pytest.mark.parametrize("profile, stream_library", [(P2403, "1902"), (P1902, "2403")])
def test_library_version_in_the_stream_must_match_the_detected_profile(profile, stream_library: str) -> None:
    lines = restamp(passing_events(), schema=profile.ordinary_schema, library=stream_library)
    result = runner.validate_event_lines(lines, EXPECTED, profile)
    assert not result.ok
    assert any("unsupported Testing Library version" in failure and repr(profile.library) in failure
               for failure in result.failures), result.failures


def test_profile_table_is_consistent_with_the_derived_exports() -> None:
    assert runner.TESTING_LIBRARY_VERSIONS == {"1902", "2403"}
    assert runner.SCHEMA_VERSIONS == {"6.3.0", "6.4.0"}
    assert (P1902.ordinary_schema, P1902.hosted_schema, P1902.filtered_xctest_report_optional) == ("6.3.0", "6.3.0", False)
    assert (P2403.ordinary_schema, P2403.hosted_schema, P2403.filtered_xctest_report_optional) == ("6.4.0", "6.3.0", True)


# MARK: Interface detection

def make_platform(root: Path, interfaces: dict[str, str] | None, *, create_modules: bool = True) -> str:
    platform = root / "platform"
    modules = platform / "Developer/Library/Frameworks/Testing.framework/Modules/Testing.swiftmodule"
    if create_modules:
        modules.mkdir(parents=True)
    for name, text in (interfaces or {}).items():
        (modules / name).write_text(text, encoding="utf-8")
    return str(platform)


def stub_xcrun(monkeypatch: pytest.MonkeyPatch, *, stdout: str, returncode: int = 0) -> list[list[str]]:
    calls: list[list[str]] = []
    original_run = subprocess.run

    def fake_run(argv, *args, **kwargs):
        if argv[:1] != ["xcrun"]:
            return original_run(argv, *args, **kwargs)
        calls.append(list(argv))
        return subprocess.CompletedProcess(argv, returncode, stdout, "")

    monkeypatch.setattr(runner.subprocess, "run", fake_run)
    return calls


def interface(version: str) -> str:
    return f"// swift-interface-format-version: 1.0\n// swift-module-flags: -module-name Testing -user-module-version {version} -enable-library-evolution\n"


@pytest.mark.parametrize("version", ["1902", "2403"])
def test_detect_testing_profile_reads_the_public_interface_once(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, version: str,
) -> None:
    platform = make_platform(tmp_path, {
        "arm64e-apple-macos.swiftinterface": interface(version),
        "x86_64-apple-macos.swiftinterface": interface(version),
        "arm64e-apple-macos.private.swiftinterface": interface("0001"),
    })
    calls = stub_xcrun(monkeypatch, stdout=platform + "\n")
    profile, evidence = REAL_DETECT()
    assert calls == [["xcrun", "--show-sdk-platform-path"]]
    assert profile is runner.TOOLCHAIN_PROFILES[version]
    assert evidence["profile"] == version and evidence["platform_path"] == platform
    assert len(evidence["interfaces"]) == 2 and set(evidence["interfaces"].values()) == {version}


@pytest.mark.parametrize("interfaces, message", [
    ({"a.swiftinterface": "// no version token\n"}, "carries 0 -user-module-version tokens"),
    ({"a.swiftinterface": interface("1902") + interface("2403")}, "carries 2 -user-module-version tokens"),
    ({"a.swiftinterface": "-user-module-version\n"}, "carries 0 -user-module-version tokens"),
    ({"a.swiftinterface": "x-user-module-version 2403\n"}, "carries 0 -user-module-version tokens"),
    ({"a.swiftinterface": interface("1902"), "b.swiftinterface": interface("2403")}, "disagree on the library version"),
    ({"a.swiftinterface": interface("24030")}, "unsupported Testing Library version '24030'"),
    ({"a.swiftinterface": interface("240")}, "unsupported Testing Library version '240'"),
    ({"a.private.swiftinterface": interface("2403")}, "no public Testing.framework interface"),
    ({}, "no public Testing.framework interface"),
], ids=["missing", "conflicting-in-file", "malformed", "glued-prefix", "disagreeing-files",
        "prefix-collision-24030", "truncated-240", "private-only", "empty-dir"])
def test_detect_testing_profile_rejects_unusable_interfaces(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, interfaces: dict, message: str,
) -> None:
    stub_xcrun(monkeypatch, stdout=make_platform(tmp_path, interfaces))
    with pytest.raises(runner.RunnerError, match=message):
        REAL_DETECT()


@pytest.mark.parametrize("stdout, returncode", [("", 0), ("/somewhere\n", 1)], ids=["empty-path", "nonzero"])
def test_detect_testing_profile_rejects_a_failed_xcrun(
    monkeypatch: pytest.MonkeyPatch, stdout: str, returncode: int,
) -> None:
    stub_xcrun(monkeypatch, stdout=stdout, returncode=returncode)
    with pytest.raises(runner.RunnerError, match="show-sdk-platform-path failed"):
        REAL_DETECT()


def test_detect_testing_profile_rejects_an_unreadable_interface_directory(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    stub_xcrun(monkeypatch, stdout=make_platform(tmp_path, None, create_modules=False))
    with pytest.raises(runner.RunnerError, match="cannot read Testing.framework interfaces"):
        REAL_DETECT()


def test_xcrun_launch_failure_is_a_runner_error(monkeypatch: pytest.MonkeyPatch) -> None:
    def explode(argv, *args, **kwargs):
        raise FileNotFoundError("xcrun")

    monkeypatch.setattr(runner.subprocess, "run", explode)
    with pytest.raises(runner.RunnerError, match="show-sdk-platform-path failed"):
        REAL_DETECT()


# MARK: Completion summary and XCTest report policy

@pytest.mark.parametrize("profile, text, filtered, ok", [
    (P2403, NO_REPORT_STDOUT, True, True),
    (P2403, NO_REPORT_STDOUT + LEGACY_REPORT, True, True),
    (P2403, NO_REPORT_STDOUT + LEGACY_REPORT, False, True),
    (P2403, NO_REPORT_STDOUT, False, False),
    (P2403, NO_REPORT_STDOUT + "Executed 1 test, with 0 failures\n", True, False),
    (P2403, NO_REPORT_STDOUT + "Executed 0 tests, with 1 failures\n", True, False),
    (P2403, NO_REPORT_STDOUT + "Executed 1 test, with 0 failures\n", False, False),
    (P1902, NO_REPORT_STDOUT, True, False),
    (P1902, NO_REPORT_STDOUT, False, False),
    (P1902, NO_REPORT_STDOUT + LEGACY_REPORT, True, True),
], ids=["2403-filtered-bare", "2403-filtered-report", "2403-unfiltered-report", "2403-unfiltered-bare",
        "2403-filtered-nonzero-tests", "2403-filtered-nonzero-failures", "2403-unfiltered-nonzero",
        "1902-filtered-bare", "1902-unfiltered-bare", "1902-report"])
def test_stdout_xctest_report_policy_per_profile(profile, text: str, filtered: bool, ok: bool) -> None:
    failures = runner.validate_stdout(text, 2, 2, profile, filtered)
    assert (failures == []) is ok, failures
    if not ok and "Executed" not in text:
        assert any("no legacy XCTest execution report" in failure for failure in failures)


def test_stdout_summary_is_still_required_under_a_filtered_2403_run() -> None:
    assert runner.validate_stdout("", 2, 2, P2403, True)
    assert runner.validate_stdout(NO_REPORT_STDOUT.replace("2 tests", "1 test"), 2, 2, P2403, True)


@pytest.mark.parametrize("text, stderr, profile, expected", [
    ("", WARNING + "\n", P2403, []),
    ("", "noise\n" + WARNING + "\nmore\n", P2403, []),
    (LEGACY_REPORT, "", P2403, []),
    ("", WARNING + " (extra)\n", P2403, ["no legacy XCTest execution report on probe stdout"]),
    ("", "prefix " + WARNING + "\n", P2403, ["no legacy XCTest execution report on probe stdout"]),
    ("", "", P2403, ["no legacy XCTest execution report on probe stdout"]),
    ("unexpected output\n", WARNING + "\n", P2403, ["no legacy XCTest execution report on probe stdout"]),
    ("Executed 1 test, with 0 failures\n", WARNING + "\n", P2403,
     ["legacy XCTest probe reported nonzero tests or failures"]),
    ("", WARNING + "\n", P1902, ["no legacy XCTest execution report on probe stdout"]),
], ids=["warning", "warning-among-lines", "report", "warning-suffixed", "warning-prefixed", "empty",
        "stdout-plus-warning", "nonzero-report", "1902-warning-only"])
def test_legacy_probe_rule_per_profile(text: str, stderr: str, profile, expected: list[str]) -> None:
    assert runner.validate_legacy_probe(text, profile, stderr) == expected


# MARK: Discovery

def test_xctest_listing_gets_a_specific_error_and_other_bad_lines_the_generic_one() -> None:
    with pytest.raises(runner.RunnerError, match="XCTest test discovered"):
        runner.parse_list_output(f"{NORMAL}\nProbeTests.LegacyTests/testOne\n")
    for bad in ["garbage line", "ProbeTests.Suite/test one", "ProbeTests.Suite/test-one", "ProbeTests.Suite", "Suite/"]:
        with pytest.raises(runner.RunnerError, match="unrecognized test identifier"):
            runner.parse_list_output(bad + "\n")


# MARK: Partitions under the 2403 profile

def _run_ordinary(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path, profile: str, *, events: list[str] | None = None,
    stdout: str = NO_REPORT_STDOUT, filtered: bool = True, returncode: int = 0,
) -> runner.PartitionResult:
    package = tmp_path / "package"
    package.mkdir()
    output = tmp_path / "logs"
    output.mkdir()
    lines = events if events is not None else stamped_events(profile, "swift-test")
    partition = runner.Partition("p", tuple(EXPECTED), runner.suite_filter("MainWindowFeatureTests.ActivitySuite") if filtered else None)

    def fake_run_process(argv, cwd, timeout, stdout_path, stderr_path, env=None):
        Path(stdout_path).write_text(stdout, encoding="utf-8")
        Path(stderr_path).write_text("", encoding="utf-8")
        Path(argv[argv.index("--event-stream-output-path") + 1]).write_text("\n".join(lines) + "\n", encoding="utf-8")
        return returncode, False, 0.01

    monkeypatch.setattr(runner, "run_process", fake_run_process)
    return runner._execute_partition("swift", str(package), partition, 5, str(output), 1,
                                     profile=runner.TOOLCHAIN_PROFILES[profile])


def test_2403_ordinary_filtered_partition_passes_without_an_xctest_block(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    result = _run_ordinary(monkeypatch, tmp_path, "2403")
    assert result.ok, result.failures
    assert result.backend == "swift-test"


@pytest.mark.parametrize("kwargs, expected", [
    ({"filtered": False}, "no legacy XCTest execution report"),
    ({"stdout": NO_REPORT_STDOUT + "Executed 2 tests, with 1 failures\n"}, "XCTest"),
    ({"returncode": 1}, "swift-test exited with 1"),
    ({"events": restamp(passing_events(), schema="6.3.0", library="2403")}, "unsupported event-stream schema"),
    ({"events": restamp(passing_events(), schema="6.4.0", library="1902")}, "unsupported Testing Library version"),
], ids=["unfiltered-no-report", "nonzero-report", "nonzero-exit", "old-schema", "old-library"])
def test_2403_ordinary_partition_failures(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, kwargs: dict, expected: str,
) -> None:
    result = _run_ordinary(monkeypatch, tmp_path, "2403", **kwargs)
    assert not result.ok
    assert any(expected in failure for failure in result.failures), result.failures


def test_1902_ordinary_partition_still_requires_the_xctest_block_when_filtered(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    result = _run_ordinary(monkeypatch, tmp_path, "1902", stdout=NO_REPORT_STDOUT)
    assert not result.ok
    assert any("no legacy XCTest execution report" in failure for failure in result.failures)
    (tmp_path / "again").mkdir()
    assert _run_ordinary(monkeypatch, tmp_path / "again", "1902", stdout=stdout_summary()).ok


def test_2403_hosted_partition_passes_with_6_3_0_stream_and_warning_only_probe(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    result, calls = _run_fake_host_partition(
        monkeypatch, tmp_path, profile="2403", probe_stdout="", probe_stderr=WARNING + "\n",
    )
    assert result.ok, result.failures
    assert result.backend == "appkit-host"
    assert len(calls) == 2


@pytest.mark.parametrize("kwargs, expected", [
    ({"probe_stdout": "unexpected\n", "probe_stderr": WARNING + "\n"}, "no legacy XCTest execution report"),
    ({"probe_stdout": "", "probe_stderr": "other warning\n"}, "no legacy XCTest execution report"),
    ({"probe_stdout": "", "probe_stderr": WARNING + "\n", "probe_returncode": 1}, "legacy XCTest probe failed (exit 1"),
    ({"probe_stdout": "Executed 1 test, with 0 failures\n"}, "nonzero tests or failures"),
    ({"event_lines": stamped_events("2403", "swift-test"), "probe_stderr": WARNING + "\n"},
     "unsupported event-stream schema"),
], ids=["stdout-plus-warning", "wrong-warning", "probe-nonzero-exit", "nonzero-report", "ordinary-schema-on-host"])
def test_2403_hosted_partition_failures(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, kwargs: dict, expected: str,
) -> None:
    kwargs.setdefault("probe_stdout", "")
    result, _ = _run_fake_host_partition(monkeypatch, tmp_path, profile="2403", **kwargs)
    assert not result.ok
    assert any(expected in failure for failure in result.failures), result.failures


def test_1902_hosted_probe_without_a_report_still_fails_even_with_the_warning(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    result, _ = _run_fake_host_partition(monkeypatch, tmp_path, probe_stdout="", probe_stderr=WARNING + "\n")
    assert not result.ok
    assert any("no legacy XCTest execution report" in failure for failure in result.failures)


HOSTED_IDS = [APPROVAL_SUITE + "/testApproval()", APPROVAL_SUITE + "/testBlockedApproval()"]


@pytest.mark.parametrize("kwargs, expected", [
    ({"event_lines": [line for line in stamped_events("2403", "appkit-host", HOSTED_IDS)
                      if not ('"testEnded"' in line and HOSTED_IDS[1] in line)]}, "unfinished test"),
    ({"host_stderr": ""}, "host stderr has no Swift Testing completion summary"),
    ({"defaults_line": None}, "no defaults receipt"),
    ({"host_returncode": 9}, "appkit-host exited with 9"),
    ({"event_lines": stamped_events("2403", "appkit-host", HOSTED_IDS[:1])}, "missing function definition"),
], ids=["unfinished", "no-summary", "no-receipt", "nonzero-host", "missing-identity"])
def test_existing_hosted_rejections_also_hold_under_the_2403_profile(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, kwargs: dict, expected: str,
) -> None:
    result, _ = _run_fake_host_partition(monkeypatch, tmp_path, profile="2403", probe_stdout="",
                                         probe_stderr=WARNING + "\n", **kwargs)
    assert not result.ok
    assert any(expected in failure for failure in result.failures), result.failures


@pytest.mark.parametrize("kwargs, message", [
    ({"omit": PARAM}, "missing execution"),
    ({"skip": NORMAL}, "was skipped"),
    ({"issue": NORMAL}, "issue recorded"),
])
def test_existing_stream_rejections_also_hold_under_2403(kwargs: dict, message: str) -> None:
    lines = restamp(passing_events(**kwargs), schema="6.4.0", library="2403")
    result = runner.validate_event_lines(lines, EXPECTED, P2403)
    assert not result.ok
    assert any(message in failure for failure in result.failures)


def test_prepare_appkit_host_checks_the_interface_against_the_active_profile(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    root = tmp_path / "profile"
    swift, package, outputs = _fake_host_setup_environment(root, monkeypatch, bundle_name=P2403.host_bundle)
    (root / "logs").mkdir()
    with pytest.raises(runner.RunnerError, match="requires Testing Library 2403 public interface"):
        runner.prepare_appkit_host(swift, str(package), str(root / "logs"), time.monotonic() + 10, {}, P2403)

    (Path(outputs["platform"]) / "Developer/Library/Frameworks/Testing.framework/Modules/Testing.swiftmodule"
     / "arm64.swiftinterface").write_text(interface("2403"), encoding="utf-8")
    evidence: dict = {}
    runner.prepare_appkit_host(swift, str(package), str(root / "logs"), time.monotonic() + 10, evidence, P2403)
    assert evidence["compatibility"]["testing_library_version"] == "2403"
    assert evidence["compatibility"]["schema"] == "6.3.0"
    with pytest.raises(runner.RunnerError, match="requires Testing Library 1902 public interface"):
        runner.prepare_appkit_host(swift, str(package), str(root / "logs"), time.monotonic() + 10, {})


# MARK: Host bundle and rpaths per profile

def test_profiles_name_their_host_bundle_and_extra_rpaths() -> None:
    assert P1902.host_bundle == "MainWindowFeaturePackageTests.xctest"
    assert P2403.host_bundle == "MainWindowFeatureTests.xctest"
    assert P1902.host_extra_rpaths == ()
    assert P2403.host_extra_rpaths == ("Developer/usr/lib",)


@pytest.mark.parametrize("key", ["1902", "2403"])
def test_prepare_appkit_host_uses_the_profile_bundle_and_rpaths(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, key: str,
) -> None:
    profile = runner.TOOLCHAIN_PROFILES[key]
    swift, package, outputs = _fake_host_setup_environment(tmp_path, monkeypatch, bundle_name=profile.host_bundle)
    modules = (Path(outputs["platform"]) / "Developer/Library/Frameworks/Testing.framework/Modules/"
               "Testing.swiftmodule/arm64.swiftinterface")
    modules.write_text(interface(key), encoding="utf-8")
    (tmp_path / "logs").mkdir()
    host = runner.prepare_appkit_host(swift, str(package), str(tmp_path / "logs"), time.monotonic() + 10, {}, profile)
    assert host.bundle == outputs["bundle"]
    assert host.bundle.endswith(f"{profile.host_bundle}/Contents/MacOS/{profile.host_bundle.removesuffix('.xctest')}")

    framework_dir = str(Path(outputs["platform"]) / "Developer/Library/Frameworks")
    base = [outputs["compiler"], "-parse-as-library", "-sdk", outputs["sdk"],
            str(Path(runner.__file__).parent / "support" / "AppKitTestHost.swift"), "-F", framework_dir,
            "-framework", "Testing", "-Xlinker", "-rpath", "-Xlinker", framework_dir]
    extra = (["-Xlinker", "-rpath", "-Xlinker", str(Path(outputs["platform"]) / "Developer/usr/lib")]
             if key == "2403" else [])
    compile_argv = outputs["compile_argv"]
    assert compile_argv[:len(base)] == base
    assert compile_argv[len(base):-2] == extra
    assert compile_argv[-2] == "-o"


@pytest.mark.parametrize("key, other", [("1902", "2403"), ("2403", "1902")])
def test_prepare_appkit_host_rejects_the_other_profiles_bundle_name(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, key: str, other: str,
) -> None:
    profile = runner.TOOLCHAIN_PROFILES[key]
    swift, package, outputs = _fake_host_setup_environment(
        tmp_path, monkeypatch, bundle_name=runner.TOOLCHAIN_PROFILES[other].host_bundle)
    modules = (Path(outputs["platform"]) / "Developer/Library/Frameworks/Testing.framework/Modules/"
               "Testing.swiftmodule/arm64.swiftinterface")
    modules.write_text(interface(key), encoding="utf-8")
    (tmp_path / "logs").mkdir()
    with pytest.raises(runner.RunnerError, match=f"AppKit host test bundle is missing: .*{profile.host_bundle}"):
        runner.prepare_appkit_host(swift, str(package), str(tmp_path / "logs"), time.monotonic() + 10, {}, profile)


def _record_run_package(monkeypatch: pytest.MonkeyPatch) -> list[dict]:
    calls: list[dict] = []

    def fake_run_package(**kwargs):
        calls.append(kwargs)
        raise runner.RunnerError("stop")

    monkeypatch.setattr(runner, "run_package", fake_run_package)
    return calls


def test_main_passes_build_timeout_option_to_run_package(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    calls = _record_run_package(monkeypatch)
    assert runner.main(["--build-timeout", "1800", "--package", str(tmp_path)]) == 1
    assert len(calls) == 1
    assert calls[0]["build_timeout"] == 1800.0


def test_main_defaults_build_timeout_when_option_is_omitted(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    calls = _record_run_package(monkeypatch)
    assert runner.main(["--package", str(tmp_path)]) == 1
    assert calls[0]["build_timeout"] == runner.BUILD_TIMEOUT_SECONDS == 600


@pytest.mark.parametrize("value", ["0", "-5", "nan", "inf", "abc"])
def test_main_rejects_invalid_build_timeout_values(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, value: str,
) -> None:
    calls = _record_run_package(monkeypatch)
    with pytest.raises(SystemExit) as exit_info:
        runner.main(["--build-timeout", value, "--package", str(tmp_path)])
    assert exit_info.value.code == 2
    assert calls == []


def test_main_maps_timeout_to_partition_timeout_independently_of_build_timeout(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    calls = _record_run_package(monkeypatch)
    assert runner.main(["--timeout", "42", "--build-timeout", "1800", "--package", str(tmp_path)]) == 1
    assert calls[0]["partition_timeout"] == 42.0
    assert calls[0]["build_timeout"] == 1800.0
