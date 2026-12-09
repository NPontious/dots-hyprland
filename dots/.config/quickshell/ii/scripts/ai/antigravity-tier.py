#!/usr/bin/env python3
from contextlib import contextmanager
import json
import os
import re
import secrets
import shutil
import signal
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request

CACHE_DIR = os.path.expanduser("~/.cache/quickshell")
CACHE_FILE = os.path.join(CACHE_DIR, "antigravity_tier.json")
CACHE_TTL_SECS = 86400  # 24 hours
GET_USER_STATUS_PATH = "/exa.language_server_pb.LanguageServerService/GetUserStatus"
_BROWSER_STUBS = ("xdg-open", "gio", "sensible-browser", "x-www-browser")


def get_agy_bin():
    """Return the path to the Antigravity CLI binary, or None if unavailable."""
    candidates = [
        shutil.which("agy"),
        os.path.expanduser("~/.local/bin/agy"),
    ]
    for candidate in candidates:
        if candidate and os.path.exists(candidate) and os.access(candidate, os.X_OK):
            return candidate
    return None


def get_token_file_path():
    """Return the path where the Antigravity CLI stores OAuth credentials."""
    app_data_dir = os.environ.get("JETSKI_APP_DATA_DIR") or os.path.expanduser(
        "~/.gemini/antigravity-cli"
    )
    return os.path.join(app_data_dir, "antigravity-oauth-token")


def read_stored_auth():
    """Inspect the Antigravity CLI OAuth token file without invoking agy."""
    token_path = get_token_file_path()
    if not os.path.exists(token_path):
        return False, ""
    try:
        with open(token_path, "r", encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError):
        return False, ""

    if not isinstance(data, dict):
        return False, ""

    token = data.get("token")
    has_token = (
        isinstance(token, dict)
        and bool(token.get("access_token") or token.get("refresh_token"))
    ) or bool(data.get("access_token") or data.get("refresh_token"))
    email = data.get("id_token_email")
    email_str = email.strip() if isinstance(email, str) else ""
    return has_token, (email_str if has_token else "")


def has_env_auth():
    """Return True when ADC or API key authentication env vars are configured."""
    return bool(
        os.environ.get("AGY_ADC_AUTH")
        or os.environ.get("GEMINI_API_KEY")
        or os.environ.get("GOOGLE_APPLICATION_CREDENTIALS")
    )


def has_keyring_service():
    """Check whether org.freedesktop.secrets is active or activatable on D-Bus."""
    if not os.environ.get("DBUS_SESSION_BUS_ADDRESS"):
        return False

    dbus_send = shutil.which("dbus-send")
    if dbus_send:
        for method in ("NameHasOwner", "ListActivatableNames"):
            args = [
                dbus_send,
                "--session",
                "--dest=org.freedesktop.DBus",
                "--type=method_call",
                "--print-reply",
                "/org/freedesktop/DBus",
                f"org.freedesktop.DBus.{method}",
            ]
            if method == "NameHasOwner":
                args.append("string:org.freedesktop.secrets")
            try:
                res = subprocess.run(
                    args,
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                    text=True,
                    timeout=1,
                )
            except (OSError, subprocess.SubprocessError):
                return True
            if res.returncode == 0 and (
                (method == "NameHasOwner" and "boolean true" in res.stdout)
                or (
                    method == "ListActivatableNames"
                    and '"org.freedesktop.secrets"' in res.stdout
                )
            ):
                return True
        return False

    # Cannot verify D-Bus cleanly; allow fallback to non-interactive `agy models`.
    return True


@contextmanager
def browser_blocked_env(extra_env=None):
    """Build an environment where `agy` cannot launch a browser window or tab."""
    with tempfile.TemporaryDirectory(prefix="agy-safe-") as tmpdir:
        safe_bin = os.path.join(tmpdir, "bin")
        os.makedirs(safe_bin, exist_ok=True)
        for name in _BROWSER_STUBS:
            stub_path = os.path.join(safe_bin, name)
            with open(stub_path, "w", encoding="utf-8") as f:
                f.write("#!/bin/sh\nexit 1\n")
            os.chmod(stub_path, 0o755)

        env = os.environ.copy()
        env["PATH"] = f"{safe_bin}:{env.get('PATH', '')}"
        env["BROWSER"] = "/bin/false"
        if extra_env:
            env.update(extra_env)
        yield tmpdir, env


