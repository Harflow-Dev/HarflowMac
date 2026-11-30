"""Tests for the disposable GitHub runner's exact Swift macro trust policy."""

import importlib.util
import json
import os
from pathlib import Path
import subprocess
from unittest import mock

import pytest


ROOT = Path(__file__).parents[2]
SPEC = importlib.util.spec_from_file_location(
    "trust_swift_macros", ROOT / "scripts/ci/trust_swift_macros.py"
)
trust = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(trust)


def lockfile():
    return {
        "pins": [
            {
                "identity": identity,
                "kind": "remoteSourceControl",
                "location": location,
                "state": {"revision": revision, "version": version},
            }
            for identity, (location, version, revision, _) in trust.PINS.items()
        ],
        "version": 3,
    }


def runner_environment(home, **changes):
    result = {
        "GITHUB_ACTIONS": "true",
        "RUNNER_ENVIRONMENT": "github-hosted",
        "RUNNER_OS": "macOS",
        "HOME": str(home),
    }
    result.update(changes)
    return result


def test_real_repository_has_only_the_reviewed_macro_pins():
    assert trust.validate_repository(ROOT) is None
    for relative in trust.LOCKFILES:
        document = json.loads((ROOT / relative).read_text(encoding="utf-8"))
        trust.validate_lockfile(document)


def test_lockfile_accepts_unrelated_pins_but_requires_exact_macro_pins():
    document = lockfile()
    document["pins"].append({"identity": "unrelated", "kind": "registry"})
    assert trust.validate_lockfile(document) is None


@pytest.mark.parametrize("field,value", [
    ("identity", "Dummyable"),
    ("location", "https://example.com/fork.git"),
    ("kind", "registry"),
    ("version", "9.9.9"),
    ("revision", "0" * 40),
])
def test_lockfile_rejects_macro_pin_identity_drift(field, value):
    document = lockfile()
    pin = document["pins"][0]
    if field in ("version", "revision"):
        pin["state"][field] = value
    else:
        pin[field] = value
    with pytest.raises(trust.TrustError):
        trust.validate_lockfile(document)


@pytest.mark.parametrize("mutate", [
    lambda document: document["pins"].pop(0),
    lambda document: document["pins"].append(dict(document["pins"][0])),
])
def test_lockfile_rejects_missing_or_duplicate_macro_identity(mutate):
    document = lockfile()
    mutate(document)
    with pytest.raises(trust.TrustError):
        trust.validate_lockfile(document)


@pytest.mark.parametrize("document", [
    None,
    [],
    {"version": True, "pins": []},
    {"version": 2, "pins": []},
    {"version": 3, "pins": {}},
    {"version": 3, "pins": [None]},
    {"version": 3, "pins": [{"identity": 4}]},
])
def test_lockfile_rejects_malformed_shapes(document):
    with pytest.raises(trust.TrustError):
        trust.validate_lockfile(document)


def test_json_reader_rejects_duplicate_keys_and_malformed_json(tmp_path):
    path = tmp_path / "Package.resolved"
    for raw in ('{"version":3,"version":3}', '{"version":'):
        path.write_text(raw, encoding="utf-8")
        with pytest.raises(trust.TrustError):
            trust.read_json(path)


def test_approval_set_is_exact_three_entries_and_order_independent():
    approvals = trust.expected_approvals()
    assert len(approvals) == 3
    assert trust.validate_approvals(approvals) is None
    assert trust.validate_approvals(list(reversed(approvals))) is None


@pytest.mark.parametrize("document", [
    [],
    [None],
])
def test_approvals_reject_missing_or_malformed_entries(document):
    with pytest.raises(trust.TrustError):
        trust.validate_approvals(document)


@pytest.mark.parametrize("mutation", [
    lambda approvals: approvals.pop(),
    lambda approvals: approvals.__setitem__(0, approvals[1]),
    lambda approvals: approvals[0].update(fingerprint="0" * 40),
    lambda approvals: approvals[0].update(packageIdentity="fork"),
    lambda approvals: approvals[0].update(targetName="OtherMacro"),
    lambda approvals: approvals[0].update(extra=True),
    lambda approvals: approvals.append({"fingerprint": "extra", "packageIdentity": "extra", "targetName": "Extra"}),
])
def test_approvals_reject_missing_duplicate_conflicting_or_extra_trust(mutation):
    approvals = trust.expected_approvals()
    mutation(approvals)
    with pytest.raises(trust.TrustError):
        trust.validate_approvals(approvals)


