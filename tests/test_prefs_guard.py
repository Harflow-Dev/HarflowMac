"""The preferences guard is read-only and fails closed; it runs against temporary directories only."""
from __future__ import annotations

import importlib.util
import os
from pathlib import Path
import pwd
import subprocess
import sys

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "prefs_guard.py"
SPEC = importlib.util.spec_from_file_location("prefs_guard", SCRIPT)
guard_module = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = guard_module
SPEC.loader.exec_module(guard_module)


def make(tmp_path: Path, sleep=lambda _: None, **kwargs):
    root = tmp_path / "Preferences"
    (root / "ByHost").mkdir(parents=True)
    guard = guard_module.PrefsGuard(root, tmp_path / "state", min_wait=0.0, window=1.0, step=0.5, sleep=sleep, **kwargs)
    return root, guard


def test_selftest_passes() -> None:
    assert guard_module.run_selftest() == []


def test_no_change_passes_and_persists_post_snapshot(tmp_path: Path) -> None:
    root, guard = make(tmp_path)
    (root / "dev.harflow.a.plist").write_bytes(b"1")
    assert guard.snapshot() == []
    assert guard.check() == []
    assert guard.post_path.is_file()


@pytest.mark.parametrize("mutation, expected", [
    (lambda root: (root / "dev.harflow.b.plist").write_bytes(b"x"), "new: dev.harflow.b.plist"),
    (lambda root: (root / "dev.harflow.a.plist").write_bytes(b"22"), "changed: dev.harflow.a.plist"),
    (lambda root: (root / "dev.harflow.a.plist").unlink(), "removed: dev.harflow.a.plist"),
    (lambda root: (root / "ByHost" / "dev.harflow.c.plist").write_bytes(b"x"), "new: ByHost/dev.harflow.c.plist"),
])
def test_any_new_changed_or_removed_entry_fails(tmp_path: Path, mutation, expected: str) -> None:
    root, guard = make(tmp_path)
    (root / "dev.harflow.a.plist").write_bytes(b"1")
    guard.snapshot()
    mutation(root)
    assert any(line.startswith(expected) for line in guard.check())


def test_production_identity_changes_fail_like_any_other(tmp_path: Path) -> None:
    root, guard = make(tmp_path)
    (root / "dev.harflow.mac.plist").write_bytes(b"1")
    (root / "ByHost" / "dev.harflow.mac.123e4567-e89b-12d3-a456-426614174000.plist").write_bytes(b"1")
    (root / "dev.harflow.mac.check.plist").write_bytes(b"1")
    guard.snapshot()
    (root / "dev.harflow.mac.plist").write_bytes(b"22")
    (root / "ByHost" / "dev.harflow.mac.123e4567-e89b-12d3-a456-426614174000.plist").write_bytes(b"22")
    (root / "dev.harflow.mac.check.plist").write_bytes(b"22")
    findings = guard.check()
    assert len(findings) == 3
    assert all("unattributed concurrent change" in line for line in findings)
    assert sum("shipped app" in line for line in findings) == 2


def test_unrelated_files_are_ignored(tmp_path: Path) -> None:
    root, guard = make(tmp_path)
    guard.snapshot()
    (root / "com.apple.finder.plist").write_bytes(b"x")
    (root / "dev.harflow.tmp.plist.XyZ123").write_bytes(b"x")
    assert guard.check() == []


def test_unreadable_file_and_missing_directory_fail_closed(tmp_path: Path) -> None:
    root, guard = make(tmp_path)
    secret = root / "dev.harflow.a.plist"
    secret.write_bytes(b"1")
    secret.chmod(0)
    try:
        with pytest.raises(guard_module.PrefsGuardError):
            guard.snapshot()
    finally:
        secret.chmod(0o600)
    missing = guard_module.PrefsGuard(tmp_path / "absent", tmp_path / "state2")
    with pytest.raises(guard_module.PrefsGuardError):
        missing.snapshot()


def test_check_without_a_baseline_fails_closed(tmp_path: Path) -> None:
    _, guard = make(tmp_path)
    with pytest.raises(guard_module.PrefsGuardError, match="no baseline"):
        guard.check()


def test_a_file_appearing_after_two_matching_reads_is_caught(tmp_path: Path) -> None:
    calls = []
    holder = {}

    def sleep(_: float) -> None:
        calls.append(1)
        if len(calls) == 4:  # min wait, then reads 0-2 matched, then the fourth read follows this sleep
            (holder["root"] / "dev.harflow.late.plist").write_bytes(b"late")

    root, guard = make(tmp_path, sleep=sleep)
    holder["root"] = root
    guard.window = 2.0
    guard.snapshot()
    findings = guard.check()
    assert any(line.startswith("new: dev.harflow.late.plist") for line in findings)


