#!/usr/bin/env python3
"""Trustworthy Swift Testing guard for one Swift package.

Builds the package's tests once, discovers every Swift Testing test identifier
with ``swift test list --skip-build``, and runs them either as one guarded
aggregate process (``--mode aggregate``) or as one fresh process per suite
(``--mode suites``). A partition passes only when its process exits zero, its
event stream (the schema of the detected toolchain profile) defines every
discovered identity exactly once and executes each exactly once with no
recorded issues, no failed suites and no skips, every legacy XCTest report
shows 0 tests and 0 failures (a report is required except for filtered runs
under Testing Library 2403, see below), and the human completion summary reports the exact
discovered logical count. Everything unrecognized fails the run: unsupported
event schemas, unknown toolchain versions, malformed listings, duplicate or
empty discovery, filters that do not partition the discovery set exactly, and
missing or truncated streams. Exit-code-only acceptance is never a fallback.

Toolchain profiles, keyed by the Testing Library version read once per run from the public
Testing.framework interfaces: "1902" (Xcode 26: ordinary and hosted schema 6.3.0, an XCTest report
in every run) and "2403" (Xcode 27: ordinary schema 6.4.0, hosted schema 6.3.0 because the host pins
it, an XCTest report required only for unfiltered runs). Under 2403 a filtered run may print no XCTest
block, so its XCTest-absence evidence is discovery (XCTest methods are listed and rejected by the id
grammar) plus, for hosted partitions, the legacy probe (reports all 0/0, or empty stdout and the
exact "No matching test cases were run" warning). Any other version fails before the build.

Probed facts this encodes (Swift 6.3.3 / Testing Library 1902, re-probed on 2403): list
output is one target-qualified identifier per line with no source suffix; event-stream definition ids carry a
final source-location segment that must be stripped for identity comparison;
parameterized functions count once regardless of argument cases; disabled tests
count once and emit an explicit testSkipped; suite start/end events ride the
same kinds as functions but on suite ids and do not inflate coverage; an
anchored ``^<suite>/[^/]+\\([^/]*\\)(/[^/]*)?$`` filter selects exactly one
suite's functions, disjoint from nested suites, while suite definitions (no
parentheses) and XCTest methods never match.

Standard-library Python 3.9+ only. Regression tests drive a fake Swift executable.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import plistlib
import uuid
import re
import signal
import shutil
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass, field
from types import MappingProxyType
from typing import Sequence

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import prefs_guard  # noqa: E402  (read-only preferences guard shared with profile-monitor.py)

__all__ = [
    "AGGREGATE_TIMEOUT_SECONDS",
    "BUILD_TIMEOUT_SECONDS",
    "DISCOVERY_TIMEOUT_SECONDS",
    "SCHEMA_VERSIONS",
    "SUITE_TIMEOUT_SECONDS",
    "TESTING_LIBRARY_VERSIONS",
    "TOOLCHAIN_PROFILES",
    "Partition",
    "PartitionResult",
    "RunnerCleanupUnverified",
    "RunnerError",
    "RunnerResult",
    "ToolchainProfile",
    "ValidationResult",
    "build_partitions",
    "detect_testing_profile",
    "main",
    "owned_cleanup_unverified",
    "parse_list_output",
    "run_package",
    "suite_filter",
    "suite_identity",
    "validate_event_lines",
    "validate_partitions",
    "validate_stdout",
]


@dataclass(frozen=True)
class ToolchainProfile:
    """Evidence rules for one Testing Library version: schema per backend, XCTest report policy."""

    library: str
    ordinary_schema: str
    hosted_schema: str
    filtered_xctest_report_optional: bool
    host_bundle: str  # test bundle name under the bin path (SwiftPM build system dependent)
    host_extra_rpaths: tuple[str, ...] = ()  # platform-relative dirs added to the host's rpaths


TOOLCHAIN_PROFILES = MappingProxyType({
    "1902": ToolchainProfile("1902", "6.3.0", "6.3.0", False, "MainWindowFeaturePackageTests.xctest"),
    "2403": ToolchainProfile("2403", "6.4.0", "6.3.0", True, "MainWindowFeatureTests.xctest",
                             ("Developer/usr/lib",)),
})
DEFAULT_PROFILE = TOOLCHAIN_PROFILES["1902"]
# Derived and exported for compatibility only; validation uses the active profile.
SCHEMA_VERSIONS = frozenset(
    schema for profile in TOOLCHAIN_PROFILES.values()
    for schema in (profile.ordinary_schema, profile.hosted_schema)
)
TESTING_LIBRARY_VERSIONS = frozenset(TOOLCHAIN_PROFILES)
INTERFACE_VERSION_TOKEN = re.compile(r"(?<!\S)-user-module-version (\S+)")
NO_MATCHING_TESTS_WARNING = "warning: No matching test cases were run"

BUILD_TIMEOUT_SECONDS = 600
DISCOVERY_TIMEOUT_SECONDS = 600
SUITE_TIMEOUT_SECONDS = 300
AGGREGATE_TIMEOUT_SECONDS = 1200
TERM_GRACE_SECONDS = 5.0

# The gate also reads this if a signal interrupts exception propagation.
owned_cleanup_unverified = False
owned_stop_requested = lambda: False

HOSTED_SUITES = frozenset({
    "MainWindowFeatureTests.WorkflowDiscardHostedTests",
    "MainWindowFeatureTests.WorkflowDeleteHostedTests",
    "MainWindowFeatureTests.PresentationEscapeHostedTests",
    "MainWindowFeatureTests.WorkflowLibraryHostedTests",
    "MainWindowFeatureTests.WorkflowValidationHostedTests",
    "MainWindowFeatureTests.WorkflowRunSidebarVisibilityHostedTests",
    "MainWindowFeatureTests.WorkflowRunSidebarHostedTests",
    "MainWindowFeatureTests.WorkflowNativeActivityLiveFollowTests",
    "MainWindowFeatureTests.ActivityFeedScopedApprovalRevealHostedTests",
    "MainWindowFeatureTests.WorkflowOrchestratorAttentionHostedTests",
    "MainWindowFeatureTests.WorkflowSteeringHostedTests",
    "MainWindowFeatureTests.WorkflowSteeringApprovalHostedTests",
    "MainWindowFeatureTests.WorkflowMessageLocksHostedTests",
    "MainWindowFeatureTests.NeedsYouQuestionCardHostedTests",
    "MainWindowFeatureTests.WorkMessageBubblesHostedTests",
    "MainWindowFeatureTests.ActivityFeedApprovalHostedTests",
    "MainWindowFeatureTests.ParallelGroupTopBarHostedTests",
    "MainWindowFeatureTests.ParallelGroupLoadingHostedTests",
    "MainWindowFeatureTests.ParallelGroupMinimumHostedTests",
    "MainWindowFeatureTests.ActivityFeedNativeTailInsertHostedTests",
    "MainWindowFeatureTests.ObservationHostedTests",
    "MainWindowFeatureTests.AccessOptionRowTests",
    "MainWindowFeatureTests.M04StateMatrixHostedTests",
    "MainWindowFeatureTests.M05StatusStateMatrixHostedTests",
    "MainWindowFeatureTests.M05ActionsTopBarStateMatrixHostedTests",
    "MainWindowFeatureTests.M05PaneStateMatrixHostedTests",
    "MainWindowFeatureTests.M05ChangesStateMatrixHostedTests",
    "MainWindowFeatureTests.M05TranscriptStateMatrixHostedTests",
    "MainWindowFeatureTests.ActivityFeedTranscriptStyleHostedTests",
    "MainWindowFeatureTests.MessageBoxTranscriptStyleHostedTests",
    "MainWindowFeatureTests.NewSessionComposerHostedTests",
    "MainWindowFeatureTests.CenteredComposerHostedTests",
    "MainWindowFeatureTests.SidebarUnifiedHostedTests",
    "MainWindowFeatureTests.SidebarNavigationRailFocusedAXHostedTests",
    "MainWindowFeatureTests.SidebarNativeParityBaselineTests",
    "MainWindowFeatureTests.LayerMotionAnimationHostedTests",
    "MainWindowFeatureTests.LayerMotionFeedHostedTests",
    "MainWindowFeatureTests.LayerMotionLookHostedTests",
    "MainWindowFeatureTests.LayerMotionNoLoopHostedTests",
    "MainWindowFeatureTests.HfUILayerMotionHostedTests",
    "MainWindowFeatureTests.ActivityFeedArrivalHostedTests",
    "MainWindowFeatureTests.ActivityFeedArrivalNoLoopHostedTests",
    "MainWindowFeatureTests.TaskPaneHostedTests",
    "MainWindowFeatureTests.TaskHeaderCleanupHostedTests",
    "MainWindowFeatureTests.TaskStateTreatmentHostedTests",
    "MainWindowFeatureTests.TaskStoppingHostedTests",
    "MainWindowFeatureTests.TaskSettlingHostedTests",
    "MainWindowFeatureTests.TaskStatusUnavailableHostedTests",
    "MainWindowFeatureTests.TaskContinuationHostedTests",
    "MainWindowFeatureTests.TaskPaneCaptureHostedTests",
    "MainWindowFeatureTests.TaskPaneEscapeHostedTests",
    "MainWindowFeatureTests.ActivityFeedSummaryEntryHostedTests",
    "MainWindowFeatureTests.TaskPaneSummaryEntryHostedTests",
    "MainWindowFeatureTests.TaskPaneSummaryEntryCaptureHostedTests",
    "MainWindowFeatureTests.TaskChangesTabHostedTests",
    "MainWindowFeatureTests.TaskChangesCaptureHostedTests",
    "MainWindowFeatureTests.TaskChangesTextHostedTests",
    "MainWindowFeatureTests.TaskChangesTextCaptureHostedTests",
    "MainWindowFeatureTests.TaskDetailOverflowHostedTests",
    "MainWindowFeatureTests.TaskStopConfirmationHostedTests",
    "MainWindowFeatureTests.TaskTopBarHostedTests",
    "MainWindowFeatureTests.TaskTopBarIntegratedHostedTests",
    "MainWindowFeatureTests.TaskTopBarCaptureHostedTests",
    "MainWindowFeatureTests.TaskTopBarLoadingHostedTests",
    "MainWindowFeatureTests.TaskTopBarLoadingMetricsHostedTests",
    "MainWindowFeatureTests.TaskDraftComposerHostedTests",
    "MainWindowFeatureTests.ParallelLaneRevealHostedTests",
    "MainWindowFeatureTests.PendingLaunchesTopBarHostedTests",
    "MainWindowFeatureTests.StatusGlyphCaptureHostedTests",
    "MainWindowFeatureTests.ModelPickerStatesHostedTests",
})
HOSTED_PACKAGE = "MainWindowFeature"
HOSTED_RESOURCE_BUNDLE = HOSTED_PACKAGE + "_" + HOSTED_PACKAGE + ".bundle"

# Identifier grammar, deliberately minimal: anything outside it is rejected, not
# escaped. Suite identity is everything before the last slash of a discovered
# id; the first segment is the dot-joined target and suite (or nested suites
# beyond further slashes), and the final segment is a function name with
# parentheses, which is what keeps suite definitions and XCTest methods out.
_SEGMENT = r"[A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)*"
_FUNCTION = r"[A-Za-z0-9_]+\([A-Za-z0-9_:]*\)"
DISCOVERED_ID_PATTERN = re.compile(
    rf"^(?P<suite>{_SEGMENT}(?:/{_SEGMENT})*)/(?P<function>{_FUNCTION})$"
)
SUITE_ID_PATTERN = re.compile(rf"^{_SEGMENT}(?:/{_SEGMENT})*$")
FUNCTION_ID_PATTERN = re.compile(
    rf"^(?P<base>{_SEGMENT}(?:/{_SEGMENT})*/{_FUNCTION})(?:/(?P<suffix>[^/]*))?$"
)
FILTER_TAIL = r"/[^/]+\([^/]*\)(?:/[^/]*)?$"

DEFINITION_KINDS = {"suite", "function"}
EVENT_KINDS = {
    "runStarted",
    "testStarted",
    "testEnded",
    "testCaseStarted",
    "testCaseEnded",
    "testSkipped",
    "issueRecorded",
    "runEnded",
}
COMPLETION_SUMMARY = re.compile(
    r"^Test run with (\d+) tests? in (\d+) suites? (passed|failed) after .+ seconds\.$"
)
STDOUT_SUMMARY = re.compile(
    r"Test run with (\d+) tests? in (\d+) suites? (passed|failed) after [0-9.]+ seconds"
)
XCTEST_EXECUTED = re.compile(r"Executed (\d+) tests?, with (\d+) failures")
LIBRARY_VERSION = re.compile(r"Testing Library Version: (\S+)")
XCTEST_LISTED_ID = re.compile(rf"^{_SEGMENT}/[A-Za-z0-9_]+$")


class RunnerError(Exception):
    """A fail-closed discovery, partitioning or execution error."""


class RunnerCleanupUnverified(Exception):
    """The runner could not verify that its owned process group stopped."""


@dataclass(frozen=True)
class Partition:
    """One guarded swift test process: the ids it must run and its filter."""

    name: str
    ids: tuple[str, ...]
    filter_expression: str | None


@dataclass
class ValidationResult:
    """Outcome of validating one partition's event stream."""

    ok: bool
    failures: list[str] = field(default_factory=list)
    tests: int | None = None
    suites: int | None = None
    testing_library_version: str | None = None
    skipped: list[str] = field(default_factory=list)


