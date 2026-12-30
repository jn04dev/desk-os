#!/usr/bin/env python3
"""Writes Config/licenses/herdr.txt: the licences of the Herdr in Desk.app and of the code compiled into it (JND-216).

Run this by hand after changing "herdr" in Config/backend-pins.json, then commit the result:

    python3 scripts/collect-herdr-licenses.py <folder for downloads>

Herdr publishes a program and its source, but no list of notices. This reads the source of the pinned release, follows
the Rust packages that go into the program for Apple silicon, and copies their licence texts. Every download has a
checksum: the source from the pins, the packages from Herdr's own Cargo.lock, the rest from EXTRAS below.
Needs Python 3.11 or newer. It runs nothing that it downloads.
"""

from __future__ import annotations

import concurrent.futures
import hashlib
import io
import json
import pathlib
import re
import sys
import tarfile
import tomllib
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
RULE = "-" * 72

# What Ghostty's terminal library, which Herdr's source contains, takes from elsewhere. When Herdr brings a new Ghostty,
# compare these with vendor/libghostty-vt/build.zig.zon and vendor/libghostty-vt/pkg in its source.
EXTRAS = [
    ("uucode", "MIT AND Unicode-3.0", "https://deps.files.ghostty.org/uucode-2826a37a4562284fdacd8fa029d49509cc9bffcd.tar.gz",
     "7e76fc7fab1e7ac728c52b35bbb3e5b8c639841abfc7fe1a4bcb13050594bc9e", r"(LICENSE\.md|licenses/.*|resources/wcwidth/LICENSE.*)"),
    ("highway", "Apache-2.0 OR BSD-3-Clause", "https://deps.files.ghostty.org/highway-66486a10623fa0d72fe91260f96c892e41aceb06.tar.gz",
     "87d4f8893ef4e08f224973608ffebf94268a81380ba79c12e8841968c80aa212", r"LICENSE-BSD3"),
    ("simdutf", "Apache-2.0 OR MIT", "https://raw.githubusercontent.com/simdutf/simdutf/v9.0.0/LICENSE-MIT",
     "fc8dbc04e03ad4efc08a647ffe7f995b811a95bc04c0e85a56d5277c6593fa5f", None),
    ("Rust standard library", "MIT OR Apache-2.0", "https://raw.githubusercontent.com/rust-lang/rust/1.96.1/LICENSE-MIT",
     "b71bd43a069ca0641a9ecfe585ca7b3c53b5cc1608f8b68321168698e28b5ea1", None),
]

MIT = """Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE."""


def download(url: str, sha256: str, folder: pathlib.Path) -> bytes:
    file = folder / sha256
    if not file.exists():
        request = urllib.request.Request(url, headers={"User-Agent": "licence-collector"})
        with urllib.request.urlopen(request, timeout=120) as answer:
            data = answer.read()
        if hashlib.sha256(data).hexdigest() != sha256:
            sys.exit(f"{url} does not have the pinned checksum {sha256}, but {hashlib.sha256(data).hexdigest()}")
        file.write_bytes(data)
    return file.read_bytes()


def files_in(archive: bytes) -> dict[str, bytes]:
    """The plain files of an archive by their path in its one top folder. Nothing is written to the disk."""
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        return {m.name.split("/", 1)[1]: tar.extractfile(m).read() for m in tar if m.isfile() and "/" in m.name}


# --- Which packages are in the program for Apple silicon ---------------------------------------------------------------


def applies(target: str) -> bool:
    """Whether a `[target.'...'.dependencies]` table counts on this Mac. What it cannot tell counts, to list too much
    rather than too little."""
    if not target.startswith("cfg("):
        return "apple-darwin" in target and "x86_64" not in target
    facts = {
        "unix": True, "windows": False, 'target_os="macos"': True, 'target_family="unix"': True,
        'target_vendor="apple"': True, 'target_arch="aarch64"': True, 'target_pointer_width="64"': True,
    }
    tokens = re.findall(r'\w+\s*=\s*"[^"]*"|\w+|[(),]', target[4:-1])

    def term() -> bool:
        word = re.sub(r"\s", "", tokens.pop(0))
        if tokens and tokens[0] == "(":
            tokens.pop(0)
            values = []
            while tokens[0] != ")":
                values.append(term())
                if tokens[0] == ",":
                    tokens.pop(0)
            tokens.pop(0)
            return {"any": any, "all": all, "not": lambda v: not v[0]}[word](values)
        if word in facts:
            return facts[word]
        return not word.startswith(("target_os=", "target_family=", "target_vendor=", "target_arch=", "target_pointer_width="))

    return term()


def wanted_names(manifest: dict) -> set[str]:
    tables = [manifest.get("dependencies", {})]
    tables += [table.get("dependencies", {}) for target, table in manifest.get("target", {}).items() if applies(target)]
    return {
        (value.get("package") if isinstance(value, dict) else None) or name
        for table in tables for name, value in table.items()
    }


# --- Their licences ---------------------------------------------------------------------------------------------------

