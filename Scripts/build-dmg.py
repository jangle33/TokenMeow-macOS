"""Build and verify a drag-to-install image on an Apple Silicon Mac."""
import argparse
from contextlib import contextmanager
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile

from ds_store import DSStore
from mac_alias import Alias


ROOT = Path(__file__).resolve().parent.parent
APP = "TokenMeow.app"
POSITIONS = {APP: (149, 160), "Applications": (471, 160)}
BACKGROUND = ".background/install.tiff"


def run(*args):
    subprocess.run(args, cwd=ROOT, check=True)


def check(condition, message):
    if not condition:
        raise SystemExit(message)


@contextmanager
def mounted(image, volume, *, readonly):
    flags = ["-readonly"] if readonly else []
    run("hdiutil", "attach", image, "-mountpoint", volume, "-nobrowse", "-noautoopen", *flags)
    try:
        check(os.path.ismount(volume), "Missing image mount")
        if readonly:
            check(os.statvfs(volume).f_flag & os.ST_RDONLY, "Writable distribution image")
        yield
    finally:
        run("hdiutil", "detach", volume)


def layout(volume, name):
    """Set Finder icon view without scripting Finder or requesting Automation access."""
    background = volume / BACKGROUND
    background.parent.mkdir()
    run("swift", "Scripts/DMGBackground.swift", background)
    alias = Alias.for_file(str(background))
    # Retain the volume and file IDs but never embed the temporary mount point.
    alias.volume.posix_path = ("/Volumes/" + name).encode()
    with DSStore.open(str(volume / ".DS_Store"), "w+") as store:
        window = store["."]
        window["vSrn"] = ("long", 1)
        window["icvl"] = ("type", b"icnv")
        window["bwsp"] = {
            "WindowBounds": "{{180, 140}, {620, 340}}",
            "ShowToolbar": False, "ShowPathbar": False, "ShowStatusBar": False,
            "ShowSidebar": False, "ContainerShowSidebar": False, "ShowTabView": False,
        }
        window["icvp"] = {
            "viewOptionsVersion": 1, "arrangeBy": "none", "labelOnBottom": True,
            "iconSize": 112.0, "textSize": 14.0, "showIconPreview": True,
            "showItemInfo": False, "scrollPositionX": 0.0, "scrollPositionY": 0.0,
            "backgroundType": 2, "backgroundImageAlias": alias.to_bytes(),
        }
        for item, point in POSITIONS.items():
            store[item]["Iloc"] = point


def verify_app(app):
    contents = app / "Contents"
    check((contents / "Info.plist").read_bytes() == (ROOT / "Scripts/Info.plist").read_bytes(),
          "Unexpected application metadata")
    for source in ("LICENSE", "Docs/Zstandard-LICENSE.txt", "Assets/OrangeNap.png"):
        check((contents / "Resources" / Path(source).name).read_bytes() == (ROOT / source).read_bytes(),
              "Missing or incorrect resource: " + source)
    exe = contents / "MacOS/TokenMeow"
    arch = subprocess.check_output(["lipo", "-archs", exe], text=True).strip()
    check(arch == "arm64", "This image requires an arm64 executable")
    run("codesign", "--verify", "--deep", "--strict", app)


def verify_image(image, volume, stage, app):
    run("hdiutil", "verify", image)
    with mounted(image, volume, readonly=True):
        check({p.name for p in volume.iterdir() if not p.name.startswith(".")} == set(POSITIONS),
              "Unexpected Finder items")
        check(os.readlink(volume / "Applications") == "/Applications", "Invalid installation link")
        with DSStore.open(str(volume / ".DS_Store"), "r") as store:
            for item, point in POSITIONS.items():
                check(tuple(store[item]["Iloc"]) == point, "Unexpected icon location")
            alias = Alias.from_bytes(store["."]["icvp"]["backgroundImageAlias"])
            check(alias.target.cnid == (volume / BACKGROUND).stat().st_ino and
                  alias.target.posix_path == "/" + BACKGROUND and
                  alias.volume.posix_path == "/Volumes/" + alias.volume.name,
                  "Invalid Finder background reference")
        installed = stage / APP
        run("ditto", volume / APP, installed)
        run("diff", "-qr", app, installed)
        verify_app(installed)


def build(output):
    metadata = plistlib.loads((ROOT / "Scripts/Info.plist").read_bytes())
    version = metadata["CFBundleShortVersionString"]
    check(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version), "Invalid version")
    filename = f"TokenMeow-{version}-macOS-arm64.dmg"
    volume_name = f"TokenMeow {version}"
    output.mkdir(parents=True, exist_ok=True)
    for name in (filename, filename + ".sha256"):
        check(not os.path.lexists(output / name), "Output already exists: " + name)

    run("./Scripts/build-app.sh")
    app = ROOT / "Build" / APP
    verify_app(app)
    stage = Path(tempfile.mkdtemp(prefix=".tokenmeow-", dir=output))
    volume = stage / "mount"
    try:
        writable = stage / "work.dmg"
        image = stage / filename
        run("hdiutil", "create", "-size", "32m", "-fs", "HFS+", "-volname", volume_name,
            "-nospotlight", "-type", "UDIF", writable)
        with mounted(writable, volume, readonly=False):
            run("ditto", "--norsrc", app, volume / APP)
            (volume / "Applications").symlink_to("/Applications")
            layout(volume, volume_name)
        run("hdiutil", "convert", writable, "-format", "UDZO", "-imagekey", "zlib-level=9", "-o", image)
        verify_image(image, volume, stage, app)
        checksum = stage / (filename + ".sha256")
        checksum.write_text(f"{hashlib.sha256(image.read_bytes()).hexdigest()}  {filename}\n")
        # Link verified files on the same filesystem, refusing to overwrite a previous release.
        os.link(image, output / image.name)
        try:
            os.link(checksum, output / checksum.name)
        except OSError:
            (output / image.name).unlink()
            raise
        print(output / image.name)
        print(output / checksum.name)
    finally:
        if not os.path.ismount(volume):
            shutil.rmtree(stage)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path, help="directory for the DMG and its SHA-256 checksum")
    os.umask(0o022)
    build(parser.parse_args().output.resolve())