@dataclass
class PartitionResult:
    """Recorded evidence for one executed partition."""

    name: str
    filter_expression: str | None
    expected_tests: int
    returncode: int | None = None
    timed_out: bool = False
    duration_seconds: float = 0.0
    ok: bool = False
    failures: list[str] = field(default_factory=list)
    suites: int | None = None
    skipped: list[str] = field(default_factory=list)
    stdout_log: str | None = None
    stderr_log: str | None = None
    events_log: str | None = None
    backend: str = "swift-test"
    legacy_probe_stdout: str | None = None
    legacy_probe_stderr: str | None = None
    legacy_probe_returncode: int | None = None
    legacy_probe_timed_out: bool = False


@dataclass
class RunnerResult:
    """Final manifest for one package run."""

    ok: bool
    package: str
    mode: str
    output_dir: str
    discovered_tests: int = 0
    discovered_suites: int = 0
    partitions: list[PartitionResult] = field(default_factory=list)
    failures: list[str] = field(default_factory=list)
    manifest_path: str | None = None
    host_setup: dict = field(default_factory=dict)
    toolchain: dict = field(default_factory=dict)


def testing_interface_versions(platform: str) -> dict[str, str]:
    """Map every public Testing.framework interface under the platform path to its module version."""
    modules = os.path.join(platform, "Developer", "Library", "Frameworks", "Testing.framework",
                           "Modules", "Testing.swiftmodule")
    try:
        names = sorted(name for name in os.listdir(modules) if name.endswith(".swiftinterface")
                       and not name.endswith(".private.swiftinterface"))
    except OSError as error:
        raise RunnerError(f"cannot read Testing.framework interfaces: {error}") from error
    if not names:
        raise RunnerError(f"no public Testing.framework interface under {modules}")
    versions: dict[str, str] = {}
    for name in names:
        path = os.path.join(modules, name)
        tokens = set(INTERFACE_VERSION_TOKEN.findall(_read_text(path, strict=True)))
        if len(tokens) != 1:
            raise RunnerError(f"{path} carries {len(tokens)} -user-module-version tokens, expected 1")
        versions[path] = tokens.pop()
    return versions


def detect_testing_profile() -> tuple[ToolchainProfile, dict]:
    """Read the selected toolchain's Testing Library version once; unknown or mixed versions fail."""
    try:
        probe = subprocess.run(["xcrun", "--show-sdk-platform-path"], capture_output=True,
                               text=True, timeout=60, check=False)
    except (OSError, subprocess.SubprocessError) as error:
        raise RunnerError(f"xcrun --show-sdk-platform-path failed: {error}") from error
    platform = probe.stdout.strip()
    if probe.returncode != 0 or not platform:
        raise RunnerError(f"xcrun --show-sdk-platform-path failed (exit {probe.returncode})")
    interfaces = testing_interface_versions(platform)
    found = set(interfaces.values())
    if len(found) != 1:
        raise RunnerError(f"Testing.framework interfaces disagree on the library version: {interfaces}")
    key = found.pop()
    if key not in TOOLCHAIN_PROFILES:
        raise RunnerError(
            f"unsupported Testing Library version {key!r} (supported: {sorted(TOOLCHAIN_PROFILES)}) "
            "— toolchain not certified for this guard"
        )
    return TOOLCHAIN_PROFILES[key], {"profile": key, "platform_path": platform, "interfaces": interfaces}


