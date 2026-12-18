"""No system credential-store calls. Fake the native boundaries on every platform."""

import ctypes as c
import subprocess
from types import SimpleNamespace
from unittest.mock import Mock, call

import pytest

import vault

MARKER = "offline-placeholder"


@pytest.fixture(autouse=True)
def backends(monkeypatch):
    process = Mock(return_value=SimpleNamespace(returncode=0, stdout=b""))
    library = Mock()
    monkeypatch.setattr(vault, "sys", SimpleNamespace(platform="linux"))
    monkeypatch.setattr(vault.subprocess, "run", process)
    monkeypatch.setattr(vault.c, "WinDLL", library, raising=False)
    return process, library


def test_linux_fixed_program_stdin_only(monkeypatch, backends):
    process, library = backends
    monkeypatch.setenv("OPENAI_API_KEY", MARKER)
    monkeypatch.setenv("LD_LIBRARY_PATH", "/fixture")
    vault.save(MARKER)
    process.return_value.stdout = MARKER.encode()
    assert vault.load() == MARKER
    vault.forget()
    assert process.call_count == 3
    for invocation, action in zip(
        process.call_args_list, ("store", "lookup", "clear"), strict=True
    ):
        args = invocation.args[0]
        assert args[:2] == ["/usr/bin/secret-tool", action]
        assert args[-4:] == ["application", vault._TARGET, "account", "default"]
        assert MARKER not in str(args) and MARKER not in str(invocation.kwargs["env"])
        assert "LD_LIBRARY_PATH" not in invocation.kwargs["env"]
        assert invocation.kwargs["input"] == (
            MARKER.encode() if action == "store" else b""
        )
        assert invocation.kwargs["stderr"] == subprocess.DEVNULL
        assert invocation.kwargs["timeout"] > 0
    library.assert_not_called()


@pytest.mark.parametrize(
    "failure",
    [OSError(MARKER), FileNotFoundError(), subprocess.TimeoutExpired(MARKER, 1), None],
)
def test_linux_errors_fail_closed(backends, failure):
    process, library = backends
    process.side_effect = failure
    process.return_value = SimpleNamespace(returncode=1, stdout=MARKER.encode())
    for action in (vault.load, vault.forget, lambda: vault.save(MARKER)):
        with pytest.raises(RuntimeError) as error:
            action()
        assert MARKER not in str(error.value)
    library.assert_not_called()


@pytest.mark.parametrize("invalid", ["", "a b", "line\nbreak", "a\0b", "é", "x" * 1025])
def test_invalid_values_rejected_before_save_and_after_load(backends, invalid):
    process, _ = backends
    with pytest.raises(RuntimeError):
        vault.save(invalid)
    process.assert_not_called()
    process.return_value.stdout = invalid.encode()
    with pytest.raises(RuntimeError):
        vault.load()


def test_windows_round_trip_and_release(backends):
    process, library = backends
    vault.sys.platform = "win32"
    api = library.return_value
    target = vault._TARGET
    stored = []

    def store(pointer, flags):
        entry = c.cast(pointer, c.POINTER(vault._Credential)).contents
        assert flags == 0 and entry.Type == 1 and entry.Persist == 2
        assert entry.TargetName == target and MARKER not in entry.UserName
        stored.append(c.string_at(entry.CredentialBlob, entry.CredentialBlobSize))
        return 1

    api.CredWriteW.side_effect = store
    vault.save(MARKER)
    assert stored == [MARKER.encode()]
    blob = c.create_string_buffer(stored[0])
    entry = vault._Credential(
        CredentialBlobSize=len(stored[0]), CredentialBlob=c.addressof(blob)
    )

    def read(name, kind, flags, result):
        assert (name, kind, flags) == (target, 1, 0)
        c.cast(result, c.POINTER(c.POINTER(vault._Credential)))[0] = c.pointer(entry)
        return 1

    api.CredReadW.side_effect = read
    assert vault.load() == MARKER
    assert not any(blob.raw)
    api.CredFree.assert_called_once()
    entry.CredentialBlobSize = 100_000
    with pytest.raises(RuntimeError):
        vault.load()
    assert api.CredFree.call_count == 2
    vault.forget()
    api.CredDeleteW.assert_called_once_with(target, 1, 0)
    assert library.call_args_list == [call("Advapi32.dll", winmode=0x800)] * 4
    process.assert_not_called()


def test_windows_missing_or_access_denied(backends):
    process, library = backends
    vault.sys.platform = "win32"
    api = library.return_value
    api.CredReadW.return_value = api.CredWriteW.return_value = (
        api.CredDeleteW.return_value
    ) = 0
    for action in (vault.load, vault.forget, lambda: vault.save(MARKER)):
        with pytest.raises(RuntimeError):
            action()
    api.CredFree.assert_not_called()
    process.assert_not_called()


def test_unsupported_platform_never_uses_another_store(backends):
    vault.sys.platform = "other"
    for action in (vault.load, vault.forget, lambda: vault.save(MARKER)):
        with pytest.raises(RuntimeError):
            action()
    for backend in backends:
        backend.assert_not_called()
