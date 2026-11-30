#!/usr/bin/env python3
"""Read-only guard that detects Harflow preference files written to the real Preferences folder.

cfprefsd ignores HOME and CFFIXED_USER_HOME, so a launched app or test host that writes
``UserDefaults`` lands in the real ``~/Library/Preferences`` whatever the harness sets. This guard
cannot prevent that. It records the matching property lists before a launch and, after the launched
process tree has been reaped, fails on any new, changed or removed entry.

Hard rules:
  * It only lists and reads. It never writes, deletes or restores anything under
    ``~/Library/Preferences`` and never talks to cfprefsd.
  * The real home comes from the password database (``pwd.getpwuid(os.getuid())``), never from
    ``$HOME`` or ``~``, so a scratch HOME cannot redirect it.
  * Every unreadable directory or file, and every unstable observation, is a failure.

Scope: ``*.plist`` files in ``<home>/Library/Preferences`` and its ``ByHost`` folder whose name
contains ``harflow`` (case-insensitive). With ``leak_classes`` the earlier test leak classes are
also watched for NEW files only: a bare UUID name, and names starting ``Hf``, ``TaskChromeFixture-``
or ``LoadingHandoffHostedTests-``.

Timing: after the process tree is reaped, ``check`` waits ``min_wait`` seconds, then observes for
``window`` seconds in ``step`` steps. Every difference seen at any read is recorded, and the last
two reads must agree. Bounded observation is detection evidence, not proof that nothing is written
later; the post-check snapshot is persisted so the next ``snapshot`` fails on a late write
("late write by a previous run"). To accept such a drift after reviewing it, delete the named
``post.json`` by hand; no command does it for you.

Production policy. Within a run (``check``), any change to ``dev.harflow.mac*`` (including ByHost) fails
exactly like a test identity and is reported as an unattributed concurrent change; there is no notice
tier. A guarded run therefore fails if the shipped app writes its preferences while it is running. Only
the cross-run comparison in ``snapshot`` skips the shipped identity's own files (``dev.harflow.mac.plist``
and its ByHost copies), because the owner legitimately uses the shipped app between runs. It never skips
``dev.harflow.mac.check`` or any test identity.

State is kept per configuration under ``<state>/strict`` and ``<state>/leak``, so callers that use
different configurations never share or overwrite each other's snapshots. A stored snapshot that does not
match the current root or configuration is a guard error.

Standard-library Python 3.9+ only.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import pwd
import re
import stat
import sys
import tempfile
import time
from typing import Callable

__all__ = ["PrefsGuard", "PrefsGuardError", "default_state_dir", "diff_states", "real_home", "run_selftest"]

MIN_WAIT_SECONDS = 2.0
WINDOW_SECONDS = 5.0
STEP_SECONDS = 0.5
PRODUCTION_PREFIX = "dev.harflow.mac"
_UUID_NAME = re.compile(r"^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\.plist$")
_LEAK_PREFIXES = ("Hf", "TaskChromeFixture-", "LoadingHandoffHostedTests-")
STRICT, LEAK = "strict", "leak"


class PrefsGuardError(Exception):
    """The guard could not establish a trustworthy observation; callers must fail."""


def real_home() -> Path:
    """The real home directory from the password database, independent of $HOME."""
    return Path(pwd.getpwuid(os.getuid()).pw_dir)


def default_root() -> Path:
    return real_home() / "Library" / "Preferences"


def default_state_dir() -> Path:
    """A stable per-user location outside Preferences for the persisted snapshots."""
    override = os.environ.get("HARFLOW_PREFS_GUARD_STATE")
    if override:
        return Path(override)
    return real_home() / "Library" / "Caches" / "dev.harflow.prefs-guard"


def classify(name: str, leak_classes: bool) -> str | None:
    """Return STRICT, LEAK or None for a file name."""
    if not name.endswith(".plist"):
        return None
    if "harflow" in name.lower():
        return STRICT
    if leak_classes and (_UUID_NAME.match(name) or name.startswith(_LEAK_PREFIXES)):
        return LEAK
    return None


def _read_file(path: Path) -> dict | None:
    """Stat and hash one file; ``None`` if it vanished between the listing and the read."""
    try:
        with path.open("rb") as handle:
            info = os.fstat(handle.fileno())
            if not stat.S_ISREG(info.st_mode):
                raise PrefsGuardError(f"not a regular file: {path}")
            digest = hashlib.sha256()
            for block in iter(lambda: handle.read(1 << 20), b""):
                digest.update(block)
    except FileNotFoundError:
        return None
    except PrefsGuardError:
        raise
    except OSError as error:
        raise PrefsGuardError(f"cannot read {path}: {error}") from error
    return {"size": info.st_size, "mtime_ns": info.st_mtime_ns, "sha256": digest.hexdigest()}


def read_state(root: Path, leak_classes: bool = False) -> dict[str, dict]:
    """Read every watched file under ``root`` and ``root/ByHost``. Fails closed on any error."""
    state: dict[str, dict] = {}
    for directory, prefix, required in ((root, "", True), (root / "ByHost", "ByHost/", False)):
        try:
            names = sorted(os.listdir(directory))
        except FileNotFoundError:
            if required:
                raise PrefsGuardError(f"preferences directory does not exist: {directory}") from None
            continue
        except OSError as error:
            raise PrefsGuardError(f"cannot list {directory}: {error}") from error
        for name in names:
            kind = classify(name, leak_classes)
            if kind is None:
                continue
            entry = _read_file(directory / name)
            if entry is not None:
                entry["kind"] = kind
                state[prefix + name] = entry
    return state


_SHIPPED_ROOT = "dev.harflow.mac.plist"
_SHIPPED_BYHOST = re.compile(r"^ByHost/dev\.harflow\.mac\.[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.plist$")


def _is_owner_state(key: str) -> bool:
    """Any ``dev.harflow.mac*`` file: the shipped identity, ``.check`` and their ByHost copies."""
    return key.rsplit("/", 1)[-1].lower().startswith(PRODUCTION_PREFIX)


def is_shipped_state(key: str) -> bool:
    """Exactly the shipped identity's files: ``dev.harflow.mac.plist`` at the Preferences root and
    ``ByHost/dev.harflow.mac.<UUID>.plist`` under ByHost. Anything else, including a top-level
    ``dev.harflow.mac.<UUID>.plist`` or ``dev.harflow.mac.check``, is not shipped state."""
    return key.lower() == _SHIPPED_ROOT or _SHIPPED_BYHOST.match(key.lower().replace("byhost/", "ByHost/", 1)) is not None


def _label(key: str, text: str) -> str:
    if is_shipped_state(key):
        return f"{text} [unattributed concurrent change to the shipped app's preferences]"
    if _is_owner_state(key):
        return f"{text} [unattributed concurrent change]"
    return text


def diff_states(before: dict[str, dict], after: dict[str, dict]) -> list[str]:
    """Every new, changed or removed entry. Leak-class entries report only when new."""
    findings = []
    for key in sorted(set(before) | set(after)):
        old, new = before.get(key), after.get(key)
        if old is None and new is not None:
            findings.append(_label(key, f"new: {key} ({new['size']} bytes)"))
        elif old is not None and new is None and old.get("kind") == STRICT:
            findings.append(_label(key, f"removed: {key}"))
        elif old is not None and new is not None and old.get("kind") == STRICT:
            if any(old[field] != new[field] for field in ("size", "mtime_ns", "sha256")):
                findings.append(_label(key, f"changed: {key} ({old['size']} -> {new['size']} bytes)"))
    return findings


def _comparable(state: dict[str, dict]) -> dict[str, tuple]:
    return {key: (e["size"], e["mtime_ns"], e["sha256"], e.get("kind")) for key, e in state.items()}


class PrefsGuard:
    """Snapshot before a launch, observe after the process tree is reaped."""

    def __init__(self, root: Path | None = None, state_dir: Path | None = None, *, leak_classes: bool = False,
                 min_wait: float = MIN_WAIT_SECONDS, window: float = WINDOW_SECONDS, step: float = STEP_SECONDS,
                 sleep: Callable[[float], None] = time.sleep) -> None:
        self.root = Path(root) if root is not None else default_root()
        base = Path(state_dir) if state_dir is not None else default_state_dir()
        self.state_dir = base / ("leak" if leak_classes else "strict")
        self.leak_classes = leak_classes
        self.min_wait, self.window, self.step, self.sleep = min_wait, window, step, sleep

    @property
    def baseline_path(self) -> Path:
        return self.state_dir / "baseline.json"

    @property
    def post_path(self) -> Path:
        return self.state_dir / "post.json"

    def read(self) -> dict[str, dict]:
        return read_state(self.root, self.leak_classes)

    def _write(self, path: Path, state: dict[str, dict]) -> None:
        document = {"version": 1, "root": str(self.root), "leak_classes": self.leak_classes, "entries": state}
        try:
            self.state_dir.mkdir(parents=True, exist_ok=True)
            temporary = path.with_suffix(".tmp")
            temporary.write_text(json.dumps(document, indent=1, sort_keys=True) + "\n", encoding="utf-8")
            os.replace(temporary, path)
        except OSError as error:
            raise PrefsGuardError(f"cannot write guard state {path}: {error}") from error

    def _load(self, path: Path) -> dict[str, dict] | None:
        try:
            document = json.loads(path.read_text(encoding="utf-8"))
        except FileNotFoundError:
            return None
        except (OSError, ValueError) as error:
            raise PrefsGuardError(f"cannot read guard state {path}: {error}") from error
        if (not isinstance(document, dict) or document.get("version") != 1
                or not isinstance(document.get("entries"), dict)):
            raise PrefsGuardError(f"unrecognized guard state {path}")
        if document.get("root") != str(self.root) or document.get("leak_classes") != self.leak_classes:
            raise PrefsGuardError(
                f"guard state {path} was recorded for root {document.get('root')} with "
                f"leak_classes={document.get('leak_classes')}, not for {self.root} with leak_classes={self.leak_classes}")
        return document["entries"]

    def snapshot(self) -> list[str]:
        """Record the baseline before a launch; returns drift findings from the previous run.

        Drift is a difference between the previous run's persisted post-check snapshot and now.
        The baseline is written either way; the previous post-check file is left in place, so the
        drift keeps failing until it is reviewed and the file removed by hand.
        """
        current = self.read()
        findings = []
        previous = self._load(self.post_path)
        if previous is not None:
            # The owner legitimately uses the shipped app between runs, so only its own files are skipped here.
            kept_previous = {key: value for key, value in previous.items() if not is_shipped_state(key)}
            kept_current = {key: value for key, value in current.items() if not is_shipped_state(key)}
            findings = [f"late write by a previous run: {line}" for line in diff_states(kept_previous, kept_current)]
            if findings:
                findings.append(f"after reviewing, remove {self.post_path} to accept the current state")
        self._write(self.baseline_path, current)
        return findings

    def check(self) -> list[str]:
        """Wait, observe, compare with the baseline, persist the post-check snapshot.

        Returns every finding (empty means no change). The post-check state also becomes the next
        baseline, so chained launches in one run do not report an earlier finding twice.
        """
        baseline = self._load(self.baseline_path)
        if baseline is None:
            raise PrefsGuardError(f"no baseline snapshot in {self.state_dir}; run snapshot before the launch")
        self.sleep(self.min_wait)
        reads = max(2, int(round(self.window / self.step)) + 1)
        seen: set[str] = set()
        last = previous = None
        for index in range(reads):
            if index:
                self.sleep(self.step)
            previous, last = last, self.read()
            seen.update(diff_states(baseline, last))
        findings = sorted(seen)
        if _comparable(previous) != _comparable(last):
            findings.append("unstable: the final two reads disagree, so the preferences were still changing")
        self._write(self.post_path, last)
        self._write(self.baseline_path, last)
        return findings


# MARK: - Selftest

def run_selftest() -> list[str]:
    """Exercise the guard on a temporary directory only. Returns the failed expectations."""
    failures: list[str] = []

    def expect(condition: bool, text: str) -> None:
        if not condition:
            failures.append(text)

    with tempfile.TemporaryDirectory(prefix="harflow-prefs-guard-selftest-") as scratch:
        base = Path(scratch)

        def fresh(name: str, *, sleep: Callable[[float], None] = lambda _: None) -> tuple[Path, PrefsGuard]:
            root = base / name / "Preferences"
            (root / "ByHost").mkdir(parents=True)
            (root / "unrelated.plist").write_bytes(b"x")
            guard = PrefsGuard(root, base / name / "state", min_wait=0.0, window=1.0, step=0.5, sleep=sleep)
            return root, guard

        root, guard = fresh("none")
        expect(guard.snapshot() == [], "snapshot of a clean directory reports nothing")
        expect(guard.check() == [], "no change passes")

        root, guard = fresh("new")
        guard.snapshot()
        (root / "dev.harflow.m12fixture.abc.plist").write_bytes(b"new")
        expect(any(f.startswith("new:") for f in guard.check()), "a new file fails")

        root, guard = fresh("changed")
        (root / "dev.harflow.m12fixture.abc.plist").write_bytes(b"one")
        guard.snapshot()
        (root / "dev.harflow.m12fixture.abc.plist").write_bytes(b"two!")
        expect(any(f.startswith("changed:") for f in guard.check()), "a changed file fails")

        root, guard = fresh("removed")
        (root / "dev.harflow.m12fixture.abc.plist").write_bytes(b"one")
        guard.snapshot()
        (root / "dev.harflow.m12fixture.abc.plist").unlink()
        expect(any(f.startswith("removed:") for f in guard.check()), "a removed file fails")

        root, guard = fresh("production")
        shipped = root / "ByHost" / "dev.harflow.mac.123e4567-e89b-12d3-a456-426614174000.plist"
        shipped.write_bytes(b"one")
        guard.snapshot()
        shipped.write_bytes(b"two!")
        found = guard.check()
        expect(len(found) == 1 and "shipped app" in found[0], "a ByHost production change fails within a run, unattributed")
        shipped.write_bytes(b"three!!")
        expect(guard.snapshot() == [], "a shipped-app change between runs is not drift")
        (root / "dev.harflow.mac.check.plist").write_bytes(b"x")
        guard.check()
        (root / "dev.harflow.mac.check.plist").write_bytes(b"xy")
        expect(any("late write" in f and "dev.harflow.mac.check" in f and "shipped app" not in f for f in guard.snapshot()),
               "a Check identity change between runs is still drift")

        root, guard = fresh("unreadable")
        (root / "dev.harflow.x.plist").write_bytes(b"one")
        (root / "dev.harflow.x.plist").chmod(0)
        try:
            guard.snapshot()
            expect(False, "an unreadable file fails closed")
        except PrefsGuardError:
            pass
        finally:
            (root / "dev.harflow.x.plist").chmod(0o600)

        calls = {"count": 0}
        holder: dict[str, Path] = {}

        def appear_late(_: float) -> None:
            calls["count"] += 1
            if calls["count"] == 4:  # min-wait sleep, then two matching reads, then this step
                holder["root"].joinpath("dev.harflow.late.plist").write_bytes(b"late")

        root, guard = fresh("late", sleep=appear_late)
        holder["root"] = root
        guard.window, guard.step = 2.0, 0.5
        guard.snapshot()
        expect(any(f.startswith("new:") for f in guard.check()), "a file appearing after two matching reads is caught")

        root, guard = fresh("drift")
        guard.snapshot()
        guard.check()
        (root / "dev.harflow.after.plist").write_bytes(b"after")
        expect(any("late write by a previous run" in f for f in guard.snapshot()),
               "drift after the previous post-check fails at the next snapshot")

        previous_home = os.environ.get("HOME")
        os.environ["HOME"] = str(base / "scratch-home")
        try:
            expect(real_home() == Path(pwd.getpwuid(os.getuid()).pw_dir), "the real home ignores $HOME")
        finally:
            if previous_home is None:
                del os.environ["HOME"]
            else:
                os.environ["HOME"] = previous_home
    return failures


# MARK: - Command line

def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Read-only Harflow preferences guard.")
    parser.add_argument("command", choices=("snapshot", "check", "selftest"))
    parser.add_argument("--state", type=Path, default=None, help="directory for the persisted snapshots")
    parser.add_argument("--dir", type=Path, default=None, help="Preferences directory (default: the real one, read-only)")
    parser.add_argument("--leak-classes", action="store_true", help="also fail on new files of the earlier leak classes")
    parser.add_argument("--min-wait", type=float, default=MIN_WAIT_SECONDS)
    parser.add_argument("--window", type=float, default=WINDOW_SECONDS)
    parser.add_argument("--step", type=float, default=STEP_SECONDS)
    args = parser.parse_args(argv)
    if args.command == "selftest":
        failures = run_selftest()
        for failure in failures:
            print(f"prefs-guard selftest FAIL: {failure}", file=sys.stderr)
        print("prefs-guard selftest " + ("FAIL" if failures else "PASS"))
        return 1 if failures else 0
    guard = PrefsGuard(args.dir, args.state, leak_classes=args.leak_classes,
                       min_wait=args.min_wait, window=args.window, step=args.step)
    try:
        findings = guard.snapshot() if args.command == "snapshot" else guard.check()
    except PrefsGuardError as error:
        print(f"prefs-guard: ERROR: {error}", file=sys.stderr)
        return 2
    for finding in findings:
        print(f"prefs-guard: FAIL: {finding}", file=sys.stderr)
    if findings:
        return 1
    print(f"prefs-guard: {args.command} ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