def suite_identity(test_id: str) -> str:
    """Return everything before the last slash of a discovered test id."""
    head, _, tail = test_id.rpartition("/")
    if not head or not tail:
        raise RunnerError(f"not a target-qualified test identifier: {test_id!r}")
    return head


def suite_filter(suite: str) -> str:
    """Return the probed anchored filter that selects exactly one suite's functions.

    The function parentheses exclude suite definitions; the optional final
    segment matches Swift Testing execution ids' source-location suffix.
    """
    return "^" + re.escape(suite) + FILTER_TAIL


def parse_list_output(text: str) -> list[str]:
    """Parse ``swift test list --skip-build`` stdout into discovered test ids.

    Rejects any nonblank line outside the identifier grammar, duplicate ids,
    and empty discovery.
    """
    ids: list[str] = []
    seen: set[str] = set()
    for line in text.splitlines():
        if not line.strip():
            continue
        if not DISCOVERED_ID_PATTERN.match(line):
            if XCTEST_LISTED_ID.match(line):
                raise RunnerError(
                    f"XCTest test discovered (not supported by the guarded runner): {line!r}"
                )
            raise RunnerError(f"unrecognized test identifier in discovery output: {line!r}")
        if line in seen:
            raise RunnerError(f"duplicate discovered test identifier: {line!r}")
        seen.add(line)
        ids.append(line)
    if not ids:
        raise RunnerError("discovery produced no test identifiers")
    return ids


def build_partitions(ids: Sequence[str], mode: str) -> list[Partition]:
    """Group discovered ids into guarded partitions for the given mode."""
    if mode not in ("suites", "aggregate"):
        raise RunnerError(f"unsupported mode: {mode!r}")
    if mode == "aggregate":
        return [Partition("aggregate", tuple(sorted(ids)), None)]
    groups: dict[str, list[str]] = {}
    for test_id in sorted(ids):
        groups.setdefault(suite_identity(test_id), []).append(test_id)
    return [
        Partition(suite, tuple(members), suite_filter(suite))
        for suite, members in sorted(groups.items())
    ]


def validate_partitions(ids: Sequence[str], partitions: Sequence[Partition]) -> None:
    """Prove the partition filters match the discovery set disjointly and exhaustively."""
    all_ids = list(ids)
    coverage: dict[str, int] = {test_id: 0 for test_id in all_ids}
    for partition in partitions:
        partition_ids = set(partition.ids)
        unknown = partition_ids - set(all_ids)
        if unknown:
            raise RunnerError(
                f"partition {partition.name!r} contains ids absent from discovery: "
                f"{sorted(unknown)!r}"
            )
        if partition.filter_expression is None:
            matched = set(all_ids)
        else:
            pattern = re.compile(partition.filter_expression)
            matched = {test_id for test_id in all_ids if pattern.search(test_id)}
        if matched != partition_ids:
            missing = sorted(matched - partition_ids)
            extra = sorted(partition_ids - matched)
            raise RunnerError(
                f"partition {partition.name!r} filter mismatch: "
                f"unmatched-by-filter={missing!r} not-in-discovery-match={extra!r}"
            )
        for test_id in partition.ids:
            coverage[test_id] += 1
    miscovered = sorted(test_id for test_id, count in coverage.items() if count != 1)
    if miscovered:
        raise RunnerError(
            f"discovered tests not covered by exactly one partition: {miscovered!r}"
        )


def _first_message(payload: dict) -> tuple[object, object]:
    messages = payload.get("messages")
    if not isinstance(messages, list) or not messages or not isinstance(messages[0], dict):
        return None, None
    return messages[0].get("symbol"), messages[0].get("text")


