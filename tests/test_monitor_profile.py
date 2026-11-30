"""The app profiler must reject unsafe destinations before launching anything."""
import importlib.util
import json
from pathlib import Path

import pytest


@pytest.fixture
def profiler(monkeypatch):
    path = Path(__file__).resolve().parents[1] / 'scripts/profile-monitor.py'
    spec = importlib.util.spec_from_file_location('monitor_profiler', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    monkeypatch.setattr(module.platform, 'system', lambda: 'Darwin')
    return module


def arguments(monkeypatch, tmp_path, *, marker=True):
    app = tmp_path / 'Monitor.app'
    (app / 'Contents').mkdir(parents=True)
    (app / 'Contents/Info.plist').write_bytes(b'unmodified-source')
    home = tmp_path / 'home'
    (home / '.harflow').mkdir(parents=True)
    wrappers = home / '.local/bin'
    wrappers.mkdir(parents=True)
    for tool in ('harflow-ctl', 'harflow-setup'):
        script = wrappers / tool
        script.write_text('#!/bin/sh\nexit 0\n')
        script.chmod(0o700)
    if marker:
        (home / 'monitor-benchmark-fixture.json').write_text(json.dumps({'version': 1, 'format': 'harflow.monitor-fixture'}))
    output = tmp_path / 'output'
    monkeypatch.setattr('sys.argv', ['profile-monitor.py', '--app', str(app),
                                    '--fixture-manifest', str(home / 'monitor-benchmark-fixture.json'), '--output', str(output)])
    return app, home, output


def test_refuses_production_like_home_without_fixture_marker(profiler, monkeypatch, tmp_path):
    app, _, output = arguments(monkeypatch, tmp_path, marker=False)
    with pytest.raises(SystemExit) as error:
        profiler.main()
    assert error.value.code == 2
    assert not output.exists()
    assert (app / 'Contents/Info.plist').read_bytes() == b'unmodified-source'


def test_refuses_nonempty_output(profiler, monkeypatch, tmp_path):
    _, _, output = arguments(monkeypatch, tmp_path)
    output.mkdir()
    existing = output / 'previous-results.json'
    existing.write_text('keep me')
    with pytest.raises(SystemExit) as error:
        profiler.main()
    assert error.value.code == 2
    assert existing.read_text() == 'keep me'


def test_refuses_unknown_fixture_version(profiler, monkeypatch, tmp_path):
    _, home, output = arguments(monkeypatch, tmp_path)
    (home / 'monitor-benchmark-fixture.json').write_text(json.dumps({'version': 2}))
    with pytest.raises(SystemExit) as error:
        profiler.main()
    assert error.value.code == 2
    assert not output.exists()


# MARK: - Preferences guard around the launch

def guard_on(tmp_path, module):
    root = tmp_path / 'Preferences'
    (root / 'ByHost').mkdir(parents=True)
    return root, module.prefs_guard.PrefsGuard(root, tmp_path / 'guard-state', min_wait=0.0, window=0.5, step=0.5,
                                               sleep=lambda _: None)


def fake_app(tmp_path, body):
    binary = tmp_path / 'fake-app'
    binary.write_text('#!/bin/sh\n' + body + '\n')
    binary.chmod(0o700)
    output = tmp_path / 'observation'
    output.mkdir()
    return binary, output


def test_observe_passes_when_the_launch_leaves_preferences_untouched(profiler, tmp_path):
    _, guard = guard_on(tmp_path, profiler)
    binary, output = fake_app(tmp_path, 'exit 0')
    result = profiler.observe(binary, tmp_path, output, 1, False, guard)
    assert result['preferences_guard_findings'] == []


def test_observe_fails_when_the_launch_writes_a_preferences_file(profiler, tmp_path):
    root, guard = guard_on(tmp_path, profiler)
    binary, output = fake_app(tmp_path, f'echo leak > "{root}/dev.harflow.benchmark.x.plist"')
    with pytest.raises(profiler.PreferencesGuardFailure, match='dev.harflow.benchmark.x.plist'):
        profiler.observe(binary, tmp_path, output, 1, False, guard)
    assert json.loads((output / 'metrics.json').read_text())['preferences_guard_findings']


def test_observe_refuses_to_launch_after_drift_from_a_previous_run(profiler, tmp_path):
    root, guard = guard_on(tmp_path, profiler)
    guard.snapshot()
    guard.check()
    (root / 'dev.harflow.late.plist').write_bytes(b'x')
    marker = tmp_path / 'launched'
    binary, output = fake_app(tmp_path, f'touch "{marker}"')
    with pytest.raises(profiler.PreferencesGuardFailure, match='late write by a previous run'):
        profiler.observe(binary, tmp_path, output, 1, False, guard)
    assert not marker.exists()


def test_observe_checks_preferences_after_an_interruption(profiler, tmp_path, monkeypatch):
    root, guard = guard_on(tmp_path, profiler)
    marker = tmp_path / 'written'
    binary, output = fake_app(tmp_path, f'echo leak > "{root}/dev.harflow.benchmark.y.plist"; touch "{marker}"; sleep 30')
    real_sleep = profiler.time.sleep

    def interrupt_once_written(_seconds):
        for _ in range(100):
            if marker.exists():
                break
            real_sleep(0.05)
        raise KeyboardInterrupt

    monkeypatch.setattr(profiler.time, 'sleep', interrupt_once_written)
    with pytest.raises(KeyboardInterrupt):
        profiler.observe(binary, tmp_path, output, 5, False, guard)
    evidence = json.loads((output / 'preferences-guard.json').read_text())
    assert any('dev.harflow.benchmark.y.plist' in line for line in evidence['findings'])
