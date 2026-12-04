"""No provider SDKs, disk token caches, shell evaluation or CLI command replay."""
from __future__ import annotations

import json
import math
import os
import re
import selectors
import signal
import subprocess
import sys
import time
from urllib.parse import urlsplit


class AuthError(Exception):
    """Only fixed, credential-free messages may cross this boundary."""


def _keys(value, allowed, required=()):
    if not isinstance(value, dict) or set(value) - set(allowed) or set(required) - set(value):
        raise AuthError("Invalid authentication configuration fields.")


def _number(value, low, high, integer=False):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        raise AuthError("Invalid authentication timing or retry setting.")
    if not low <= value <= high or (integer and not isinstance(value, int)):
        raise AuthError("Authentication timing or retry setting is outside its supported range.")
    return value


def _text(value):
    if not isinstance(value, str) or not value or "\0" in value:
        raise AuthError("A required authentication string is missing or invalid.")
    return value


def _executable(value):
    value = _text(value)
    if not os.path.isabs(value) or not os.path.isfile(value) or not os.access(value, os.X_OK):
        raise AuthError("An authentication executable is missing or not an absolute executable file.")
    return value


def _reference(value):
    _keys(value, {"file", "env"})
    if len(value) != 1:
        raise AuthError("Credentials require exactly one file or environment reference.")
    name = _text(next(iter(value.values())))
    if "file" in value and not os.path.isabs(name):
        raise AuthError("Credential file references must be absolute paths.")
    if "env" in value and not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name):
        raise AuthError("Invalid credential environment reference.")


def _read_reference(value):
    try:
        if "file" in value:
            with open(value["file"], "rb") as stream:
                data = stream.read(65537)
            if len(data) > 65536:
                raise ValueError()
            result = data.decode("utf-8")
            if result.endswith("\r\n"):
                result = result[:-2]
            elif result.endswith("\n"):
                result = result[:-1]
        else:
            result = os.environ[value["env"]]
        return _text(result)
    except (OSError, KeyError, ValueError):
        raise AuthError("A required credential reference could not be read.") from None


class Redactor:
    """Bounded streaming redaction, including matches split across pipe reads."""
    def __init__(self, secrets):
        secrets = sorted({s.encode("utf-8") for s in secrets if s}, key=len, reverse=True)
        self.pattern = re.compile(b"|".join(re.escape(s) for s in secrets)) if secrets else None
        self.keep = max(map(len, secrets), default=1) - 1
        self.pending = b""

    def feed(self, chunk, final=False):
        data = self.pending + chunk
        cut = len(data) if final else max(0, len(data) - self.keep)
        if self.pattern:
            for match in self.pattern.finditer(data):
                if match.start() < cut < match.end():
                    cut = match.start()
                    break
        result, self.pending = data[:cut], data[cut:]
        return self.pattern.sub(b"[REDACTED]", result) if self.pattern else result


def _kill(process):
    # Workloads run on Unix. Terminate the entire provider/CLI process group.
    try:
        os.killpg(process.pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    process.wait()


def _provider_process(command, request, timeout):
    try:
        with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.DEVNULL, start_new_session=True) as process:
            try:
                deadline = time.monotonic() + timeout
                output = bytearray()
                offset = 0
                with selectors.DefaultSelector() as selector:
                    os.set_blocking(process.stdin.fileno(), False)
                    os.set_blocking(process.stdout.fileno(), False)
                    selector.register(process.stdin, selectors.EVENT_WRITE)
                    selector.register(process.stdout, selectors.EVENT_READ)
                    while selector.get_map():
                        remaining = deadline - time.monotonic()
                        if remaining <= 0:
                            raise AuthError("Token provider timed out.")
                        for key, _ in selector.select(min(remaining, 0.1)):
                            if key.fileobj is process.stdin:
                                offset += os.write(process.stdin.fileno(), request[offset:offset+4096])
                                if offset == len(request):
                                    selector.unregister(process.stdin)
                                    process.stdin.close()
                            else:
                                chunk = os.read(process.stdout.fileno(), 65536)
                                output.extend(chunk)
                                if len(output) > 1048576:
                                    raise AuthError("Token provider response exceeds its size limit.")
                                if not chunk:
                                    selector.unregister(process.stdout)
                if process.wait(timeout=max(0, deadline-time.monotonic())) != 0:
                    raise AuthError("Token acquisition failed.")
                return bytes(output)
            except BaseException:
                _kill(process)
                raise
    except (OSError, subprocess.TimeoutExpired):
        raise AuthError("Token provider failed to start or timed out.") from None