def validate_event_lines(
    lines: Sequence[str], expected_ids: Sequence[str],
    profile: ToolchainProfile = DEFAULT_PROFILE, backend: str = "swift-test",
) -> ValidationResult:
    """Validate one partition's JSONL event stream against its discovered identities.

    Every expected identity must be defined exactly once (source-suffix
    stripped), and each must finish exactly once: one started plus one passed
    ended, or one explicit skip — a skip is accounted for coverage but is a
    validation failure. Suite definition/start/end events are tracked but never
    inflate coverage. runStarted must come first, runEnded last and passing,
    with logical test and suite counts equal to the expected set and the suite
    definitions. Every record must carry the profile's schema for the backend
    (hosted: ``appkit-host``) and runStarted the profile's library version.
    """
    schema = profile.hosted_schema if backend == "appkit-host" else profile.ordinary_schema
    result = ValidationResult(ok=False)
    failures = result.failures
    expected = list(expected_ids)
    expected_set = set(expected)

    suite_defs: dict[str, int] = {}
    function_defs: dict[str, dict] = {}
    base_to_full: dict[str, str] = {}
    function_state: dict[str, dict] = {}
    suite_state: dict[str, dict] = {}
    run_started = False
    library_version_seen = False
    summary_text: str | None = None
    summary_symbol: str | None = None
    saw_event = False
    saw_run_ended = False

    for index, line in enumerate(lines, 1):
        if not line.strip():
            failures.append(f"line {index}: blank line in event stream")
            continue
        try:
            record = json.loads(line)
        except json.JSONDecodeError as error:
            failures.append(f"line {index}: malformed JSON ({error})")
            continue
        if not isinstance(record, dict):
            failures.append(f"line {index}: event stream record is not an object")
            continue
        version = record.get("version")
        if version != schema:
            failures.append(
                f"line {index}: unsupported event-stream schema version {version!r} "
                f"(expected {schema!r} for {backend} on Testing Library {profile.library})"
            )
        kind = record.get("kind")
        payload = record.get("payload")
        if kind not in ("test", "event") or not isinstance(payload, dict):
            failures.append(f"line {index}: malformed record (kind={kind!r})")
            continue
        payload_kind = payload.get("kind")

        if kind == "test":
            if saw_event:
                failures.append(f"line {index}: test definition after events began")
                continue
            identifier = payload.get("id")
            if not isinstance(identifier, str):
                failures.append(f"line {index}: definition without a string id")
                continue
            if payload_kind == "suite":
                if not SUITE_ID_PATTERN.match(identifier) or DISCOVERED_ID_PATTERN.match(identifier):
                    failures.append(f"line {index}: unrecognized suite definition id {identifier!r}")
                    continue
                if identifier in suite_defs:
                    failures.append(f"line {index}: duplicate suite definition {identifier!r}")
                    continue
                suite_defs[identifier] = index
                suite_state[identifier] = {"started": 0, "ended": 0, "end_symbol": None}
            elif payload_kind == "function":
                match = FUNCTION_ID_PATTERN.match(identifier)
                if not match:
                    failures.append(
                        f"line {index}: unrecognized function definition id {identifier!r}"
                    )
                    continue
                base = match.group("base")
                if base not in expected_set:
                    failures.append(
                        f"line {index}: unexpected function definition {base!r} "
                        "(not in discovery)"
                    )
                if base in base_to_full:
                    failures.append(
                        f"line {index}: duplicate function definition for {base!r}"
                    )
                    continue
                parameterized = payload.get("isParameterized")
                if not isinstance(parameterized, bool):
                    failures.append(
                        f"line {index}: function definition {base!r} lacks boolean "
                        "isParameterized"
                    )
                base_to_full[base] = identifier
                function_defs[identifier] = {"base": base, "parameterized": parameterized}
                function_state[base] = {
                    "started": 0,
                    "ended": 0,
                    "skipped": 0,
                    "case_started": 0,
                    "case_ended": 0,
                }
            else:
                failures.append(f"line {index}: unknown test definition kind {payload_kind!r}")
            continue

        saw_event = True
        if saw_run_ended:
            failures.append(f"line {index}: event after runEnded")
            continue
        if payload_kind not in EVENT_KINDS:
            failures.append(
                f"line {index}: unrecognized event kind {payload_kind!r} "
                f"(supported: {sorted(EVENT_KINDS)})"
            )
            continue

        if payload_kind == "runStarted":
            if run_started:
                failures.append(f"line {index}: duplicate runStarted")
                continue
            run_started = True
            for message in payload.get("messages") or []:
                if not isinstance(message, dict):
                    continue
                match = LIBRARY_VERSION.search(str(message.get("text", "")))
                if match:
                    library_version_seen = True
                    version_text = match.group(1)
                    result.testing_library_version = version_text
                    if version_text != profile.library:
                        failures.append(
                            f"line {index}: unsupported Testing Library version "
                            f"{version_text!r} (expected {profile.library!r}) — toolchain not "
                            "certified for this guard"
                        )
            continue
        if payload_kind == "runEnded":
            symbol, text = _first_message(payload)
            summary_symbol = symbol
            summary_text = text if isinstance(text, str) else None
            saw_run_ended = True
            continue
        if not run_started:
            failures.append(f"line {index}: {payload_kind} before runStarted")
            continue

        test_id = payload.get("testID")
        if not isinstance(test_id, str):
            failures.append(f"line {index}: {payload_kind} without a string testID")
            continue
        if payload_kind == "issueRecorded":
            failures.append(f"line {index}: issue recorded for {test_id!r}")
            continue
        if test_id in function_defs:
            definition = function_defs[test_id]
            base = definition["base"]
            state = function_state[base]
            if payload_kind == "testStarted":
                state["started"] += 1
                if state["started"] > 1:
                    failures.append(f"line {index}: duplicate testStarted for {base!r}")
            elif payload_kind == "testEnded":
                if state["started"] < 1:
                    failures.append(f"line {index}: testEnded without testStarted for {base!r}")
                if state["ended"] >= 1:
                    failures.append(f"line {index}: duplicate testEnded for {base!r}")
                state["ended"] += 1
                symbol, _ = _first_message(payload)
                if symbol != "pass":
                    failures.append(
                        f"line {index}: test {base!r} ended with symbol {symbol!r}"
                    )
            elif payload_kind == "testSkipped":
                state["skipped"] += 1
                if state["skipped"] > 1:
                    failures.append(f"line {index}: duplicate testSkipped for {base!r}")
                result.skipped.append(base)
            elif payload_kind in ("testCaseStarted", "testCaseEnded"):
                if definition["parameterized"] is not True:
                    failures.append(
                        f"line {index}: test case event for non-parameterized test {base!r}"
                    )
                if payload_kind == "testCaseStarted":
                    state["case_started"] += 1
                else:
                    state["case_ended"] += 1
            else:
                failures.append(f"line {index}: unexpected event kind for function {base!r}")
        elif test_id in suite_defs:
            state = suite_state[test_id]
            if payload_kind == "testStarted":
                state["started"] += 1
                if state["started"] > 1:
                    failures.append(f"line {index}: duplicate suite start for {test_id!r}")
            elif payload_kind == "testEnded":
                if state["started"] < 1:
                    failures.append(f"line {index}: suite end without start for {test_id!r}")
                if state["ended"] >= 1:
                    failures.append(f"line {index}: duplicate suite end for {test_id!r}")
                state["ended"] += 1
                symbol, _ = _first_message(payload)
                state["end_symbol"] = symbol
                if symbol != "pass":
                    failures.append(
                        f"line {index}: suite {test_id!r} ended with symbol {symbol!r}"
                    )
            else:
                failures.append(
                    f"line {index}: unexpected event kind {payload_kind!r} for suite {test_id!r}"
                )
        else:
            failures.append(f"line {index}: event for unknown test id {test_id!r}")

    if not run_started:
        failures.append("no runStarted event")
    if not library_version_seen:
        failures.append("runStarted did not report a Testing Library version")
    if summary_text is None:
        failures.append("no runEnded event")
    else:
        match = COMPLETION_SUMMARY.match(summary_text)
        if not match:
            failures.append(f"unrecognized completion summary: {summary_text!r}")
        else:
            result.tests = int(match.group(1))
            result.suites = int(match.group(2))
            if match.group(3) != "passed" or summary_symbol != "pass":
                failures.append(
                    f"completion summary reports a non-passing run (symbol={summary_symbol!r})"
                )
            if result.tests != len(expected):
                failures.append(
                    f"summary reports {result.tests} logical tests, expected {len(expected)}"
                )
            if result.suites != len(suite_defs):
                failures.append(
                    f"summary reports {result.suites} suites, stream defines {len(suite_defs)}"
                )

    for suite_id, state in sorted(suite_state.items()):
        if state["started"] != 1 or state["ended"] != 1:
            failures.append(
                f"suite {suite_id!r} must start and end exactly once "
                f"(started={state['started']}, ended={state['ended']})"
            )

    for base in expected:
        if base not in base_to_full:
            failures.append(f"missing function definition for discovered test {base!r}")
            failures.append(f"missing execution for discovered test {base!r}")
            continue
        state = function_state[base]
        terminal = state["ended"] + state["skipped"]
        if terminal == 0:
            if state["started"]:
                failures.append(f"unfinished test {base!r}: started but never ended or skipped")
            else:
                failures.append(f"missing execution for discovered test {base!r}")
        elif terminal > 1:
            failures.append(f"multiple terminal events for test {base!r}")
        elif state["skipped"]:
            failures.append(
                f"test {base!r} was skipped — explicit skips are validation failures"
            )
        elif state["started"] != 1 or state["ended"] != 1:
            failures.append(
                f"test {base!r} needs exactly one started and one ended "
                f"(started={state['started']}, ended={state['ended']})"
            )
        parameterized = function_defs[base_to_full[base]]["parameterized"]
        if parameterized is True and state["skipped"] == 0:
            if state["case_started"] == 0:
                failures.append(f"parameterized test {base!r} ran no test cases")
            elif state["case_started"] != state["case_ended"]:
                failures.append(
                    f"unfinished test cases for {base!r} "
                    f"(started={state['case_started']}, ended={state['case_ended']})"
                )

    result.ok = not failures
    return result


def validate_stdout(
    text: str, expected_tests: int, expected_suites: int | None,
    profile: ToolchainProfile = DEFAULT_PROFILE, filtered: bool = False,
) -> list[str]:
    """Validate a partition's captured stdout: exact summary plus 0/0 XCTest.

    The XCTest report is required unless the profile allows its absence for a filtered run;
    every report present must be 0/0 either way.
    """
    failures: list[str] = []
    matches = list(STDOUT_SUMMARY.finditer(text))
    if not matches:
        failures.append("stdout has no Swift Testing completion summary")
    else:
        if len(matches) > 1:
            failures.append("stdout has multiple Swift Testing completion summaries")
        match = matches[0]
        tests, suites, outcome = int(match.group(1)), int(match.group(2)), match.group(3)
        if outcome != "passed":
            failures.append(f"stdout completion summary reports {outcome!r}")
        if tests != expected_tests:
            failures.append(
                f"stdout summary reports {tests} tests, expected {expected_tests}"
            )
        if expected_suites is not None and suites != expected_suites:
            failures.append(
                f"stdout summary reports {suites} suites, expected {expected_suites}"
            )
    executed = list(XCTEST_EXECUTED.finditer(text))
    if not executed and not (filtered and profile.filtered_xctest_report_optional):
        failures.append("no legacy XCTest execution report on stdout")
    for match in executed:
        tests, test_failures = int(match.group(1)), int(match.group(2))
        if tests != 0 or test_failures != 0:
            failures.append(
                f"legacy XCTest run reported {tests} tests with {test_failures} "
                "failures — expected 0 tests and 0 failures"
            )
    return failures


def _group_status(pgid: int, timeout: float) -> tuple[bool, list[int]]:
    """Observe the leader and live group members without reaping the leader."""
    listing = subprocess.run(
        ["ps", "-axo", "pid=,pgid=,stat="],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        timeout=timeout, check=True,
    ).stdout
    leader_done = False
    live_members = []
    for line in listing.splitlines():
        pid_text, group_text, state = line.split()
        if int(group_text) != pgid:
            continue
        pid = int(pid_text)
        if state.startswith("Z"):
            if pid == pgid:
                leader_done = True
        else:
            live_members.append(pid)
    return leader_done, live_members


def _signal_group(pgid: int, sig: int) -> None:
    """Signal the process group this runner owns via start_new_session."""
    try:
        os.killpg(pgid, sig)
    except (ProcessLookupError, PermissionError):
        # Darwin can report EPERM for a group containing only zombies.
        # The post-KILL probe verifies inactivity independently of these errors.
        pass


