#!/usr/bin/env python3
"""Archive the developer source, reference material and private-handoff instructions."""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import re
import stat
from tempfile import TemporaryDirectory
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

ROOT = Path(__file__).resolve().parents[1]
SECTIONS = {"src", "host", "tests", "support", "music", "guide", "examples", "film", "release"}
TOP = {".gitignore", "AGENTS.md", "README.md", "PROVENANCE.md", "build.sh", "check.sh", "make-music.sh",
       "make-film.sh", "package-native.sh", "package-musician.sh"}
SUFFIXES = {".md", ".html", ".txt", ".cpp", ".hpp", ".mm", ".py", ".sh", ".plist", ".aupreset",
            ".icns", ".jpg", ".png", ".mid", ".m4a", ".template"}
SCRATCH = {".git", ".DS_Store", "__pycache__", "build"}
SOURCE_ONLY_FILM = {"FilmCapture.mm", "film.py", "finish_page.py", "Start Here.template"}


def assets():
    for name in sorted(TOP):
        path = ROOT/name
        if not path.is_file():
            raise FileNotFoundError(path)
        yield path
    for section in sorted(SECTIONS):
        for path in sorted((ROOT/section).rglob('*')):
            relative = path.relative_to(ROOT)
            if any(p in SCRATCH or p.startswith("._") for p in relative.parts):
                continue
            if not path.is_file() or path.suffix.lower() not in SUFFIXES:
                continue
            if section == "film" and path.name not in SOURCE_ONLY_FILM:
                continue
            if path.is_symlink():
                raise ValueError(f"Unexpected symlink: {relative}")
            yield path


def add(archive, name, data, executable=False):
    info = ZipInfo(name, date_time=(2026,12,1,0,0,0))
    info.create_system = 3
    info.external_attr = (stat.S_IFREG | (0o755 if executable else 0o644)) << 16
    archive.writestr(info, data, compress_type=ZIP_DEFLATED, compresslevel=8)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=ROOT/"build/packages")
    out = parser.parse_args().output.resolve()
    version = plistlib.loads((ROOT/"src/Info.plist").read_bytes())["CFBundleShortVersionString"]
    title = f"Taktwerft W8 Studio {version} - Developer"
    out.mkdir(parents=True, exist_ok=True)
    inputs = {path.relative_to(ROOT).as_posix(): path for path in assets()}
    for score, directory in [("Relay Study", "guide"), ("Night Service", "examples")]:
        name = f"{directory}/{score}.m4a"
        generated = ROOT/"build/music"/f"{score}.m4a"
        if name not in inputs and generated.is_file():
            inputs[name] = generated
    required = ["guide/Relay Study.m4a", "guide/Relay Study.mid", "examples/Night Service.m4a",
                "examples/Night Service.mid", "examples/Night Service.aupreset", "examples/Relay Study.aupreset",
                "examples/Blank.aupreset", "guide/Taktwerft W8.png", "guide/Editing a track.png"]
    if any(name not in inputs for name in required):
        raise FileNotFoundError("Reference music or images are missing. Run make-music.sh to generate audio.")
    private = re.compile(rb"/Users/[A-Za-z0-9_.-]+/|/private/var/folders/[A-Za-z0-9]/|"
                         rb"(?:gh[pousr]_|github_pat_)[A-Za-z0-9_]{24,}|-----BEGIN (?:RSA |OPENSSH )?PRIVATE KEY-----")
    with TemporaryDirectory(dir=out) as scratch:
        temp = Path(scratch)/f"{title}.zip"
        manifest = []
        with ZipFile(temp, "w") as archive:
            for name, path in sorted(inputs.items()):
                data = path.read_bytes()
                if private.search(data):
                    raise ValueError(f"Potential machine-specific or private material in {name}")
                manifest.append(f"{hashlib.sha256(data).hexdigest()}  {name}\n")
                add(archive, f"{title}/{name}", data, bool(path.stat().st_mode & 0o111))
            add(archive, f"{title}/SHA256SUMS.txt", "".join(manifest).encode("utf-8"))
        with ZipFile(temp) as archive:
            if archive.testzip() is not None:
                raise RuntimeError("ZIP CRC check failed")
            for name, path in inputs.items():
                if archive.read(f"{title}/{name}") != path.read_bytes():
                    raise RuntimeError(f"ZIP differs at {name}")
        final = out/temp.name
        os.replace(temp, final)
    print(f"Verified {len(inputs)} source and reference files in {final.name}")
    print(f"{hashlib.sha256(final.read_bytes()).hexdigest()}  {final.name}")

if __name__ == "__main__":
    main()
