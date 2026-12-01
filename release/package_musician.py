#!/usr/bin/env python3
"""Build and smoke-test the musician ZIP on macOS. Use --help for source inputs."""
import argparse
import hashlib
from html.parser import HTMLParser
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import tempfile
from urllib.parse import unquote, urlsplit
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

TITLE = "Taktwerft W8 Studio 1.1.0 - Musician"
APP = "Taktwerft W8 Audition.app"
AU = "Taktwerft W8.component"
MANIFEST = "SHA256SUMS.txt"
BASE_FILES = [APP, AU, "Relay Study.m4a", "Relay Study.mid", "Editing a track.png", "Taktwerft W8.png", "Guide.html", "Validation.txt"]
SESSION = ["Night Service.aupreset", "Night Service.mid", "Night Service.m4a"]
PRESETS = ["Relay Study.aupreset", "Blank.aupreset"]
FINISH = ["Night Service.mp4", "Start Here.html"]
GUIDES = ["Install and remove.txt", "Logic check.html"]
REQUIRED = BASE_FILES + SESSION + PRESETS + FINISH + GUIDES
DISALLOWED_PARTS = {"__MACOSX", ".DS_Store", ".git", "__pycache__", "build", "captures", ".cache"}
PRIVATE_PATH = re.compile(rb"/Users/[^/\x00\r\n\s]+/|/private/(?:tmp|var/folders)/|/(?:home|Volumes)/[^/\x00\r\n\s]+/|file:///|localhost:[0-9]+", re.I)

def require(ok, message):
    if not ok:
        raise ValueError(message)

def files(root):
    return sorted(p for p in root.rglob("*") if p.is_file() and p.name != ".DS_Store")

def checksum(file):
    return hashlib.sha256(file.read_bytes()).hexdigest()

def manifest(root):
    return "".join(f"{checksum(f)}  {f.relative_to(root).as_posix()}\n" for f in files(root) if f.name != MANIFEST)

def copy_item(src, dst):
    require(src.exists(), f"Missing required input {src}")
    require(not src.is_symlink(), f"Unexpected link in bundle: {src}")
    if src.is_dir():
        # Copy directory contents explicitly. shutil.copytree copies source
        # directory xattrs even when its file-copy function omits them.
        dst.mkdir()
        for child in src.iterdir():
            if child.name!=".DS_Store" and not child.name.startswith("._"):
                copy_item(child,dst/child.name)
    else:
        shutil.copy(src,dst)

class References(HTMLParser):
    def __init__(self):
        super().__init__()
        self.urls=[]
        self.anchors=set()
    def handle_starttag(self, tag, attrs):
        for name, value in attrs:
            if name in {"href","src","poster"} and value:
                self.urls.append(value)
            elif name=="id":
                self.anchors.add(value)

def check_contents(root, clean_proof=None):
    require({p.name for p in root.iterdir() if p.name!=".DS_Store"} == set(REQUIRED+[MANIFEST]), "Unexpected or missing files at the top of the musician kit")
    require((root/MANIFEST).read_text()==manifest(root), "Mismatch in musician kit checksums")
    pages={}
    for item in files(root):
        rel=item.relative_to(root)
        require(not DISALLOWED_PARTS.intersection(rel.parts) and not any(n.startswith("._") for n in rel.parts),f"Build residue in {rel}")
        require(not PRIVATE_PATH.search(item.read_bytes()),f"Unexpected machine-local path in {rel}")
        if item.suffix==".html":
            doc=References(); doc.feed(item.read_text()); pages[item.resolve()]=doc
    for page, doc in pages.items():
        for url in doc.urls:
            parts=urlsplit(url)
            if parts.scheme in {"https","http","data"}: continue
            require(not parts.scheme and not parts.netloc, f"Nonlocal file reference in {page.name}: {url}")
            target=(page.parent/unquote(parts.path)).resolve() if parts.path else page
            require(target.is_relative_to(root.resolve()) and target.exists(), f"Unresolved {page.name} reference: {url}")
            if parts.fragment and target in pages:
                require(unquote(parts.fragment) in pages[target].anchors,f"Missing section in {page.name}: {url}")
    for name, number in [("Relay Study",0),("Blank",1),("Night Service",-1)]:
        state=plistlib.loads((root/(name+".aupreset")).read_bytes())
        require(state["name"]==name and state["preset-number"]==number and len(state["data"])>1000,f"Invalid preset data: {name}")
    for bundle in [root/APP,root/AU,root/APP/"Contents/Resources/W8 Unit"]:
        info=plistlib.loads((bundle/"Contents/Info.plist").read_bytes())
        require(info["CFBundleShortVersionString"]=="1.1.0" and info["LSMinimumSystemVersion"]=="12.0",f"Version mismatch in {bundle.name}")
        subprocess.run(["/usr/bin/codesign","--verify",str(bundle)],check=True)
        if clean_proof:
            # Finder can immediately attach FinderInfo to named .app and
            # .component folders on iCloud Drive. Verify exactly the archived
            # files with strict validation in a metadata-neutral directory.
            neutral=clean_proof/("embedded" if bundle.name=="W8 Unit" else info["CFBundleExecutable"])
            copy_item(bundle,neutral)
            subprocess.run(["/usr/bin/codesign","--verify","--strict",str(neutral)],check=True)
    sub=root/APP/"Contents/Resources/W8 Unit"
    for item in files(root/AU):
        require(checksum(item)==checksum(sub/item.relative_to(root/AU)),f"Shipped and embedded AU differ: {item.name}")