def run_process(
    argv: Sequence[str],
    cwd: str,
    timeout: float,
    stdout_path: str,
    stderr_path: str,
    env: dict[str, str] | None = None,
) -> tuple[int | None, bool, float]:
    """Run argv in its own process group with redirected logs and a bounded timeout."""
    global owned_cleanup_unverified
    if owned_cleanup_unverified:
        raise RunnerCleanupUnverified("a previous owned process group has unverified cleanup")

    started = time.monotonic()
    timed_out = False
    received_signal = None

    def record_interrupt(signum, frame):
        nonlocal received_signal
        if received_signal is None:
            received_signal = signum

    def raise_if_interrupted():
        if owned_stop_requested():
            record_interrupt(signal.SIGTERM, None)
        if received_signal is not None:
            raise KeyboardInterrupt(f"runner received {signal.Signals(received_signal).name}")

    with open(stdout_path, "wb") as out, open(stderr_path, "wb") as err:
        previous_handlers = {}
        try:
            # A signal can arrive while Popen is starting. Record it without
            # unwinding until the runner has the handle to its new group.
            for sig in (signal.SIGINT, signal.SIGTERM):
                previous_handlers[sig] = signal.signal(sig, record_interrupt)
            raise_if_interrupted()
            process = subprocess.Popen(
                argv,
                cwd=cwd,
                stdin=subprocess.DEVNULL,
                stdout=out,
                stderr=err,
                start_new_session=True,
                env=env,
            )
            owned_cleanup_unverified = True
            pgid = process.pid

            def reap_verified_leader() -> int:
                global owned_cleanup_unverified
                try:
                    code = process.wait(timeout=TERM_GRACE_SECONDS)
                except (OSError, subprocess.SubprocessError) as error:
                    raise RunnerCleanupUnverified(f"cannot reap verified leader of owned group {pgid}: {error}") from error
                owned_cleanup_unverified = False
                return code

            def cleanup() -> int:
                # Keep the leader unreaped throughout signalling and probing so its
                # PID cannot be reused for an unrelated process group. The signal
                # handlers keep recording interrupts without unwinding cleanup.
                try:
                    _signal_group(pgid, signal.SIGTERM)
                    time.sleep(TERM_GRACE_SECONDS)
                    _signal_group(pgid, signal.SIGKILL)
                    cleanup_deadline = time.monotonic() + TERM_GRACE_SECONDS
                    while True:
                        remaining = cleanup_deadline - time.monotonic()
                        leader_done, live_members = _group_status(pgid, max(0.1, remaining))
                        if leader_done and not live_members:
                            return reap_verified_leader()
                        if remaining <= 0:
                            raise RunnerCleanupUnverified(f"owned group {pgid} did not stop")
                        time.sleep(min(0.05, remaining))
                except (OSError, subprocess.SubprocessError, ValueError) as error:
                    raise RunnerCleanupUnverified(f"cannot verify cleanup of owned group {pgid}: {error}") from error

            deadline = time.monotonic() + timeout
            leader_done = False
            live_members = []
            probe_error = None
            try:
                while received_signal is None and not owned_stop_requested():
                    # macOS Python 3.9 lacks os.waitid. Observe the zombie leader
                    # with ps and keep group ownership pinned until the proof ends.
                    leader_done, live_members = _group_status(
                        pgid, min(5.0, max(0.1, deadline - time.monotonic()))
                    )
                    if leader_done:
                        break
                    remaining = deadline - time.monotonic()
                    if remaining <= 0:
                        timed_out = True
                        break
                    time.sleep(min(0.1, remaining))
            except (OSError, subprocess.SubprocessError, ValueError) as error:
                probe_error = error
                timed_out = time.monotonic() >= deadline
            except BaseException:
                cleanup()
                raise

            if leader_done and not live_members:
                returncode = reap_verified_leader()
            else:
                returncode = cleanup()
                if leader_done:
                    err.write(b"runner: owned descendants survived process exit\n")
                if probe_error is not None:
                    err.write(f"runner: exit probe failed: {probe_error}\n".encode())
                if (leader_done or probe_error is not None) and not returncode:
                    returncode = 1
        finally:
            for sig, previous in previous_handlers.items():
                signal.signal(sig, previous)
    raise_if_interrupted()
    return returncode, timed_out, time.monotonic() - started


def _read_text(path: str, strict: bool) -> str:
    with open(path, "rb") as handle:
        data = handle.read()
    if strict:
        return data.decode("utf-8")
    return data.decode("utf-8", errors="replace")


def _log_name(index: int, name: str, suffix: str) -> str:
    safe = re.sub(r"[^A-Za-z0-9_.-]", "_", name)
    return f"{index:02d}-{safe}.{suffix}"


@dataclass(frozen=True)
class AppKitHost:
    executable: str
    bundle: str
    testing_image: str
    environment: dict[str, str]


def requires_appkit_host(package: str, partition: Partition) -> bool:
    """Select one exact allowlisted suite; never combine hosted or ordinary identities."""
    identities = {suite_identity(test_id) for test_id in partition.ids}
    hosted = identities.intersection(HOSTED_SUITES)
    if not hosted and partition.name not in HOSTED_SUITES:
        return False
    if os.path.basename(package) != HOSTED_PACKAGE:
        raise RunnerError("hosted suite discovered in an unsupported package")
    if partition.name not in HOSTED_SUITES or identities != {partition.name}:
        raise RunnerError("AppKit hosted tests require one exact suite in --mode suites; aggregate or mixed selections are unsupported")
    if partition.filter_expression != suite_filter(partition.name):
        raise RunnerError("AppKit hosted partition has an inconsistent filter")
    return True


def order_partitions_for_execution(package: str, partitions: list[Partition]) -> list[Partition]:
    """Run admitted AppKit suites first, preserving order and partition identities."""
    hosted = []
    ordinary = []
    for partition in partitions:
        (hosted if requires_appkit_host(package, partition) else ordinary).append(partition)
    return hosted + ordinary