def is_signed_in(agy_bin):
    """Check whether `agy` has credentials without ever triggering OAuth browser flows.

    Returns (signed_in, email, definitely_signed_out).
    """
    if not agy_bin:
        return False, "", False

    has_token, email = read_stored_auth()
    if has_token or has_env_auth():
        return True, email, False

    # Without an OAuth token file and without a session keyring daemon, agy cannot
    # authenticate silently; avoid spawning the CLI at all.
    if not has_keyring_service():
        return False, "", True

    # Keyring is active on this desktop; `agy models` checks keyring auth and exits
    # non-zero without launching a browser when signed out.
    with browser_blocked_env() as (_, env):
        process = None
        try:
            process = subprocess.Popen(
                [agy_bin, "models"],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                start_new_session=True,
                env=env,
            )
            _, stderr = process.communicate(timeout=5)
            if process.returncode == 0:
                return True, "", False
            if "sign in" in (stderr or "").lower():
                return False, "", True
        except (OSError, subprocess.SubprocessError):
            pass
        finally:
            if process:
                stop_process_group(process)
    return False, "", False


def get_cached_info():
    if os.path.exists(CACHE_FILE):
        try:
            mtime = os.path.getmtime(CACHE_FILE)
            if time.time() - mtime < CACHE_TTL_SECS:
                with open(CACHE_FILE, "r", encoding="utf-8") as f:
                    data = json.load(f)
                    # "Consumer" was the old banner-scraper fallback, not a
                    # confirmed subscription tier. Do not preserve it for a day.
                    if data and data.get("tier") and data["tier"] != "Consumer":
                        return data
        except Exception:
            pass
    return None


def clear_cached_info():
    try:
        os.remove(CACHE_FILE)
    except OSError:
        pass


def save_cached_info(email, tier):
    os.makedirs(CACHE_DIR, exist_ok=True)
    result = {"email": email, "tier": tier}
    try:
        with open(CACHE_FILE, "w", encoding="utf-8") as f:
            json.dump(result, f)
    except OSError:
        pass
    return result


def first_string(data, *keys):
    """Return the first non-empty string from an Antigravity response object."""
    for key in keys:
        value = data.get(key) if isinstance(data, dict) else None
        if isinstance(value, str) and value.strip():
            return value.strip()
    return ""


def extract_account_info(payload):
    """Extract the human-facing plan, preferring the account's actual tier."""
    status = payload.get("userStatus", payload) if isinstance(payload, dict) else {}
    if not isinstance(status, dict):
        return "", ""

    # userTier is the subscription entitlement. planInfo is retained for older
    # servers where userTier is absent.
    tier = first_string(
        status.get("userTier", {}),
        "preferredName", "displayName", "name", "planDisplayName", "planName", "id",
    )
    if not tier:
        plan_status = status.get("planStatus", {})
        plan_info = plan_status.get("planInfo", {}) if isinstance(plan_status, dict) else {}
        tier = first_string(
            plan_info,
            "preferredName", "planDisplayName", "displayName", "productName", "planName", "name", "id",
        )
    return first_string(status, "email"), tier


def read_log_text(log_path):
    try:
        with open(log_path, "r", encoding="utf-8", errors="ignore") as f:
            return f.read()
    except OSError:
        return ""


def parse_https_port(log):
    # Current CLI builds log both HTTPS and HTTP listeners. GetUserStatus is
    # served on the HTTPS (gRPC-web) listener.
    match = re.search(r"random port at (\d+) for HTTPS", log)
    return int(match.group(1)) if match else None


def fetch_user_status(port, csrf_token):
    body = json.dumps({
        "metadata": {
            "ideName": "antigravity",
            "extensionName": "antigravity",
            "ideVersion": "unknown",
            "locale": "en",
        }
    }).encode("utf-8")
    request = urllib.request.Request(
        f"https://127.0.0.1:{port}{GET_USER_STATUS_PATH}",
        data=body,
        headers={
            "Content-Type": "application/json",
            "Connect-Protocol-Version": "1",
            "x-codeium-csrf-token": csrf_token,
        },
        method="POST",
    )
    # Bypass HTTP(S)_PROXY for loopback and allow the CLI's self-signed cert.
    context = ssl._create_unverified_context()
    opener = urllib.request.build_opener(
        urllib.request.ProxyHandler({}),
        urllib.request.HTTPSHandler(context=context),
    )
    with opener.open(request, timeout=1) as response:
        return json.load(response)


