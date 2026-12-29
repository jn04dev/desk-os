#!/usr/bin/env python3
"""
Release notes from `CHANGELOG.md`.

  release_notes.py notes --version 1.6.0 [--file notes.md]
      Prints the notes of one version, line breaks and all. A file with `## <version>` headings gives only
      the section of that version. A file without them is printed whole.
  release_notes.py sync
      Copies `CHANGELOG.md` into DeskCore, where both apps read it. A DeskCore test fails when they differ.

`ReleaseChangelogParser` in DeskCore reads the same headings; a test compares the two.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CHANGELOG = ROOT / "CHANGELOG.md"
SWIFT_COPY = ROOT / "Packages/DeskCore/Sources/DeskCore/Models/ReleaseChangelogText.swift"
VERSION_HEADING = re.compile(r"##[ \t]+([0-9]+(?:\.[0-9]+)+)(?:[ \t]+\(([^)]*)\))?[ \t]*")


def notes_for(version: str, text: str) -> str | None:
    """The section of `version`, the whole text when it has no version headings, else None."""
    sections: dict[str, list[str]] = {}
    current: list[str] | None = None
    for line in text.split("\n"):
        heading = VERSION_HEADING.fullmatch(line)
        if heading:
            current = sections.setdefault(heading.group(1), [])
        elif current is not None:
            current.append(line)
    if not sections:
        return text.strip() or None
    return "\n".join(sections.get(version, [])).strip() or None


def swift_copy(changelog: str) -> str:
    return (
        "// Generated from CHANGELOG.md by `python3 scripts/release_notes.py sync`. Do not edit.\n\n"
        "extension ReleaseChangelogCatalog {\n"
        '    static let markdown = ##"""\n'
        f"{changelog.rstrip()}\n\n"
        '"""##\n'
        "}\n"
    )


def main() -> None:
    parser = argparse.ArgumentParser(description="Release notes from CHANGELOG.md")
    commands = parser.add_subparsers(dest="command", required=True)
    notes = commands.add_parser("notes", help="print the notes of one version")
    notes.add_argument("--version", required=True)
    notes.add_argument("--file", type=Path, default=CHANGELOG)
    commands.add_parser("sync", help="copy CHANGELOG.md into DeskCore")
    args = parser.parse_args()

    if args.command == "sync":
        SWIFT_COPY.write_text(swift_copy(CHANGELOG.read_text(encoding="utf-8")), encoding="utf-8")
        print(f"Wrote {SWIFT_COPY.relative_to(ROOT)}")
        return

    try:
        text = args.file.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as error:
        sys.exit(f"Cannot read release notes: {error}")
    found = notes_for(args.version, text)
    if found is None:
        sys.exit(f"No release notes for {args.version} in {args.file}")
    print(found)


if __name__ == "__main__":
    main()