def prepare_appkit_host(swift: str, package: str, output_dir: str,
                        deadline: float, evidence: dict,
                        profile: ToolchainProfile = DEFAULT_PROFILE) -> AppKitHost:
    """Build, sign and activation-check an isolated synchronous AppKit application."""
    def stage(name, argv, env=None):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise RunnerError("AppKit host setup exhausted the build budget")
        stdout = os.path.join(output_dir, name + ".stdout.log")
        stderr = os.path.join(output_dir, name + ".stderr.log")
        code, timed_out, elapsed = run_process(argv, package, remaining, stdout, stderr, env=env)
        evidence[name] = {"argv": argv, "stdout_log": stdout, "stderr_log": stderr,
                          "returncode": code, "timed_out": timed_out, "duration_seconds": elapsed}
        if code != 0 or timed_out:
            if name == "host-activation":
                # A dirty defaults domain makes the self-test exit non-zero: name that cause.
                specific = [failure for failure in validate_host_defaults_receipt(
                    _read_text(stderr, strict=False), "activation self-test stderr")
                    if failure.startswith(("host persisted settings", "host defaults check failed"))]
                if specific:
                    raise RunnerError(f"AppKit host activation self-test: {specific[0]}; logs: {stdout} {stderr}")
            raise RunnerError(f"AppKit host {name} failed; logs: {stdout} {stderr}")
        return _read_text(stdout, strict=True).strip()

    compiler = stage("host-compiler-path", ["xcrun", "--find", "swiftc"])
    selected_swift = stage("host-swift-path", ["xcrun", "--find", "swift"])
    actual_swift = shutil.which(swift)
    if actual_swift is None or os.path.realpath(actual_swift) not in (os.path.realpath(selected_swift), "/usr/bin/swift"):
        raise RunnerError("AppKit host requires swift from the selected xcrun toolchain")
    platform = stage("host-platform-path", ["xcrun", "--show-sdk-platform-path"])
    sdk = stage("host-sdk-path", ["xcrun", "--show-sdk-path"])
    version = stage("host-compiler-version", [compiler, "--version"])
    swift_version = stage("host-swift-version", [swift, "--version"])
    if swift_version != version:
        raise RunnerError("AppKit host compiler and package Swift versions differ")
    framework_dir = os.path.join(platform, "Developer", "Library", "Frameworks")
    testing = os.path.join(framework_dir, "Testing.framework", "Testing")
    requirement = f"AppKit host requires Testing Library {profile.library} public interface"
    try:
        interface_versions = testing_interface_versions(platform)
    except RunnerError as error:
        raise RunnerError(f"{requirement}: {error}") from error
    if not os.path.isfile(testing) or set(interface_versions.values()) != {profile.library}:
        raise RunnerError(requirement)
    evidence["compatibility"] = {"compiler_version": version, "testing_image": testing,
                                 "testing_library_version": profile.library, "schema": profile.hosted_schema}
    build_path = stage("host-build-path", [swift, "build", "--show-bin-path"])
    bundle = os.path.join(build_path, profile.host_bundle, "Contents", "MacOS",
                          os.path.splitext(profile.host_bundle)[0])
    if not os.path.isfile(bundle):
        raise RunnerError(f"AppKit host test bundle is missing: {bundle}")
    module_resources = os.path.join(build_path, HOSTED_RESOURCE_BUNDLE)
    if not os.path.isdir(module_resources):
        raise RunnerError(f"AppKit host module resource bundle is missing: {module_resources}")
    app = os.path.join(output_dir, "AppKitTestHost-" + uuid.uuid4().hex + ".app")
    contents = os.path.join(app, "Contents")
    os.makedirs(os.path.join(contents, "MacOS"))
    executable = os.path.join(contents, "MacOS", "AppKitTestHost")
    with open(os.path.join(contents, "Info.plist"), "wb") as handle:
        plistlib.dump({"CFBundleIdentifier": "dev.harflow.testhost." + uuid.uuid4().hex,
                      "CFBundleExecutable": "AppKitTestHost", "CFBundlePackageType": "APPL",
                      "NSHighResolutionCapable": True, "NSQuitAlwaysKeepsWindows": False}, handle)
    source = os.path.join(os.path.dirname(os.path.abspath(__file__)), "support", "AppKitTestHost.swift")
    stage("host-compile", [compiler, "-parse-as-library", "-sdk", sdk, source, "-F", framework_dir,
                           "-framework", "Testing", "-Xlinker", "-rpath", "-Xlinker",
                           framework_dir]
          + [flag for rpath in profile.host_extra_rpaths
             for flag in ("-Xlinker", "-rpath", "-Xlinker", os.path.join(platform, rpath))]
          + ["-o", executable])
    # The production loaders resolve Bundle.resourceURL inside an .app, i.e.
    # Contents/Resources; development-build fallback is deliberately absent, so
    # the built module bundle must be inside the app before it is sealed by
    # codesign. A missing bundle fails closed instead of degrading.
    resource_destination = os.path.join(contents, "Resources", HOSTED_RESOURCE_BUNDLE)
    shutil.copytree(module_resources, resource_destination)
    resource_entries = sorted(
        os.path.relpath(os.path.join(current, name), resource_destination)
        for current, _, names in os.walk(resource_destination)
        for name in names
    )
    evidence["host-resource-bundle"] = {
        "source": module_resources,
        "destination": resource_destination,
        "entries": resource_entries,
    }
    stage("host-sign", ["codesign", "--force", "--sign", "-", app])
    environment = {key: value for key, value in os.environ.items() if not key.startswith("DYLD_")}
    for key in ("HOME", "CFFIXED_USER_HOME", "TMPDIR"):
        directory = os.path.join(output_dir, "host-scratch", key)
        os.makedirs(directory, exist_ok=True)
        environment[key] = directory
    receipt = stage("host-activation", [executable, "--activation-self-test"], environment)
    receipt_lines = [line.strip() for line in receipt.splitlines()]
    activation_lines = [line for line in receipt_lines if line.startswith("APPKIT_ACTIVATION")]
    if activation_lines != ["APPKIT_ACTIVATION active=true key=true"]:
        raise RunnerError("AppKit host activation self-test did not produce the required receipt")
    if not any(line.startswith("APPKIT_WINDOW_UNCONSTRAINED ok=true topOnScreen=true ") for line in receipt_lines):
        raise RunnerError("AppKit host activation self-test did not prove size-preserving, on-screen window frames")
    activation_defaults = validate_host_defaults_receipt(
        _read_text(evidence["host-activation"]["stderr_log"], strict=False), "activation self-test stderr")
    if activation_defaults:
        raise RunnerError(f"AppKit host activation self-test: {activation_defaults[0]}")
    exception_stdout = os.path.join(output_dir, "host-exception.stdout.log")
    exception_stderr = os.path.join(output_dir, "host-exception.stderr.log")
    exception_argv = [executable, "--exception-self-test"]
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise RunnerError("AppKit host setup exhausted the build budget")
    code, timed_out, elapsed = run_process(exception_argv, package, remaining, exception_stdout, exception_stderr,
                                           env=environment)
    evidence["host-exception"] = {"argv": exception_argv, "stdout_log": exception_stdout,
                                  "stderr_log": exception_stderr, "returncode": code,
                                  "timed_out": timed_out, "duration_seconds": elapsed}
    if timed_out:
        raise RunnerError("AppKit host exception self-test timed out")
    if code == 3:
        raise RunnerError("AppKit host exception self-test hit its watchdog: the exception was swallowed")
    if code == 0:
        raise RunnerError("AppKit host exception self-test exited zero")
    # Abnormal termination is necessary but not sufficient: it must carry the expected
    # post-raise identity — the uncaught handler's or signal handler's `APPKIT_EXCEPTION`
    # line, or AppKit's terminating text — naming NSInvalidArgumentException with the
    # self-test reason. The pre-raise breadcrumb carries no reason on purpose, so a signal
    # exit without the identity (an unrelated crash) and a plain nonzero exit are both
    # rejected however their stderr reads.
    exception_stderr_text = _read_text(exception_stderr, strict=True)
    identity_line = "APPKIT_EXCEPTION name=NSInvalidArgumentException reason=AppKitTestHost exception self-test"
    has_identity = identity_line in exception_stderr_text \
        or ("uncaught exception 'NSInvalidArgumentException'" in exception_stderr_text
            and "AppKitTestHost exception self-test" in exception_stderr_text)
    if code >= 0 or not has_identity:
        raise RunnerError("AppKit host exception self-test terminated without abnormal termination and the expected identity")
    evidence["executable"] = executable
    evidence["bundle"] = bundle
    return AppKitHost(executable, bundle, testing, environment)


def validate_legacy_probe(
    text: str, profile: ToolchainProfile = DEFAULT_PROFILE, stderr: str = ""
) -> list[str]:
    """Require legacy-only execution reports, each with zero tests/failures.

    Profiles with optional filtered reports also accept empty stdout plus the exact
    "No matching test cases were run" warning line on stderr.
    """
    reports = list(XCTEST_EXECUTED.finditer(text))
    if not reports:
        if (profile.filtered_xctest_report_optional and not text.strip()
                and NO_MATCHING_TESTS_WARNING in stderr.splitlines()):
            return []
        return ["no legacy XCTest execution report on probe stdout"]
    return ["legacy XCTest probe reported nonzero tests or failures"
            for report in reports if int(report.group(1)) or int(report.group(2))]


def validate_host_summary(text: str, tests: int, suites: int | None) -> list[str]:
    """Validate the host's real stderr summary separately from the legacy probe."""
    # Reuse the existing exact summary checks without introducing synthetic evidence.
    return [failure.replace("stdout", "host stderr") for failure in
            validate_stdout(text, tests, suites) if "XCTest" not in failure]


HOST_DEFAULTS_RECEIPT = "APPKIT_DEFAULTS persistent=empty"
HOST_DEFAULTS_PREFIX = "APPKIT_DEFAULTS "


def validate_host_defaults_receipt(text: str, label: str = "host stderr") -> list[str]:
    """Require the host's end-of-run defaults receipt; report leftover settings distinctly.

    The receipt means the host's own NSUserDefaults persistent domain was empty or nil at exit. It
    does not prove that no preferences file exists, nor does it cover AppKit reads that bypass
    NSUserDefaults.
    """
    lines = [line.strip() for line in text.splitlines()]
    persisted = [line for line in lines if line.startswith(HOST_DEFAULTS_PREFIX + "persistent=non-empty")]
    if persisted:
        return [f"host persisted settings: {persisted[0]}"]
    problems = [line for line in lines if line.startswith(HOST_DEFAULTS_PREFIX) and line != HOST_DEFAULTS_RECEIPT]
    if problems:
        return [f"host defaults check failed: {problems[0]}"]
    if HOST_DEFAULTS_RECEIPT not in lines:
        return [f"{label} has no defaults receipt ({HOST_DEFAULTS_RECEIPT})"]
    return []


def make_prefs_guard(state_dir: str | None = None) -> "prefs_guard.PrefsGuard":
    """The runner's guard: the real Preferences folder, read-only, watching the earlier leak classes too."""
    return prefs_guard.PrefsGuard(state_dir=state_dir, leak_classes=True)


