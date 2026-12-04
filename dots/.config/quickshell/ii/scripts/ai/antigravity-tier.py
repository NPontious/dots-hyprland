#!/usr/bin/env python3
import json
import os
import re
import signal
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.request

CACHE_DIR = os.path.expanduser("~/.cache/quickshell")
CACHE_FILE = os.path.join(CACHE_DIR, "antigravity_tier.json")
CACHE_TTL_SECS = 86400  # 24 hours
GET_USER_STATUS_PATH = "/exa.language_server_pb.LanguageServerService/GetUserStatus"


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


def read_https_port(log_path):
    try:
        with open(log_path, "r", encoding="utf-8", errors="ignore") as f:
            log = f.read()
    except OSError:
        return None

    # Current CLI builds log both HTTPS and HTTP listeners. GetUserStatus is
    # served on the HTTPS (gRPC-web) listener.
    match = re.search(r"random port at (\d+) for HTTPS", log)
    return int(match.group(1)) if match else None


def fetch_user_status(port):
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
        },
        method="POST",
    )
    # The CLI's loopback server uses a self-signed certificate.
    context = ssl._create_unverified_context()
    with urllib.request.urlopen(request, timeout=1, context=context) as response:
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


def fetch_from_cli():
    os.makedirs(CACHE_DIR, exist_ok=True)
    log_path = os.path.join(CACHE_DIR, "antigravity-tier-probe.log")
    try:
        os.remove(log_path)
    except FileNotFoundError:
        pass

    process = None
    email = ""
    tier = ""
    try:
        # Starting a short /usage request initializes the same local language
        # server that the Antigravity UI uses. Unlike the retired TUI banner,
        # GetUserStatus provides the actual subscription tier.
        process = subprocess.Popen(
            ["agy", "-p", "/usage", "--output-format", "json", "--log-file", log_path],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        deadline = time.time() + 8
        while time.time() < deadline and process.poll() is None:
            port = read_https_port(log_path)
            if port:
                try:
                    email, tier = extract_account_info(fetch_user_status(port))
                    if tier:
                        break
                except (OSError, ValueError, urllib.error.URLError, urllib.error.HTTPError):
                    pass
            time.sleep(0.15)
    except (OSError, subprocess.SubprocessError):
        pass
    finally:
        if process:
            stop_process_group(process)

    result = {"email": email, "tier": tier}
    try:
        with open(CACHE_FILE, "w", encoding="utf-8") as f:
            json.dump(result, f)
    except OSError:
        pass
    return result


def main():
    force_refresh = "--refresh" in sys.argv
    if not force_refresh:
        cached = get_cached_info()
        if cached:
            print(json.dumps(cached))
            return

    info = fetch_from_cli()
    print(json.dumps(info))


if __name__ == "__main__":
    main()