class Runner:
    """Reuse one Runner between calls to cache tokens in memory only.

    command is an explicit command path, e.g. ('db', 'backup') or ('query',).
    Command options and positionals are separate so auth always precedes `--`.
    """
    def __init__(self, config, *, clock=time.time, monotonic=time.monotonic):
        _keys(config, {"version", "mode", "executables", "password", "provider", "refresh_margin_seconds", "command_timeout_seconds"},
              {"version", "mode", "executables"})
        if type(config["version"]) is not int or config["version"] != 1:
            raise AuthError("Unsupported authentication configuration version.")
        _keys(config["executables"], {"stardog", "stardog-admin"})
        if not config["executables"]:
            raise AuthError("At least one Stardog CLI executable is required.")
        self.executables = {k: _executable(v) for k, v in config["executables"].items()}
        self.mode = config["mode"]
        self.margin = _number(config.get("refresh_margin_seconds", 60), 0, 3600)
        self.command_timeout = _number(config.get("command_timeout_seconds", 3600), 1, 604800)
        self.provider = None
        self.password = None
        if self.mode == "password":
            if "provider" in config or "password" not in config:
                raise AuthError("Password mode requires password references and excludes a token provider.")
            _keys(config["password"], {"username", "password"}, {"username", "password"})
            for reference in config["password"].values():
                _reference(reference)
            self.password = config["password"]
        elif self.mode == "token":
            if "password" in config or "provider" not in config:
                raise AuthError("Token mode requires a provider and excludes password credentials.")
            p = config["provider"]
            _keys(p, {"command", "settings", "timeout_seconds", "attempts"}, {"command", "settings"})
            if not isinstance(p["command"], list) or not p["command"]:
                raise AuthError("A token provider requires an executable argument array.")
            self.provider_command = [_executable(p["command"][0]), *[_text(a) for a in p["command"][1:]]]
            if not isinstance(p["settings"], dict):
                raise AuthError("Provider settings must be an object.")
            # Freeze the provider request; never log settings or allow NaN JSON.
            try:
                self.request = json.dumps({"version": 1, "settings": p["settings"]}, allow_nan=False).encode()
            except (TypeError, ValueError):
                raise AuthError("Invalid token provider settings.") from None
            self.provider_timeout = _number(p.get("timeout_seconds", 30), 0.1, 120)
            self.attempts = _number(p.get("attempts", 1), 1, 3, integer=True)
            self.provider = p
        else:
            raise AuthError("Authentication mode must be password or token.")
        self.clock, self.monotonic = clock, monotonic
        self.token = None
        self.valid_until = 0

    @classmethod
    def from_file(cls, path):
        try:
            with open(path, encoding="utf-8") as stream:
                config = json.load(stream)
        except (OSError, ValueError):
            raise AuthError("Authentication configuration could not be read.") from None
        return cls(config)

    def _authentication(self):
        if self.password is not None:
            username = _read_reference(self.password["username"])
            password = _read_reference(self.password["password"])
            return ["-u", username, "-p", password], [username, password]
        if self.token is not None and self.monotonic() < self.valid_until:
            return ["--token", self.token], [self.token]
        # Expired credentials cannot be used after an acquisition failure.
        self.token = None
        self.valid_until = 0
        for _ in range(self.attempts):
            try:
                data = json.loads(_provider_process(self.provider_command, self.request, self.provider_timeout))
                _keys(data, {"version", "access_token", "expires_at"}, {"version", "access_token", "expires_at"})
                if type(data["version"]) is not int or data["version"] != 1:
                    raise AuthError("Unsupported token provider response version.")
                token = _text(data["access_token"])
                if len(token) > 65536 or re.search(r"\s", token):
                    raise AuthError("Invalid token provider response.")
                expires_at = _number(data["expires_at"], 1, 1e12)
                ttl = expires_at - self.clock() - self.margin
                if ttl <= 0:
                    raise AuthError("Provider token is expired or too close to expiry.")
                self.token = token
                self.valid_until = self.monotonic() + ttl
                return ["--token", token], [token]
            except (AuthError, ValueError, TypeError):
                continue
        raise AuthError("Token acquisition failed; no Stardog command was executed.")

    def run(self, tool, command, arguments=(), *, server, stdout=None, stderr=None):
        if tool not in self.executables:
            raise AuthError("The requested Stardog CLI is not configured.")
        if not isinstance(command, (tuple, list)) or not command or any(
            not isinstance(c, str) or not re.fullmatch(r"[a-z][a-z0-9-]*", c) for c in command
        ):
            raise AuthError("Use an explicit Stardog command path.")
        valid_path = len(command) == 2 if tool == "stardog-admin" else (
            command == ("query",) or command == ["query"] or
            (len(command) == 2 and command[0] in {"query", "data", "namespace", "tx", "test"})
        )
        if not valid_path:
            raise AuthError("Unsupported command path; supply both group and subcommand, or the default query command.")
        try:
            if not isinstance(server, str) or re.search(r"[\x00-\x20\x7f]", server):
                raise ValueError()
            endpoint = urlsplit(server)
            if endpoint.scheme not in {"http", "https"} or not endpoint.hostname or endpoint.username or endpoint.password or endpoint.query or endpoint.fragment:
                raise ValueError()
        except (ValueError, TypeError, AttributeError):
            raise AuthError("An explicit HTTP(S) Stardog server URL without embedded credentials is required.") from None
        if not isinstance(arguments, (tuple, list)) or any(not isinstance(a, str) or "\0" in a for a in arguments):
            raise AuthError("CLI arguments must be an array of strings.")
        reserved = {"--token", "-u", "--username", "-p", "--passwd", "--password", "-P", "--ask-password", "--krb5", "--krb5-disable-rdns", "--server"}
        for argument in arguments:
            if argument == "--":
                break
            if argument.split("=", 1)[0] in reserved or re.match(r"^-[upP].+", argument):
                raise AuthError("CLI arguments cannot override configured authentication or server selection.")
        auth, secrets = self._authentication()
        argv = [self.executables[tool], "--server", server, *command, *auth, *arguments]
        out = stdout if stdout is not None else sys.stdout.buffer
        err = stderr if stderr is not None else sys.stderr.buffer
        try:
            process = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                       stderr=subprocess.PIPE, start_new_session=True)
        except OSError:
            raise AuthError("Stardog CLI could not be started.") from None
        try:
            with selectors.DefaultSelector() as selector:
                for stream, target in ((process.stdout, out), (process.stderr, err)):
                    selector.register(stream, selectors.EVENT_READ, (target, Redactor(secrets)))
                deadline = self.monotonic() + self.command_timeout
                while selector.get_map():
                    remaining = deadline - self.monotonic()
                    if remaining <= 0:
                        _kill(process)
                        raise AuthError("Stardog command timed out; it was not retried. Its server-side outcome may be unknown.")
                    for key, _ in selector.select(min(remaining, 0.1)):
                        target, redactor = key.data
                        chunk = os.read(key.fileobj.fileno(), 65536)
                        target.write(redactor.feed(chunk, final=not chunk))
                        target.flush()
                        if not chunk:
                            selector.unregister(key.fileobj)
                remaining = deadline - self.monotonic()
                try:
                    code = process.wait(timeout=max(0, remaining))
                except subprocess.TimeoutExpired:
                    _kill(process)
                    raise AuthError("Stardog command timed out; it was not retried. Its server-side outcome may be unknown.") from None
            return code if code >= 0 else 128 - code
        except BaseException:
            _kill(process)
            raise
        finally:
            process.stdout.close()
            process.stderr.close()
