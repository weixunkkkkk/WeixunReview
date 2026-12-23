"""Build an optional decoder using the local FFmpeg development headers.
Copy its dylib closure into this app only. Never edit a Homebrew binary.
"""
from pathlib import Path
import os
import shutil
import subprocess
import sys

src = Path(__file__).resolve().parents[1]
def run(*args):
    subprocess.run([str(v) for v in args], check=True)

def links(path):
    report = subprocess.check_output(["otool", "-L", path], text=True)
    return [line.strip().split(" (compatibility")[0] for line in report.splitlines()[1:]]

def build(app):
    brew = Path(os.environ.get("HOMEBREW_PREFIX", "/opt/homebrew" if os.uname().machine=="arm64" else "/usr/local"))
    ff = brew / "opt/ffmpeg"
    if not (ff/"include/libavcodec/avcodec.h").exists():
        raise SystemExit("请先安装本机构建依赖 FFmpeg 9")
    dest = app / "Contents/Frameworks"
    legal = app / "Contents/Resources/Licenses"
    legal.mkdir(parents=True, exist_ok=True)
    decoder = dest / "ReviewDecoder.dylib"
    run("xcrun", "clang", "-dynamiclib", "-O2", "-fobjc-arc", "-Wall", "-mmacosx-version-min=14.0",
        "-Wl,-headerpad_max_install_names", "-Wl,-install_name,@loader_path/ReviewDecoder.dylib",
        src/"Decoder/Reader.m", "-I"+str(ff/"include"), "-L"+str(ff/"lib"),
        "-lavformat","-lavcodec","-lavutil","-lswresample","-lswscale",
        "-framework","Foundation","-framework","CoreMedia","-framework","CoreVideo",
        "-framework","AudioToolbox","-o",decoder)
    copied = {}
    def relocate(path):
        changes = ["-id", "@loader_path/"+path.name]
        # The first entry in otool -L is the library's own install name.
        for dep in links(path)[1:]:
            if dep.startswith(("/usr/lib/", "/System/Library/")):
                continue
            original = Path(dep).resolve(strict=True)
            if not original.is_relative_to(brew/"Cellar") or not original.name.endswith(".dylib"):
                raise ValueError("Unexpected dependency "+dep)
            if original not in copied:
                local = dest/original.name
                if local.exists():
                    raise ValueError("Duplicate dependency "+local.name)
                copied[original] = local
                shutil.copyfile(original, local)
                local.chmod(0o755)
                relocate(local)
            changes.extend(["-change", dep, "@loader_path/"+copied[original].name])
        run("install_name_tool", *changes, path)
    relocate(decoder)
    for so in [decoder, *copied.values()]:
        for name in links(so):
            if name.startswith(("/usr/lib/", "/System/Library/")): continue
            if not name.startswith("@loader_path/") or not (dest/Path(name).name).is_file():
                raise ValueError("Unresolved dependency "+name)
    builds = sorted({p.relative_to(brew/"Cellar").parts[:2] for p in copied})
    (legal/"Builds.txt").write_text("".join(f"{name} {version}\n" for name,version in builds))
    for name,version in builds:
        root = brew/"Cellar"/name/version
        for file in root.iterdir():
            if file.is_file() and file.name.upper().startswith(("LICENSE","COPYING","COPYRIGHT","NOTICE")):
                shutil.copyfile(file, legal/(name+"-"+file.name))
    print("Embedded decoder with",len(copied),"runtime libraries. Native launch uses no FFmpeg link.")

if __name__=="__main__":
    build(Path(sys.argv[1]))