def test_repository_check_rejects_lockfile_inventory_drift(tmp_path):
    with mock.patch.object(trust.subprocess, "run", return_value=subprocess.CompletedProcess(
            ["git"], 0, b"macos/other/Package.resolved\0", b"")):
        with pytest.raises(trust.TrustError, match="inventory"):
            trust.validate_repository(tmp_path)


def test_runner_home_accepts_only_current_home_on_github_hosted_macos(tmp_path):
    account_home = tmp_path / "account"
    account_home.mkdir()
    fake_account = mock.Mock(pw_dir=str(account_home))
    with mock.patch.object(trust.pwd, "getpwuid", return_value=fake_account):
        assert trust.runner_home(runner_environment(account_home)) == account_home.resolve()


@pytest.mark.parametrize("changes", [
    {"GITHUB_ACTIONS": "false"},
    {"RUNNER_ENVIRONMENT": "self-hosted"},
    {"RUNNER_OS": "Linux"},
])
def test_runner_home_refuses_local_or_self_hosted_before_home_lookup(tmp_path, changes):
    with mock.patch.object(trust.pwd, "getpwuid") as getpwuid:
        with pytest.raises(trust.TrustError):
            trust.runner_home(runner_environment(tmp_path, **changes))
    getpwuid.assert_not_called()


def test_runner_home_requires_absolute_configured_home_and_exact_account_home(tmp_path):
    account_home = tmp_path / "account"
    account_home.mkdir()
    fake_account = mock.Mock(pw_dir=str(account_home))
    with mock.patch.object(trust.pwd, "getpwuid", return_value=fake_account):
        for configured in ("relative/path", str(tmp_path)):
            with pytest.raises(trust.TrustError):
                trust.runner_home(runner_environment(configured))


def test_install_creates_exact_approval_file_and_is_idempotent(tmp_path):
    path = trust.install_approvals(tmp_path)
    original = path.read_bytes()
    assert json.loads(original) == trust.expected_approvals()
    assert trust.install_approvals(tmp_path) == path
    assert path.read_bytes() == original
    assert not list(path.parent.glob(".macros-*"))


@pytest.mark.parametrize("existing", [
    [],
    [{"fingerprint": "other", "packageIdentity": "other", "targetName": "Other"}],
])
def test_install_refuses_empty_or_conflicting_existing_approval_file(tmp_path, existing):
    path = trust.trust_path(tmp_path)
    path.write_text(json.dumps(existing), encoding="utf-8")
    before = path.read_bytes()
    with pytest.raises(trust.TrustError):
        trust.install_approvals(tmp_path)
    assert path.read_bytes() == before


def test_install_refuses_symlinked_target_and_trust_directories(tmp_path):
    external = tmp_path / "external"
    external.mkdir()
    target_home = tmp_path / "target-home"
    target_home.mkdir()
    target = trust.trust_path(target_home)
    target.symlink_to(external / "macros.json")
    with pytest.raises(trust.TrustError):
        trust.install_approvals(target_home)
    assert not (external / "macros.json").exists()

    directory_home = tmp_path / "directory-home"
    directory_home.mkdir()
    library = directory_home / "Library"
    library.symlink_to(external, target_is_directory=True)
    with pytest.raises(trust.TrustError):
        trust.install_approvals(directory_home)
    assert list(external.iterdir()) == []


def test_install_accepts_valid_existing_file_without_rewriting(tmp_path):
    path = trust.trust_path(tmp_path)
    path.write_text(json.dumps(list(reversed(trust.expected_approvals()))), encoding="utf-8")
    before = path.read_bytes()
    assert trust.install_approvals(tmp_path) == path
    assert path.read_bytes() == before


def test_install_race_validates_winning_file_and_removes_temporary_file(tmp_path):
    path = trust.trust_path(tmp_path)
    def race(source, destination):
        Path(destination).write_text(json.dumps(trust.expected_approvals()), encoding="utf-8")
        raise FileExistsError(destination)

    with mock.patch.object(trust.os, "link", side_effect=race):
        assert trust.install_approvals(tmp_path) == path
    assert json.loads(path.read_text(encoding="utf-8")) == trust.expected_approvals()
    assert not list(path.parent.glob(".macros-*"))


def test_workflows_run_trust_setup_before_xcode_build():
    for name in ("macos.yml", "release.yml"):
        workflow = (ROOT / ".github/workflows" / name).read_text(encoding="utf-8")
        trust_step = workflow.index("scripts/ci/trust_swift_macros.py")
        build_step = workflow.index("macos/build-app.sh")
        assert trust_step < build_step


def test_install_refuses_non_regular_existing_trust_file(tmp_path):
    path = trust.trust_path(tmp_path)
    os.mkfifo(path)
    with pytest.raises(trust.TrustError):
        trust.install_approvals(tmp_path)