def ordinary_environment(output_dir: str) -> dict[str, str]:
    """A scratch HOME, CFFIXED_USER_HOME and TMPDIR for ordinary test partitions.

    Ordinary suites construct production modules (for example the app shell's module registry test), whose
    isolated preference store lives under HOME. Under the real HOME that would create a directory in the
    user's Application Support, so they get the same kind of scratch home the hosted partitions get.
    """
    environment = {key: value for key, value in os.environ.items() if not key.startswith("DYLD_")}
    for key in ("HOME", "CFFIXED_USER_HOME", "TMPDIR"):
        directory = os.path.join(output_dir, "ordinary-scratch", key)
        os.makedirs(directory, exist_ok=True)
        environment[key] = directory
    return environment


def guard_findings(guard, label: str, *, begin: bool = False) -> list[str]:
    """Run one guard step; every finding or guard error becomes a failure line."""
    try:
        findings = guard.snapshot() if begin else guard.check()
    except prefs_guard.PrefsGuardError as error:
        return [f"preferences guard ({label}): {error}"]
    return [f"preferences guard ({label}): {line}" for line in findings]


def _execute_partition(
    swift: str,
    package: str,
    partition: Partition,
    timeout: float,
    output_dir: str,
    index: int,
    host: AppKitHost | None = None,
    profile: ToolchainProfile = DEFAULT_PROFILE,
) -> PartitionResult:
    """Run one guarded swift test process and validate its evidence."""
    result = PartitionResult(
        name=partition.name,
        filter_expression=partition.filter_expression,
        expected_tests=len(partition.ids),
    )
    stdout_log = os.path.join(output_dir, _log_name(index, partition.name, "stdout.log"))
    stderr_log = os.path.join(output_dir, _log_name(index, partition.name, "stderr.log"))
    events_log = os.path.join(output_dir, _log_name(index, partition.name, "events.jsonl"))
    result.stdout_log = stdout_log
    result.stderr_log = stderr_log
    result.events_log = events_log
    if os.path.exists(events_log):
        os.remove(events_log)

    hosted = requires_appkit_host(package, partition)
    if hosted and host is None:
        raise RunnerError("AppKit hosted partition requires a prepared host; no fallback is allowed")
    if host is not None and not hosted:
        raise RunnerError("AppKit host supplied for an unsupported partition")
    deadline = time.monotonic() + timeout
    if hosted:
        result.backend = "appkit-host"
        result.legacy_probe_stdout = os.path.join(output_dir, _log_name(index, partition.name, "legacy.stdout.log"))
        result.legacy_probe_stderr = os.path.join(output_dir, _log_name(index, partition.name, "legacy.stderr.log"))
        probe = [swift, "test", "--skip-build", "--disable-swift-testing", "--filter", partition.filter_expression]
        code, expired, _ = run_process(probe, package, max(0.001, deadline - time.monotonic()),
                                      result.legacy_probe_stdout, result.legacy_probe_stderr)
        result.legacy_probe_returncode = code
        result.legacy_probe_timed_out = expired
        if code != 0 or expired:
            result.failures.append(f"legacy XCTest probe failed (exit {code}, timed_out={expired})")
        result.failures.extend(validate_legacy_probe(
            _read_text(result.legacy_probe_stdout, strict=False), profile,
            _read_text(result.legacy_probe_stderr, strict=False)))
        if result.failures or time.monotonic() >= deadline:
            result.duration_seconds = timeout - max(0, deadline - time.monotonic())
            result.timed_out = expired or time.monotonic() >= deadline
            if result.timed_out:
                result.failures.append("partition deadline exhausted during legacy probe")
            return result
    argv = [swift, "test", "--skip-build", "--no-parallel"]
    if partition.filter_expression is not None:
        argv += ["--filter", partition.filter_expression]
    argv += ["--event-stream-output-path", events_log]

    if hosted:
        argv = [host.executable, host.bundle, host.testing_image, partition.filter_expression, events_log]
    returncode, timed_out, elapsed = run_process(
        argv, cwd=package, timeout=max(0.001, deadline - time.monotonic()),
        stdout_path=stdout_log, stderr_path=stderr_log,
        env=host.environment if hosted else ordinary_environment(output_dir),
    )
    result.returncode = returncode
    result.timed_out = timed_out
    result.duration_seconds = timeout - max(0, deadline - time.monotonic())
    if timed_out:
        result.failures.append(
            f"partition timed out after {timeout:g}s and its process group was terminated"
        )
    if returncode != 0:
        result.failures.append(f"{result.backend} exited with {returncode}")

    stdout_text = _read_text(stdout_log, strict=False)
    if not os.path.exists(events_log):
        result.failures.append("event stream file was not written")
        return result
    try:
        events_text = _read_text(events_log, strict=True)
    except UnicodeDecodeError:
        result.failures.append("event stream is not valid UTF-8")
        return result
    validation = validate_event_lines(events_text.splitlines(), partition.ids, profile, result.backend)
    result.suites = validation.suites
    result.skipped = validation.skipped
    result.failures.extend(validation.failures)
    if hosted:
        host_stderr = _read_text(stderr_log, strict=False)
        result.failures.extend(validate_host_summary(host_stderr, len(partition.ids), result.suites))
        result.failures.extend(validate_host_defaults_receipt(host_stderr))
    else:
        result.failures.extend(
            validate_stdout(stdout_text, expected_tests=len(partition.ids), expected_suites=result.suites,
                            profile=profile, filtered=partition.filter_expression is not None)
        )
    result.ok = not result.failures
    return result