def populate(args,stage):
    if args.from_kit:
        check_contents(args.from_kit)
        for name in REQUIRED: copy_item(args.from_kit/name,stage/name)
        return
    for directory,items in [(args.base,BASE_FILES),(args.session,SESSION),(args.presets,PRESETS),(args.finish,FINISH)]:
        for name in items: copy_item(directory/name,stage/name)
    copy_item(args.routing,stage/"Logic check.html")
    copy_item(Path(__file__).resolve().parent/"Install and remove.txt",stage/"Install and remove.txt")
    guide=stage/"Guide.html"
    guide.write_text(guide.read_text().replace("in the Taktwerft W8 Studio folder","in the extracted musician folder"))
    results=stage/"Validation.txt"
    text=results.read_text().replace("Source/build.sh","build.sh").replace("Source/check.sh","check.sh").replace("Source/build/","build/")
    results.write_text(text.replace("Reproduction\n","Reproduction in the separate developer edition\n"))

def write_zip(stage,archive):
    with ZipFile(archive,"w",compression=ZIP_DEFLATED,compresslevel=8) as dest:
        for src in files(stage):
            entry=ZipInfo((Path(TITLE)/src.relative_to(stage)).as_posix(),(2026,12,1,0,0,0))
            entry.create_system=3
            mode=0o755 if src.stat().st_mode & 0o111 else 0o644
            entry.external_attr=(stat.S_IFREG|mode)<<16
            entry.compress_type=ZIP_DEFLATED
            dest.writestr(entry,src.read_bytes(),compresslevel=8)
    with ZipFile(archive) as written: require(written.testzip() is None,"ZIP CRC check failed")

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    arg=ap.add_argument
    arg("--base",type=Path,help="Existing Studio 1.1.0 release with app, AU, guide, verification record, demo and screenshots")
    arg("--session",type=Path,help="Directory containing Night Service.aupreset, .mid and .m4a")
    arg("--finish",type=Path,help="Directory containing Night Service.mp4 and Start Here.html")
    arg("--routing",type=Path,help="Logic check.html file")
    arg("--presets",type=Path,help="Directory containing Relay Study.aupreset and Blank.aupreset")
    arg("--from-kit",type=Path,help="Rebuild from a previously verified, extracted musician kit")
    arg("--bridge",type=Path,help="Optional compiled bridge_tests executable from the developer build")
    arg("--output",type=Path,required=True,help="Destination for the ZIP and extracted musician folder")
    arg("--work",type=Path,required=True,help="Directory used for staging and clean extraction")
    args=ap.parse_args()
    if not args.from_kit and not all((args.base,args.session,args.finish,args.routing,args.presets)):
        ap.error("pass the five source inputs, or --from-kit")
    args.output.mkdir(exist_ok=True,parents=True); args.work.mkdir(exist_ok=True,parents=True)
    final_dir=(args.output/TITLE).resolve()
    final_zip=args.output/(TITLE+".zip")
    with tempfile.TemporaryDirectory(prefix="musician-",dir=args.work) as scratch:
        sandbox=Path(scratch).resolve(); stage=sandbox/TITLE; stage.mkdir()
        populate(args,stage)
        (stage/MANIFEST).write_text(manifest(stage))
        check_contents(stage)
        archive=sandbox/(TITLE+".zip")
        write_zip(stage,archive)
        extracted=sandbox/"extracted"
        subprocess.run(["/usr/bin/ditto","-x","-k",str(archive),str(extracted)],check=True)
        root=extracted/TITLE
        check_contents(root,clean_proof=sandbox)
        if args.bridge:
            subprocess.run([str(args.bridge.resolve()),str(root/AU)],check=True)
        subprocess.run([str(root/APP/"Contents/MacOS/Audition"),"--check-audition"],check=True)
        if final_dir.exists():
            check_contents(final_dir)
            require(manifest(final_dir)==manifest(stage),"An existing musician folder has different contents. Select another --output folder.")
        if final_zip.exists():
            require(checksum(archive)==checksum(final_zip),"An existing musician ZIP differs. Select another --output folder.")
        if not final_dir.exists(): shutil.move(str(stage),str(final_dir))
        if not final_zip.exists(): shutil.move(str(archive),str(final_zip))
        print(f"PASS  {len(files(final_dir))-1} file hashes, links, version, presets, signature checks, clean extraction and real Audition startup.")
        print(f"{checksum(final_zip)}  {final_zip.name}")

if __name__=="__main__": main()
