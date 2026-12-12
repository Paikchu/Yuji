#!/usr/bin/env python3
"""Build the private arm64 interpreter from hash-checked upstream distributions."""
import hashlib
import plistlib
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

PYTHON = (
    "https://releases.astral.sh/github/python-build-standalone/releases/download/20261021/"
    "cpython-3.13.17%2B20261021-aarch64-apple-darwin-pgo%2Blto-full.tar.zst",
    "3ccb423f96990a6ac6a10e23052ba6c70144117559af097cd0c0305939dc015b",
)
PILLOW = (
    "https://files.pythonhosted.org/packages/98/c8/ccede3dcc4f274b80fb49199eed1ef34ba05566c8b71976b9d1f111da2e3/"
    "pillow-13.0.0-cp313-cp313-macosx_11_0_arm64.whl",
    "f11a3c1358bb3c68012a7b1f41b223c3db9f7bfde90b481df028cfe1c3363313",
)


def download(cache, url, sha):
    dest = cache / url.rsplit("/", 1)[1]
    if dest.is_file() and hashlib.sha256(dest.read_bytes()).hexdigest() == sha:
        return dest
    with tempfile.TemporaryDirectory(dir=cache) as scratch:
        tmp = Path(scratch) / "download"
        subprocess.run(["curl", "-fLsS", "--proto", "=https", "--retry", "3", "--max-time", "300",
                        "-o", str(tmp), url], check=True)
        if hashlib.sha256(tmp.read_bytes()).hexdigest() != sha:
            raise SystemExit(f"Incorrect SHA-256: {dest.name}")
        tmp.replace(dest)
    return dest


def build(app, cache):
    cache.mkdir(exist_ok=True, parents=True)
    archive = download(cache, *PYTHON)
    wheel = download(cache, *PILLOW)
    helper = app / "Contents/Helpers/YujiPython.app"
    helper.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=cache) as scratch:
        temp = Path(scratch)
        subprocess.run(["/usr/bin/tar", "-xf", str(archive), "-C", scratch,
                        "python/install/bin/python3.13", "python/install/lib/python3.13",
                        "python/licenses"], check=True)
        install = temp / "python/install"
        stdlib = install / "lib/python3.13"
        contents = temp / "YujiPython.app/Contents"
        frameworks = contents / "Frameworks"
        resources = contents / "Resources"
        for folder in (frameworks, resources / "lib", contents / "MacOS"):
            folder.mkdir(exist_ok=True, parents=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "local.yuji.voice.python",
            "CFBundleName": "YujiPython", "CFBundleExecutable": "YujiPython",
            "CFBundlePackageType": "APPL", "CFBundleVersion": "3.13.17",
            "CFBundleShortVersionString": "3.13.17", "LSMinimumSystemVersion": "15.0",
            "LSBackgroundOnly": True,
        }))
        exe = contents / "MacOS/YujiPython"
        shutil.copy(install / "bin/python3.13", exe)
        subprocess.run(["/usr/bin/strip", "-S", str(exe)], check=True)
        # This build links the interpreter and most extensions statically, including zlib.
        # Keep pure Python in a read-only ZIP and native modules in a signed code directory.
        skip = {"site-packages", "test", "tests", "idlelib", "tkinter", "turtledemo",
                "ensurepip", "venv", "__pycache__", "lib-dynload"}
        for module in (stdlib / "lib-dynload").glob("_dbm.*.so"):
            shutil.copy(module, frameworks)
        with zipfile.ZipFile(wheel) as pil, zipfile.ZipFile(
            resources / "lib/python313.zip", "w", zipfile.ZIP_DEFLATED, compresslevel=9
        ) as library:
            for name in ("yuji_progress.py", "yuji_packages.py"):
                library.write(Path(__file__).resolve().parents[1] / "Support" / name, name)
            for src in sorted(stdlib.rglob("*.py")):
                rel = src.relative_to(stdlib)
                if not skip.intersection(rel.parts) and rel.name != "turtle.py":
                    library.write(src, rel.as_posix())
            for name in sorted(pil.namelist()):
                if name.startswith("PIL/") and name.endswith(".py"):
                    library.writestr(zipfile.ZipInfo(name), pil.read(name), zipfile.ZIP_DEFLATED)
                if name.startswith("PIL/") and name.endswith((".so", ".dylib")) and "_imagingtk." not in name:
                    dest = frameworks / Path(name).name
                    dest.write_bytes(pil.read(name))
                    dest.chmod(0o755)
            (resources / "Pillow-LICENSE.txt").write_bytes(pil.read("pillow-13.0.0.dist-info/licenses/LICENSE"))
        shutil.copytree(temp / "python/licenses", resources / "Python-Licenses")
        # Pillow wheels nest libs in .dylibs. Flatten them before signing, preserve relative loads.
        for binary in [exe, *sorted(frameworks.iterdir())]:
            # Xcode 26 treats every argument after -verify_arch as an architecture.
            subprocess.run(["/usr/bin/lipo", str(binary), "-verify_arch", "arm64"], check=True)
            loads = subprocess.check_output(["otool", "-L", str(binary)], text=True).splitlines()[1:]
            edits = []
            if binary.suffix == ".dylib":
                # The first entry is the library's own install ID, not a dependency.
                loads = loads[1:]
                edits = ["-id", "@loader_path/" + binary.name]
            for line in loads:
                dep = line.strip().split(" (compatibility", 1)[0]
                if dep.startswith(("/usr/lib/", "/System/Library/")):
                    continue
                if not dep.startswith("@loader_path/") or not (frameworks / Path(dep).name).is_file():
                    raise SystemExit(f"External dependency in {binary.name}: {dep}")
                new = "@loader_path/" + Path(dep).name
                if dep != new:
                    edits.extend(["-change", dep, new])
            if edits:
                subprocess.run(["install_name_tool", *edits, str(binary)], check=True)
        if helper.exists():
            shutil.rmtree(helper)
        shutil.move(str(contents.parent), helper)


if __name__ == "__main__":
    build(Path(sys.argv[1]).resolve(strict=True), Path(sys.argv[2]).resolve())
