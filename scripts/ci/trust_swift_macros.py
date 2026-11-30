"""Install exact, reviewed Swift macro approvals on disposable GitHub macOS runners."""

import json
import os
from pathlib import Path
import pwd
import subprocess
import stat
import sys
import tempfile


class TrustError(ValueError):
    """An input or destination does not satisfy the CI trust policy."""


PINS = {
    "dummyable": ("https://github.com/hainayanda/Dummyable.git", "1.1.6",
                  "b71972c9065ad11d5dd41cfb98c7d76576a49270", "DummyableMacro"),
    "mockable": ("https://github.com/Kolos65/Mockable.git", "0.6.2",
                 "bd20509c34ca3205003677747ad8dcb70d18b7ca", "MockableMacro"),
    "swiftenvironment": ("https://github.com/hainayanda/SwiftEnvironment.git", "4.1.8",
                         "96a8257ff4add48a8400a89873f42bfc824ae684", "SwiftEnvironmentMacro"),
}
LOCKFILES = (
    "macos/Harflow.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
    "macos/HfCore/HfRepository/Package.resolved",
    "macos/HfFeatures/Harflow/Package.resolved",
    "macos/HfFeatures/MainWindowFeature/Package.resolved",
    "macos/HfFeatures/MenuBarFeature/Package.resolved",
    "macos/HfFeatures/SettingsFeature/Package.resolved",
    "macos/HfFoundation/HfCommon/Package.resolved",
    "macos/HfFoundation/HfUI/Package.resolved",
    "macos/HfFoundation/HfUtilities/Package.resolved",
)


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise TrustError("duplicate JSON key")
        result[key] = value
    return result


def read_json(path):
    try:
        return json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_object)
    except (OSError, UnicodeError, ValueError) as error:
        raise TrustError(f"invalid JSON file: {path}") from error


def expected_approvals():
    return [{"fingerprint": pin[2], "packageIdentity": identity, "targetName": pin[3]}
            for identity, pin in PINS.items()]


def validate_lockfile(document):
    if not isinstance(document, dict) or type(document.get("version")) is not int or document["version"] != 3:
        raise TrustError("Package.resolved must use schema version 3")
    pins = document.get("pins")
    if not isinstance(pins, list):
        raise TrustError("Package.resolved pins must be an array")
    seen = set()
    for pin in pins:
        if not isinstance(pin, dict) or not isinstance(pin.get("identity"), str):
            raise TrustError("invalid Package.resolved pin")
        identity = pin["identity"]
        if identity in seen:
            raise TrustError(f"duplicate package identity: {identity}")
        seen.add(identity)
        if identity in PINS:
            location, version, revision, _ = PINS[identity]
            expected = {"identity": identity, "kind": "remoteSourceControl", "location": location,
                        "state": {"revision": revision, "version": version}}
            if pin != expected:
                raise TrustError(f"reviewed macro pin drift: {identity}")
    if not PINS.keys() <= seen:
        raise TrustError(f"missing reviewed macro package pin: {', '.join(sorted(PINS.keys() - seen))}")


def validate_repository(root):
    result = subprocess.run(["git", "ls-files", "-z", ":(glob)macos/**/Package.resolved"],
                            cwd=root, check=True, capture_output=True)
    tracked = result.stdout.decode("utf-8").rstrip("\0").split("\0")
    if sorted(tracked) != sorted(LOCKFILES):
        raise TrustError("tracked Package.resolved inventory differs from reviewed nine files")
    for relative in LOCKFILES:
        try:
            validate_lockfile(read_json(root / relative))
        except TrustError as error:
            raise TrustError(f"{relative}: {error}") from error


def validate_approvals(document):
    if not isinstance(document, list) or len(document) != len(PINS):
        raise TrustError("existing macro approvals differ from reviewed set")
    expected = expected_approvals()
    if any(not isinstance(entry, dict) or entry not in expected for entry in document):
        raise TrustError("existing macro approvals differ from reviewed set")
    if any(document.count(entry) != 1 for entry in expected):
        raise TrustError("duplicate or missing macro approval")


def runner_home(environment):
    for key, expected in (("GITHUB_ACTIONS", "true"), ("RUNNER_ENVIRONMENT", "github-hosted"),
                          ("RUNNER_OS", "macOS")):
        if environment.get(key) != expected:
            raise TrustError(f"requires {key}={expected}")
    home = Path(pwd.getpwuid(os.getuid()).pw_dir).resolve(strict=True)
    configured = environment.get("HOME")
    if not configured or not Path(configured).is_absolute() or Path(configured).resolve(strict=True) != home:
        raise TrustError("HOME must match the current account home")
    return home


def trust_path(home):
    current = home
    for component in ("Library", "org.swift.swiftpm", "security"):
        current = current / component
        if current.is_symlink():
            raise TrustError(f"symlink trust directory refused: {current}")
        current.mkdir(mode=0o700, exist_ok=True)
        if not current.is_dir():
            raise TrustError(f"trust directory required: {current}")
    return current / "macros.json"


def validate_existing(path):
    if path.is_symlink():
        raise TrustError(f"symlink trust file refused: {path}")
    if not stat.S_ISREG(path.stat().st_mode):
        raise TrustError(f"regular trust file required: {path}")
    try:
        validate_approvals(read_json(path))
    except TrustError as error:
        expected = ", ".join(f"{identity}/{pin[3]}" for identity, pin in PINS.items())
        raise TrustError(f"{path}: {error}; expected exactly {expected}") from error


def install_approvals(home):
    path = trust_path(home)
    if path.exists() or path.is_symlink():
        validate_existing(path)
        return path
    descriptor, temporary = tempfile.mkstemp(prefix=".macros-", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
            json.dump(expected_approvals(), stream, indent=2)
            stream.write("\n")
            stream.flush()
            os.fsync(stream.fileno())
        try:
            os.link(temporary, path)
        except FileExistsError:
            validate_existing(path)
    finally:
        os.unlink(temporary)
    return path


def main():
    try:
        if len(sys.argv) != 1:
            raise TrustError("no command-line arguments are supported")
        home = runner_home(os.environ)
        validate_repository(Path(__file__).resolve().parents[2])
        path = install_approvals(home)
        print(f"Verified exact macro approvals at {path}: {', '.join(PINS)}")
        return 0
    except (TrustError, OSError, subprocess.SubprocessError) as error:
        print(f"Macro trust setup refused: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
