"""Offline regression check for Prose Bar's explicit-range delivery path.

Run python3 mac/tests/verify-transfer.py [archive.zip] from the repository root.
Scan the packaged executable and resources without extracting or launching them.
This catches literal API references, not dynamically assembled names or behavior.
"""

import argparse
from pathlib import Path
import plistlib
import zipfile


DEFAULT_ZIP = Path(__file__).resolve().parents[2] / "Prose-Bar-Mac.zip"
CONTENTS = "Prose Bar.app/Contents/"
EXECUTABLE = CONTENTS + "MacOS/ProseBar"
FORBIDDEN = (
    b"AXUIElementSetAttributeValue", b"AXUIElementPerformAction",
    b"AXUIElementPostKeyboardEvent", b"CGPostKeyboardEvent", b"CGPostMouseEvent",
    b"CGEventPost",  # Also covers CGEventPostToPid and CGEventPostToPSN.
    b"CGEventTapPostEvent", b"IOHIDPostEvent", b"IOHIDUserDeviceHandleReport",
    b"NSAppleScript", b"OSAScript", b"osascript", b"AESend", b"sendEventWithOptions:",
)


def verify(path):
    with zipfile.ZipFile(path) as bundle:
        names = bundle.namelist()
        if len(names) != len(set(names)):
            raise ValueError("duplicate archive entries")
        info = plistlib.loads(bundle.read(CONTENTS + "Info.plist"))
        if info.get("CFBundleExecutable") != "ProseBar":
            raise ValueError("unexpected bundle executable")
        binary = bundle.getinfo(EXECUTABLE)
        if not (binary.external_attr >> 16) & 0o111:
            raise ValueError("ProseBar has no executable bit")
        findings = []
        for entry in bundle.infolist():
            if entry.is_dir():
                continue
            data = bundle.read(entry)
            # build.sh emits a native, little-endian 64-bit Mach-O executable.
            if entry == binary and not (
                len(data) >= 32 and data[:4] == b"\xcf\xfa\xed\xfe"
                and int.from_bytes(data[12:16], "little") == 2  # MH_EXECUTE
            ):
                raise ValueError("expected a native 64-bit Mach-O executable")
            for api in FORBIDDEN:
                if api in data:
                    findings.append(f"{entry.filename} contains {api.decode('ascii')}")
        if findings:
            raise ValueError("\n".join(findings))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path, nargs="?", default=DEFAULT_ZIP)
    archive = parser.parse_args().archive
    try:
        verify(archive)
    except (OSError, KeyError, ValueError, zipfile.BadZipFile, plistlib.InvalidFileException) as error:
        raise SystemExit(f"FAIL {archive.name} — {error}")
    print(f"PASS {archive.name} — no listed AX write, event injection or scripting APIs found")