def run_package(
    package: str,
    mode: str,
    swift: str = "swift",
    output_dir: str | None = None,
    partition_timeout: float | None = None,
    build_timeout: float = BUILD_TIMEOUT_SECONDS,
    discovery_timeout: float = DISCOVERY_TIMEOUT_SECONDS,
    guard=None,
) -> RunnerResult:
    """Build, discover, partition, run and validate one Swift package's tests.

    ``guard`` watches the real Preferences folder around every hosted launch (host activation and each
    hosted partition). It is created from the real home only when the run contains hosted partitions;
    tests pass a guard on a temporary directory. A guard finding fails the run.
    """
    package = os.path.abspath(package)
    if not os.path.isfile(os.path.join(package, "Package.swift")):
        raise RunnerError(f"no Package.swift under {package!r}")
    if mode not in ("suites", "aggregate"):
        raise RunnerError(f"unsupported mode: {mode!r}")
    if output_dir is None:
        output_dir = tempfile.mkdtemp(prefix="harflow-swift-test-")
    else:
        os.makedirs(output_dir, exist_ok=True)
    if partition_timeout is None:
        partition_timeout = SUITE_TIMEOUT_SECONDS if mode == "suites" else AGGREGATE_TIMEOUT_SECONDS

    overall = RunnerResult(
        ok=False, package=package, mode=mode, output_dir=os.path.abspath(output_dir)
    )

    try:
        profile, overall.toolchain = detect_testing_profile()
    except (RunnerError, OSError, UnicodeDecodeError) as error:
        overall.failures.append(f"toolchain rejected: {error}")
        _write_manifest(overall)
        return overall

    build_deadline = time.monotonic() + build_timeout
    build_stdout = os.path.join(overall.output_dir, "build.stdout.log")
    build_stderr = os.path.join(overall.output_dir, "build.stderr.log")
    returncode, timed_out, elapsed = run_process(
        [swift, "build", "--build-tests"],
        cwd=package,
        timeout=build_timeout,
        stdout_path=build_stdout,
        stderr_path=build_stderr,
    )
    if timed_out or returncode != 0:
        overall.failures.append(
            f"swift build --build-tests failed (exit {returncode}, timed_out={timed_out}, "
            f"{elapsed:.1f}s); logs: {build_stdout} {build_stderr}"
        )
        _write_manifest(overall)
        return overall

    list_stdout = os.path.join(overall.output_dir, "list.stdout.log")
    list_stderr = os.path.join(overall.output_dir, "list.stderr.log")
    returncode, timed_out, elapsed = run_process(
        [swift, "test", "list", "--skip-build"],
        cwd=package,
        timeout=discovery_timeout,
        stdout_path=list_stdout,
        stderr_path=list_stderr,
    )
    if timed_out or returncode != 0:
        overall.failures.append(
            f"swift test list --skip-build failed (exit {returncode}, timed_out={timed_out}, "
            f"{elapsed:.1f}s); logs: {list_stdout} {list_stderr}"
        )
        _write_manifest(overall)
        return overall
    try:
        discovered = parse_list_output(_read_text(list_stdout, strict=True))
    except (RunnerError, UnicodeDecodeError) as error:
        overall.failures.append(f"discovery rejected: {error}; logs: {list_stdout} {list_stderr}")
        _write_manifest(overall)
        return overall

    overall.discovered_tests = len(discovered)
    overall.discovered_suites = len({suite_identity(test_id) for test_id in discovered})
    partitions = build_partitions(discovered, mode)
    try:
        validate_partitions(discovered, partitions)
    except RunnerError as error:
        overall.failures.append(f"partition validation failed: {error}")
        _write_manifest(overall)
        return overall

    host = None
    hosted_present = False
    try:
        partitions = order_partitions_for_execution(package, partitions)
        hosted_present = any(requires_appkit_host(package, part) for part in partitions)
    except (RunnerError, OSError, UnicodeDecodeError) as error:
        overall.failures.append(f"AppKit host setup rejected: {error}")
        _write_manifest(overall)
        return overall
    if hosted_present and guard is None:
        guard = make_prefs_guard()
    if not hosted_present:
        guard = None

    def finish_guard(label: str) -> list[str]:
        lines = guard_findings(guard, label)
        overall.failures.extend(lines)
        return lines

    if guard is not None:
        drift = guard_findings(guard, "before the first hosted launch", begin=True)
        if drift:
            overall.failures.extend(drift)
            _write_manifest(overall)
            return overall
    if hosted_present:
        try:
            host = prepare_appkit_host(swift, package, overall.output_dir, build_deadline, overall.host_setup, profile)
        except (RunnerError, OSError, UnicodeDecodeError) as error:
            if owned_cleanup_unverified:
                raise RunnerCleanupUnverified("host setup has unverified process cleanup") from error
            overall.failures.append(f"AppKit host setup rejected: {error}")
            finish_guard("host setup")
            _write_manifest(overall)
            return overall
        except RunnerCleanupUnverified:
            raise
        except BaseException:
            if owned_cleanup_unverified:
                raise
            # An interruption during setup or activation still checks the Preferences folder first.
            for line in finish_guard("interrupted during host setup"):
                print(f"swift-package-runner: FAIL: {line}", flush=True)
            _write_manifest(overall)
            raise
        if finish_guard("host activation"):
            _write_manifest(overall)
            return overall

    for index, partition in enumerate(partitions, 1):
        print(
            f"swift-package-runner: START {index}/{len(partitions)} {partition.name} "
            f"({len(partition.ids)} tests); logs: {overall.output_dir}",
            flush=True,
        )
        is_hosted = requires_appkit_host(package, partition)
        try:
            result = _execute_partition(
                swift, package, partition, partition_timeout, overall.output_dir, index,
                host=host if is_hosted else None, profile=profile,
            )
        except RunnerCleanupUnverified:
            raise
        except BaseException:
            if owned_cleanup_unverified:
                raise
            # An interruption still checks the Preferences folder, and a finding is recorded
            # before the interruption propagates.
            if guard is not None:
                for line in finish_guard(f"interrupted {partition.name}"):
                    print(f"swift-package-runner: FAIL: {line}", flush=True)
                _write_manifest(overall)
            raise
        if is_hosted and guard is not None:
            lines = guard_findings(guard, partition.name)
            result.failures.extend(lines)
            if lines:
                result.ok = False
        overall.partitions.append(result)
        print(
            f"swift-package-runner: END {index}/{len(partitions)} {partition.name}: "
            f"{'PASS' if result.ok else 'FAIL'} ({result.duration_seconds:.1f}s)",
            flush=True,
        )
    if guard is not None:
        # Ordinary partitions run after the hosted ones, so one last check covers the whole run.
        finish_guard("after the last partition")
    overall.ok = all(partition.ok for partition in overall.partitions) and not overall.failures
    _write_manifest(overall)
    return overall


def _write_manifest(result: RunnerResult) -> None:
    manifest = {
        "package": result.package,
        "mode": result.mode,
        "passed": result.ok,
        "discovered_tests": result.discovered_tests,
        "discovered_suites": result.discovered_suites,
        "failures": result.failures,
        "host_setup": result.host_setup,
        "toolchain": result.toolchain,
        "partitions": [
            {
                "name": partition.name,
                "filter": partition.filter_expression,
                "expected_tests": partition.expected_tests,
                "returncode": partition.returncode,
                "timed_out": partition.timed_out,
                "duration_seconds": round(partition.duration_seconds, 3),
                "passed": partition.ok,
                "suites": partition.suites,
                "skipped": partition.skipped,
                "failures": partition.failures,
                "stdout_log": partition.stdout_log,
                "stderr_log": partition.stderr_log,
                "events_log": partition.events_log,
                "backend": partition.backend,
                "legacy_probe_stdout": partition.legacy_probe_stdout,
                "legacy_probe_stderr": partition.legacy_probe_stderr,
                "legacy_probe_returncode": partition.legacy_probe_returncode,
                "legacy_probe_timed_out": partition.legacy_probe_timed_out,
            }
            for partition in result.partitions
        ],
    }
    path = os.path.join(result.output_dir, "manifest.json")
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(manifest, handle, indent=2)
        handle.write("\n")
    result.manifest_path = path


def _positive_finite_seconds(value: str) -> float:
    try:
        seconds = float(value)
    except ValueError:
        raise argparse.ArgumentTypeError(f"invalid number of seconds: {value!r}") from None
    if not math.isfinite(seconds) or seconds <= 0:
        raise argparse.ArgumentTypeError(f"must be a finite number greater than 0: {value!r}")
    return seconds


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="test-swift-package.py",
        description=(
            "Guarded Swift Testing runner: builds once, discovers every test id, runs "
            "per-suite partitions or one aggregate process, and fail-closed validates "
            "event streams, summaries, XCTest silence and exact identity coverage."
        ),
    )
    parser.add_argument("--package", default=".", help="Swift package directory (default: cwd)")
    parser.add_argument(
        "--mode",
        choices=("suites", "aggregate"),
        default="aggregate",
        help="suites: one fresh process per discovered suite; aggregate: one guarded process",
    )
    parser.add_argument("--swift", default="swift", help="swift executable (default: from PATH)")
    parser.add_argument(
        "--output-dir",
        default=None,
        help="directory for logs, event streams and manifest (default: a fresh temp dir)",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=None,
        help="per-partition timeout in seconds (default: 300 suites, 1200 aggregate)",
    )
    parser.add_argument(
        "--build-timeout",
        type=_positive_finite_seconds,
        default=BUILD_TIMEOUT_SECONDS,
        help=(
            "timeout in seconds for swift build --build-tests and AppKit host setup "
            f"(default: {BUILD_TIMEOUT_SECONDS:g})"
        ),
    )
    args = parser.parse_args(argv)

    try:
        result = run_package(
            package=args.package,
            mode=args.mode,
            swift=args.swift,
            output_dir=args.output_dir,
            partition_timeout=args.timeout,
            build_timeout=args.build_timeout,
        )
    except (RunnerError, RunnerCleanupUnverified) as error:
        print(f"swift-package-runner: FAIL: {error}", file=sys.stderr)
        return 1

    for failure in result.failures:
        print(f"swift-package-runner: FAIL: {failure}")
    label = "suite" if result.mode == "suites" else "aggregate"
    total = len(result.partitions)
    for index, partition in enumerate(result.partitions, 1):
        status = "PASS" if partition.ok else "FAIL"
        detail = f"{partition.expected_tests} test" + ("s" if partition.expected_tests != 1 else "")
        if partition.suites is not None:
            detail += f" in {partition.suites} suite" + ("s" if partition.suites != 1 else "")
        extra = ""
        if not partition.ok:
            extra = f" — {partition.failures[0]}" if partition.failures else " — no evidence"
        print(
            f"{label} {index}/{total} {partition.name}: {status} {detail} "
            f"({partition.duration_seconds:.1f}s){extra}"
        )
    passed = sum(1 for partition in result.partitions if partition.ok)
    tests_run = sum(p.expected_tests for p in result.partitions if p.ok)
    tests_total = sum(p.expected_tests for p in result.partitions)
    outcome = "PASS" if result.ok else "FAIL"
    print(
        f"swift-package-runner: {outcome} mode={result.mode} package={result.package} "
        f"partitions={passed}/{total} tests={tests_run}/{tests_total}"
    )
    if not result.ok:
        print(f"swift-package-runner: logs: {result.output_dir}")
    return 0 if result.ok else 1


if __name__ == "__main__":
    sys.exit(main())