LICENCE_FILE = re.compile(r"^(licen[sc]es?|copying|notice|unlicense|copyright)([-_.][^/]*)?$", re.I)


def licence_texts(name: str, manifest: dict, files: dict[str, bytes]) -> list[str]:
    """The texts to pass on. With a choice of licences that is MIT, whose text names the authors."""
    licence = manifest["package"].get("license") or ""
    found = {
        path: data.decode("utf-8", "replace").strip()
        for path, data in files.items()
        if LICENCE_FILE.match(path.split("/")[-1]) and path.count("/") <= 1 and not path.endswith((".rs", ".py"))
    }
    found = {path: text for path, text in found.items() if text}
    mit = [text for text in found.values() if "Permission is hereby granted, free of charge" in text]
    if mit and "MIT" in licence and " AND " not in licence:
        return mit
    if found:
        return list(found.values())
    if "MIT" not in licence:
        sys.exit(f"{name} has no licence text and is not under MIT, but {licence}")
    authors = ", ".join(manifest["package"].get("authors", [])) or f"The {name} authors"
    return [f"MIT License\n\nCopyright (c) {authors}\n\n{MIT}"]


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit("usage: collect-herdr-licenses.py <folder for downloads>")
    cache = pathlib.Path(sys.argv[1])
    cache.mkdir(parents=True, exist_ok=True)
    pin = json.loads((ROOT / "Config/backend-pins.json").read_text(encoding="utf-8"))["herdr"]
    source = files_in(download(pin["sourceUrl"], pin["sourceSha256"], cache))

    def read(folder: str) -> tuple[dict, dict[str, bytes]]:
        files = {path[len(folder):]: data for path, data in source.items() if path.startswith(folder)}
        return tomllib.loads(files["Cargo.toml"].decode()), files

    lock = tomllib.loads(source["Cargo.lock"].decode())["package"]
    in_source = {"herdr": "", "ghostty-vt": "crates/ghostty-vt/", "portable-pty": "vendor/portable-pty/"}
    if {p["name"] for p in lock if "checksum" not in p} != set(in_source):
        sys.exit("Herdr's source now contains other packages, so this script needs a look")

    def load(package: dict) -> tuple[dict, dict[str, bytes]]:
        name, version = package["name"], package["version"]
        if "checksum" not in package:
            return read(in_source[name])
        files = files_in(download(f"https://static.crates.io/crates/{name}/{name}-{version}.crate", package["checksum"], cache))
        return tomllib.loads(files["Cargo.toml"].decode()), files

    with concurrent.futures.ThreadPoolExecutor(12) as pool:
        loaded = {(p["name"], p["version"]): (p, *content) for p, content in zip(lock, pool.map(load, lock))}

    def versions(entry: str) -> tuple[str, str]:
        """An entry of Cargo.lock is a name, with a version only when there is more than one."""
        name, *rest = entry.split(" ")
        return (name, rest[0]) if rest else next(key for key in loaded if key[0] == name)

    start = next(key for key in loaded if key[0] == "herdr")
    included, todo = {start}, [start]
    while todo:
        package, manifest, _ = loaded[todo.pop()]
        names = wanted_names(manifest)
        for key in map(versions, package.get("dependencies", [])):
            if key[0] in names and key not in included:
                included.add(key)
                todo.append(key)

    sections = [("Ghostty (libghostty-vt)", "MIT", [source["vendor/libghostty-vt/LICENSE"].decode().strip()])]
    for name, licence, url, sha256, pattern in EXTRAS:
        data = download(url, sha256, cache)
        files = {"LICENSE": data} if pattern is None else {p: d for p, d in files_in(data).items() if re.fullmatch(pattern, p)}
        if not files:
            sys.exit(f"no licence text of {name}")
        sections.append((name, licence, [files[path].decode().strip() for path in sorted(files)]))
    for key in sorted(included - {start}):
        _, manifest, files = loaded[key]
        if key[0] == "ghostty-vt":
            continue  # Herdr's own binding, under Herdr's licence
        sections.append((" ".join(key), manifest["package"].get("license", "see below"), licence_texts(key[0], manifest, files)))

    # Many packages share one text, word for word. It is there once, under all their names.
    shared: dict[tuple[str, ...], list[str]] = {}
    for name, licence, texts in sections:
        shared.setdefault(tuple(texts), []).append(f"{name} ({licence})")
    parts = [f"{RULE}\n" + "\n".join(names) + f"\n{RULE}\n\n" + "\n\n".join(texts) + "\n" for texts, names in shared.items()]
    out = ROOT / "Config/licenses/herdr.txt"
    out.parent.mkdir(exist_ok=True)
    out.write_text(
        f"Desk contains Herdr {pin['version']}, https://github.com/herdrdev/herdr, unchanged except for its code signature.\n\n"
        f"{source['LICENSE'].decode().strip()}\n\n\n"
        f"Herdr {pin['version']} contains the following software.\n\n" + "\n".join(parts),
        encoding="utf-8",
    )
    print(f"{out.relative_to(ROOT)}: {len(sections)} parts, {len(shared)} different texts, {out.stat().st_size} bytes")


main()
