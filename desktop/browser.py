"""One fixed launch request. No model values enter native command lines."""

import ctypes as c
import os
import shutil
import sys
from pathlib import PureWindowsPath

_WINDOWS = {
    "chrome.exe",
    "msedge.exe",
    "firefox.exe",
    "brave.exe",
    "opera.exe",
    "vivaldi.exe",
}
_LINUX = {
    "firefox",
    "firefox-esr",
    "google-chrome",
    "google-chrome-stable",
    "chromium",
    "chromium-browser",
    "brave-browser",
    "vivaldi",
    "vivaldi-stable",
    "microsoft-edge",
    "microsoft-edge-stable",
    "epiphany",
}
_SEARCH = "/usr/bin:/usr/local/bin:/snap/bin:/opt/google/chrome:/opt/microsoft/msedge:/opt/brave.com/brave"


def _windows_browser():
    from ctypes import wintypes as w

    query = c.WinDLL("shlwapi.dll", winmode=0x800).AssocQueryStringW
    query.argtypes = [
        w.DWORD,
        w.DWORD,
        w.LPCWSTR,
        w.LPCWSTR,
        w.LPWSTR,
        c.POINTER(w.DWORD),
    ]
    path = c.create_unicode_buffer(32768)
    length = w.DWORD(len(path))
    # ASSOCF_IS_PROTOCOL, ASSOCSTR_EXECUTABLE. Never interpret a command template.
    if query(0x1000, 2, "https", "open", path, c.byref(length)) != 0:
        return None
    exe = PureWindowsPath(path.value)
    if not exe.is_absolute() or len(exe.drive) != 2 or exe.name.lower() not in _WINDOWS:
        return None
    return str(exe)


def _linux_browser():
    # Resolve the HTTPS association without reading BROWSER, parsing Exec=
    # command lines or calling xdg-open on the unsupported about: URI scheme.
    gio = c.CDLL("libgio-2.0.so.0")
    gio.g_app_info_get_default_for_uri_scheme.argtypes = [c.c_char_p]
    gio.g_app_info_get_default_for_uri_scheme.restype = c.c_void_p
    gio.g_app_info_get_executable.argtypes = [c.c_void_p]
    gio.g_app_info_get_executable.restype = c.c_char_p
    gio.g_object_unref.argtypes = [c.c_void_p]
    gio.g_object_unref.restype = None
    app = gio.g_app_info_get_default_for_uri_scheme(b"https")
    if not app:
        return None
    try:
        path = os.fsdecode(gio.g_app_info_get_executable(app) or b"")
    finally:
        gio.g_object_unref(app)
    directory, name = os.path.split(path)
    if name not in _LINUX or (directory and directory not in _SEARCH.split(":")):
        return None
    return shutil.which(path, path=_SEARCH)


def open_browser(cancelled) -> bool:
    """Return whether the OS accepted the request, never whether a tab appeared."""
    try:
        if sys.platform == "win32":
            from ctypes import wintypes as w

            path = _windows_browser()
            if not path:
                return False
            launch = c.WinDLL("shell32.dll", winmode=0x800).ShellExecuteW
            launch.argtypes = [
                w.HWND,
                w.LPCWSTR,
                w.LPCWSTR,
                w.LPCWSTR,
                w.LPCWSTR,
                c.c_int,
            ]
            launch.restype = c.c_ssize_t
            return (
                not cancelled.is_set()
                and launch(None, "open", path, "about:blank", None, 1) > 32
            )
        if sys.platform == "linux":
            from PySide6.QtCore import QProcess, QProcessEnvironment

            path = _linux_browser()
            if not path:
                return False
            proc = QProcess()
            proc.setProgram(path)
            proc.setArguments(["about:blank"])
            env = QProcessEnvironment.systemEnvironment()
            # Do not inject PyInstaller's bundled shared objects into the browser.
            if getattr(sys, "frozen", False):
                env.remove("LD_LIBRARY_PATH")
                if env.contains("LD_LIBRARY_PATH_ORIG"):
                    env.insert("LD_LIBRARY_PATH", env.value("LD_LIBRARY_PATH_ORIG"))
            env.remove("BROWSER")
            env.remove("OPENAI_API_KEY")
            proc.setProcessEnvironment(env)
            if cancelled.is_set():
                return False
            started, _ = proc.startDetached()
            return started
    except (OSError, AttributeError, c.ArgumentError):
        return False
    return False
