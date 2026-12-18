"""Opt-in local credentials. No fallback to application files or settings."""

import ctypes as c
import os
import subprocess
import sys

_TARGET = "dev.scubadive.live.openai"
_MAX_BYTES = 1024
_GENERIC = 1  # CRED_TYPE_GENERIC
_LOCAL = 2  # CRED_PERSIST_LOCAL_MACHINE, current user, no roaming
_ERROR = "Could not access the saved API key. Check your system credential store."


class _Credential(c.Structure):
    """CREDENTIALW, including the two 32-bit words in FILETIME."""

    _fields_ = [
        ("Flags", c.c_uint32),
        ("Type", c.c_uint32),
        ("TargetName", c.c_wchar_p),
        ("Comment", c.c_wchar_p),
        ("LastWritten", c.c_uint32 * 2),
        ("CredentialBlobSize", c.c_uint32),
        ("CredentialBlob", c.c_void_p),
        ("Persist", c.c_uint32),
        ("AttributeCount", c.c_uint32),
        ("Attributes", c.c_void_p),
        ("TargetAlias", c.c_wchar_p),
        ("UserName", c.c_wchar_p),
    ]


def _win_api():
    api = c.WinDLL("Advapi32.dll", winmode=0x800)  # LOAD_LIBRARY_SEARCH_SYSTEM32
    pointer = c.POINTER(_Credential)
    arguments = [c.c_wchar_p, c.c_uint32, c.c_uint32]
    api.CredReadW.argtypes = [*arguments, c.POINTER(pointer)]
    api.CredWriteW.argtypes = [pointer, c.c_uint32]
    api.CredDeleteW.argtypes = arguments
    for func in (api.CredReadW, api.CredWriteW, api.CredDeleteW):
        func.restype = c.c_int
    api.CredFree.argtypes = [c.c_void_p]
    api.CredFree.restype = None
    return api


def _windows(action, data):
    api = _win_api()
    if action == "store":
        blob = c.create_string_buffer(data, len(data))
        entry = _Credential(
            Type=_GENERIC,
            TargetName=_TARGET,
            UserName="Scubadive",
            CredentialBlobSize=len(data),
            CredentialBlob=c.addressof(blob),
            Persist=_LOCAL,
        )
        try:
            if not api.CredWriteW(c.byref(entry), 0):
                raise RuntimeError(_ERROR)
        finally:
            c.memset(blob, 0, len(data))
    elif action == "clear":
        if not api.CredDeleteW(_TARGET, _GENERIC, 0):
            raise RuntimeError(_ERROR)
    else:
        pointer = c.POINTER(_Credential)()
        if not api.CredReadW(_TARGET, _GENERIC, 0, c.byref(pointer)) or not pointer:
            raise RuntimeError(_ERROR)
        try:
            size = pointer.contents.CredentialBlobSize
            blob = pointer.contents.CredentialBlob
            if not blob or not 1 <= size <= _MAX_BYTES:
                raise RuntimeError(_ERROR)
            try:
                return c.string_at(blob, size)
            finally:
                c.memset(blob, 0, size)
        finally:
            api.CredFree(pointer)
    return b""


def _linux(action, data):
    # Use the system executable and its system libraries, even from PyInstaller.
    # No key in process arguments, inherited environment or error reports.
    environment = {
        name: os.environ[name]
        for name in (
            "DBUS_SESSION_BUS_ADDRESS",
            "XDG_RUNTIME_DIR",
            "HOME",
            "LANG",
            "DISPLAY",
        )
        if name in os.environ
    }
    command = ["/usr/bin/secret-tool", action]
    if action == "store":
        command.append("--label=Scubadive Live API key")
    command.extend(["application", _TARGET, "account", "default"])
    try:
        result = subprocess.run(
            command,
            input=data,
            stdout=subprocess.PIPE if action == "lookup" else subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=30,
            env=environment,
            check=False,
        )
    except FileNotFoundError:
        raise RuntimeError(
            "Install libsecret-tools and enable a Secret Service keyring."
        ) from None
    if result.returncode:
        raise RuntimeError(_ERROR)
    return result.stdout or b""


def _access(action, data=b""):
    try:
        if sys.platform == "win32":
            return _windows(action, data)
        if sys.platform == "linux":
            return _linux(action, data)
    except (OSError, subprocess.SubprocessError, c.ArgumentError):
        raise RuntimeError(_ERROR) from None
    raise RuntimeError("No supported credential store on this system.")


def _validate(key):
    if (
        not isinstance(key, str)
        or not 1 <= len(key) <= _MAX_BYTES
        or not key.isascii()
        or not key.isprintable()
        or " " in key
    ):
        raise RuntimeError("Missing or invalid API key.")
    return key


def save(key: str) -> None:
    _access("store", _validate(key).encode("ascii"))


def load() -> str:
    try:
        return _validate(_access("lookup").decode("ascii"))
    except UnicodeDecodeError:
        raise RuntimeError(_ERROR) from None


def forget() -> None:
    _access("clear")