def test_a_transient_file_is_recorded_even_though_the_final_reads_agree(tmp_path: Path) -> None:
    calls = []
    holder = {}

    def sleep(_: float) -> None:
        calls.append(1)
        target = holder["root"] / "dev.harflow.blip.plist"
        if len(calls) == 2:
            target.write_bytes(b"x")
        elif len(calls) == 3:
            target.unlink()

    root, guard = make(tmp_path, sleep=sleep)
    holder["root"] = root
    guard.window = 2.0
    guard.snapshot()
    findings = guard.check()
    assert any("dev.harflow.blip.plist" in line for line in findings)
    assert not any(line.startswith("unstable") for line in findings)


def test_final_reads_that_disagree_fail_as_unstable(tmp_path: Path) -> None:
    calls = []
    holder = {}

    def sleep(_: float) -> None:
        calls.append(1)
        if len(calls) >= 3:
            (holder["root"] / "dev.harflow.moving.plist").write_bytes(b"x" * len(calls))

    root, guard = make(tmp_path, sleep=sleep)
    holder["root"] = root
    guard.window = 1.5
    guard.snapshot()
    assert any(line.startswith("unstable") for line in guard.check())


def test_drift_after_the_previous_post_check_fails_the_next_snapshot(tmp_path: Path) -> None:
    root, guard = make(tmp_path)
    guard.snapshot()
    assert guard.check() == []
    (root / "dev.harflow.later.plist").write_bytes(b"x")
    findings = guard.snapshot()
    assert any("late write by a previous run: new: dev.harflow.later.plist" in line for line in findings)
    # It keeps failing until the post-check file is reviewed and removed by hand.
    assert guard.snapshot()
    guard.post_path.unlink()
    assert guard.snapshot() == []


def test_leak_classes_report_only_new_files(tmp_path: Path) -> None:
    root, guard = make(tmp_path, leak_classes=True)
    (root / "HfRepositoryTests.plist").write_bytes(b"1")
    guard.snapshot()
    (root / "HfRepositoryTests.plist").write_bytes(b"22")
    (root / "123e4567-e89b-12d3-a456-426614174000.plist").write_bytes(b"x")
    (root / "TaskChromeFixture-abc.plist").write_bytes(b"x")
    (root / "LoadingHandoffHostedTests-abc.plist").write_bytes(b"x")
    (root / "Hf2.plist").write_bytes(b"x")
    findings = guard.check()
    assert len(findings) == 4
    assert not any("changed" in line for line in findings)


def test_leak_classes_are_ignored_by_default(tmp_path: Path) -> None:
    root, guard = make(tmp_path)
    guard.snapshot()
    (root / "TaskChromeFixture-abc.plist").write_bytes(b"x")
    assert guard.check() == []


