"""Build the native Windows or Linux app from the frozen desktop environment."""

import os
import platform
import shutil
import subprocess
import sys
import sysconfig
from pathlib import Path

ROOT = Path(__file__).resolve().parent
DIST = ROOT / "dist"
NAME = "Scubadive"


def main() -> None:
    if sys.platform not in ("win32", "linux"):
        raise SystemExit(
            "Build on Windows or Linux. The Mac app uses mac/Menu/build.sh."
        )
    windows = sys.platform == "win32"
    backend = "win32" if windows else "xorg"
    hidden = [
        f"pynput.keyboard._{backend}",
        f"pynput.mouse._{backend}",
        f"pynput._util.{backend}",
        "sounddevice",  # The PyInstaller sounddevice hook collects PortAudio.
        "_sounddevice",
        "_cffi_backend",
    ]
    collect = ["mss.windows" if windows else "mss.linux"]
    if windows:
        hidden += ["pynput._util.win32_vks", "_sounddevice_data"]
    else:
        hidden += ["pynput._util.xorg_keysyms", "Xlib.ext.screensaver"]
        # python-xlib loads extensions, keyboard maps and transports by name.
        collect += ["Xlib.ext", "Xlib.keysymdef", "Xlib.support"]

    # Analyze pynput without probing an actual display. This affects the build
    # subprocess only. The installed app chooses its platform backend normally.
    subprocess.run(
        [
            sys.executable,
            "-m",
            "PyInstaller",
            "--name",
            NAME,
            "--onedir",
            "--windowed",
            "--noconfirm",
            "--noupx",
            "--add-data",
            f"{ROOT.parent / 'web/shots/badge.png'}:.",
            *(["--icon", str(ROOT.parent / "web/shots/badge.png")] if windows else []),
            "--specpath",
            "build",
            *(f"--hidden-import={module}" for module in hidden),
            *(f"--collect-submodules={module}" for module in collect),
            "main.py",
        ],
        env={**os.environ, "PYNPUT_BACKEND": "dummy"},
        cwd=ROOT,
        check=True,
    )
    bundle = DIST / NAME
    library = "libportaudio.so.2"
    if windows:
        suffix = (
            "arm64"
            if "arm64" in sysconfig.get_platform()
            else platform.architecture()[0]
        )
        library = f"libportaudio{suffix}.dll"
    if not any(path.is_file() for path in bundle.rglob(library)):
        raise SystemExit(
            f"Missing {library}. Install libportaudio2 on Linux or the sounddevice wheel on Windows."
        )

    arch = platform.machine().lower()
    if arch in ("amd64", "x86_64"):
        arch = "x64"
    # Preserve executable permissions and symlinks in the Linux artifact.
    archive = shutil.make_archive(
        str(DIST / f"{NAME}-{platform.system()}-{arch}"),
        "zip" if windows else "gztar",
        root_dir=DIST,
        base_dir=NAME,
    )
    print(archive)


if __name__ == "__main__":
    main()