def stop_process_group(process):
    if process.poll() is not None:
        return
    try:
        os.killpg(process.pid, signal.SIGTERM)
        process.wait(timeout=1)
    except (OSError, subprocess.TimeoutExpired):
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except OSError:
            pass


def _drain_stream(stream, chunks, on_chunk=None):
    try:
        for line in iter(stream.readline, ""):
            chunks.append(line)
            if on_chunk:
                on_chunk(line)
    except Exception:
        pass
    finally:
        try:
            stream.close()
        except Exception:
            pass


def run_agy_usage(agy_bin, fetch_tier=True, wait_for_usage=True, timeout=15):
    """Run `agy -p /usage` safely with browser launching blocked and OAuth abort."""
    csrf_token = secrets.token_hex(16)
    email = ""
    tier = ""
    usage_data = None
    auth_failed = False
    network_error = False

    with browser_blocked_env({"ANTIGRAVITY_SERVER_CSRF_TOKEN": csrf_token}) as (
        tmpdir,
        env,
    ):
        log_path = os.path.join(tmpdir, "agy-probe.log")
        process = None
        stdout_chunks = []
        stderr_chunks = []
        auth_prompt_event = threading.Event()

        def on_stderr_line(line):
            if (
                "Authentication required" in line
                or "Waiting for authentication" in line
            ):
                auth_prompt_event.set()

        try:
            # Starting a short /usage request initializes the same local language
            # server that the Antigravity UI uses. Unlike the retired TUI banner,
            # GetUserStatus provides the actual subscription tier.
            process = subprocess.Popen(
                [agy_bin, "-p", "/usage", "--output-format", "json", "--log-file", log_path],
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                start_new_session=True,
                env=env,
            )
            t_out = threading.Thread(
                target=_drain_stream, args=(process.stdout, stdout_chunks), daemon=True
            )
            t_err = threading.Thread(
                target=_drain_stream,
                args=(process.stderr, stderr_chunks, on_stderr_line),
                daemon=True,
            )
            t_out.start()
            t_err.start()

            deadline = time.time() + timeout
            while time.time() < deadline:
                log = read_log_text(log_path)
                if (
                    auth_prompt_event.is_set()
                    or "Print mode: triggering interactive OAuth" in log
                    or "Print mode: silent auth failed" in log
                ):
                    if "token validation failed due to network error" in log:
                        network_error = True
                    else:
                        auth_failed = True
                    break

                if fetch_tier and not tier:
                    port = parse_https_port(log)
                    if port:
                        try:
                            email, tier = extract_account_info(
                                fetch_user_status(port, csrf_token)
                            )
                            if tier and not wait_for_usage:
                                break
                        except (OSError, ValueError, urllib.error.URLError, urllib.error.HTTPError):
                            pass

                if process.poll() is not None:
                    break
                time.sleep(0.08)

            stop_process_group(process)
            t_out.join(timeout=1)
            t_err.join(timeout=1)
        except (OSError, subprocess.SubprocessError):
            if process:
                stop_process_group(process)

    if auth_failed:
        clear_cached_info()
        return None, "", "", True, False

    if network_error:
        return None, email, tier, False, True

    stdout_text = "".join(stdout_chunks).strip()
    if stdout_text:
        try:
            usage_data = json.loads(stdout_text)
        except ValueError:
            usage_data = None

    if fetch_tier and tier:
        save_cached_info(email, tier)

    return usage_data, email, tier, False, False


def fetch_from_cli(agy_bin=None):
    agy_bin = agy_bin or get_agy_bin()
    signed_in, _, definitely_signed_out = is_signed_in(agy_bin)
    if not signed_in:
        if definitely_signed_out:
            clear_cached_info()
        return {"email": "", "tier": ""}

    _, email, tier, auth_failed, _ = run_agy_usage(
        agy_bin, fetch_tier=True, wait_for_usage=False, timeout=8
    )
    if auth_failed:
        return {"email": "", "tier": ""}
    if tier:
        return {"email": email, "tier": tier}
    return {"email": email, "tier": ""}


def main():
    agy_bin = get_agy_bin()
    signed_in, _, definitely_signed_out = is_signed_in(agy_bin)
    if not signed_in:
        if definitely_signed_out:
            clear_cached_info()
        print(json.dumps({"email": "", "tier": ""}))
        return

    force_refresh = "--refresh" in sys.argv
    if not force_refresh:
        cached = get_cached_info()
        if cached:
            print(json.dumps(cached))
            return

    info = fetch_from_cli(agy_bin)
    print(json.dumps(info))


if __name__ == "__main__":
    main()