def test_real_home_ignores_the_home_variable(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    monkeypatch.setenv("HOME", str(tmp_path))
    assert guard_module.real_home() == Path(pwd.getpwuid(os.getuid()).pw_dir)
    assert guard_module.real_home() != tmp_path


def test_the_guard_never_writes_next_to_the_scanned_directory(tmp_path: Path) -> None:
    root, guard = make(tmp_path)
    (root / "dev.harflow.a.plist").write_bytes(b"1")
    before = sorted(path.name for path in root.rglob("*"))
    guard.snapshot()
    guard.check()
    assert sorted(path.name for path in root.rglob("*")) == before


def test_cli_exit_codes_with_a_temporary_directory(tmp_path: Path) -> None:
    root = tmp_path / "Preferences"
    root.mkdir()
    state = tmp_path / "state"
    base = [sys.executable, str(SCRIPT), "--dir", str(root), "--state", str(state), "--min-wait", "0", "--window", "0.5",
            "--step", "0.5"]
    assert subprocess.run([*base[:2], "snapshot", *base[2:]], capture_output=True).returncode == 0
    assert subprocess.run([*base[:2], "check", *base[2:]], capture_output=True).returncode == 0
    (root / "dev.harflow.x.plist").write_bytes(b"x")
    result = subprocess.run([*base[:2], "check", *base[2:]], capture_output=True, text=True)
    assert result.returncode == 1
    assert "dev.harflow.x.plist" in result.stderr
    absent = [sys.executable, str(SCRIPT), "snapshot", "--dir", str(tmp_path / "absent"), "--state", str(state)]
    assert subprocess.run(absent, capture_output=True).returncode == 2
    assert subprocess.run([sys.executable, str(SCRIPT), "selftest"], capture_output=True).returncode == 0


# MARK: - Per-configuration state and the cross-run production policy

def test_strict_and_leak_configurations_keep_separate_state(tmp_path: Path) -> None:
    root = tmp_path / "Preferences"
    (root / "ByHost").mkdir(parents=True)
    state = tmp_path / "state"
    make_guard = lambda leak: guard_module.PrefsGuard(root, state, leak_classes=leak, min_wait=0.0, window=0.5, step=0.5,
                                                      sleep=lambda _: None)
    strict, leak = make_guard(False), make_guard(True)
    strict.snapshot()
    strict.check()
    leak.snapshot()
    leak.check()
    (root / "dev.harflow.late.plist").write_bytes(b"late")
    # Each configuration still compares against its own previous post-check, whatever ran in between.
    assert any("late write by a previous run" in line for line in make_guard(False).snapshot())
    assert any("late write by a previous run" in line for line in make_guard(True).snapshot())
    assert strict.post_path != leak.post_path


def test_a_stored_snapshot_for_another_configuration_is_a_guard_error(tmp_path: Path) -> None:
    import json
    root, guard = make(tmp_path)
    guard.snapshot()
    guard.check()
    document = json.loads(guard.post_path.read_text())
    document["leak_classes"] = True
    guard.post_path.write_text(json.dumps(document))
    with pytest.raises(guard_module.PrefsGuardError, match="not for"):
        guard.snapshot()
    document["leak_classes"] = False
    document["root"] = "/elsewhere"
    guard.post_path.write_text(json.dumps(document))
    with pytest.raises(guard_module.PrefsGuardError, match="not for"):
        guard.snapshot()


def test_the_shipped_app_between_runs_is_not_drift_but_check_and_fixtures_are(tmp_path: Path) -> None:
    root, guard = make(tmp_path)
    shipped = root / "dev.harflow.mac.plist"
    byhost = root / "ByHost" / "dev.harflow.mac.123e4567-e89b-12d3-a456-426614174000.plist"
    shipped.write_bytes(b"1")
    byhost.write_bytes(b"1")
    guard.snapshot()
    guard.check()
    shipped.write_bytes(b"22")
    byhost.write_bytes(b"22")
    assert guard.snapshot() == []
    guard.check()
    (root / "dev.harflow.mac.check.plist").write_bytes(b"x")
    assert any("dev.harflow.mac.check.plist" in line for line in guard.snapshot())


def test_the_shipped_app_writing_during_a_run_fails_with_a_shipped_label(tmp_path: Path) -> None:
    root, guard = make(tmp_path)
    (root / "dev.harflow.mac.plist").write_bytes(b"1")
    (root / "dev.harflow.mac.check.plist").write_bytes(b"1")
    guard.snapshot()
    (root / "dev.harflow.mac.plist").write_bytes(b"22")
    (root / "dev.harflow.mac.check.plist").write_bytes(b"22")
    findings = guard.check()
    shipped = [line for line in findings if "dev.harflow.mac.plist" in line]
    check = [line for line in findings if "dev.harflow.mac.check.plist" in line]
    assert shipped and "shipped app" in shipped[0]
    assert check and "shipped app" not in check[0] and "unattributed concurrent change" in check[0]


def test_only_the_exact_shipped_paths_are_exempt_from_cross_run_drift(tmp_path: Path) -> None:
    uuid_name = "dev.harflow.mac.123e4567-e89b-12d3-a456-426614174000.plist"
    assert guard_module.is_shipped_state("dev.harflow.mac.plist")
    assert guard_module.is_shipped_state("ByHost/" + uuid_name)
    assert not guard_module.is_shipped_state(uuid_name)
    assert not guard_module.is_shipped_state("ByHost/dev.harflow.mac.plist")
    assert not guard_module.is_shipped_state("dev.harflow.mac.check.plist")
    assert not guard_module.is_shipped_state("ByHost/dev.harflow.mac.check.123e4567-e89b-12d3-a456-426614174000.plist")
    root, guard = make(tmp_path)
    guard.snapshot()
    guard.check()
    (root / uuid_name).write_bytes(b"identity")
    assert any("late write by a previous run" in line and uuid_name in line for line in guard.snapshot())
