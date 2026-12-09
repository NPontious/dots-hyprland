#!/usr/bin/env python3
import importlib.util
import json
import os


def _load_tier_module():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "antigravity-tier.py")
    spec = importlib.util.spec_from_file_location("antigravity_tier", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def main():
    """Fetch Antigravity quota and tier safely without triggering OAuth browser tabs."""
    tier_mod = _load_tier_module()
    agy_bin = tier_mod.get_agy_bin()
    if not agy_bin:
        print(json.dumps({
            "available": False,
            "signedIn": False,
            "email": "",
            "tier": "",
            "usage": None,
        }))
        return

    cached = tier_mod.get_cached_info()
    cached_email = cached.get("email", "") if cached else ""
    cached_tier = cached.get("tier", "") if cached else ""

    signed_in, token_email, definitely_signed_out = tier_mod.is_signed_in(agy_bin)
    if not signed_in:
        if definitely_signed_out:
            tier_mod.clear_cached_info()
            print(json.dumps({
                "available": True,
                "signedIn": False,
                "email": "",
                "tier": "",
                "usage": None,
            }))
        else:
            print(json.dumps({
                "available": True,
                "signedIn": False,
                "networkError": True,
                "email": cached_email,
                "tier": cached_tier,
                "usage": None,
            }))
        return

    email = token_email or cached_email
    need_tier = not bool(cached_tier)
    usage_data, probed_email, probed_tier, auth_failed, network_error = (
        tier_mod.run_agy_usage(
            agy_bin, fetch_tier=need_tier, wait_for_usage=True, timeout=15
        )
    )

    if auth_failed:
        print(json.dumps({
            "available": True,
            "signedIn": False,
            "email": "",
            "tier": "",
            "usage": None,
        }))
        return

    if network_error or usage_data is None:
        print(json.dumps({
            "available": True,
            "signedIn": True,
            "networkError": True,
            "email": email,
            "tier": cached_tier,
            "usage": None,
        }))
        return

    if isinstance(usage_data, dict) and usage_data.get("status") == "ERROR":
        err = str(usage_data.get("error") or "").lower()
        if any(k in err for k in ("not logged in", "sign in", "unauthenticated")):
            tier_mod.clear_cached_info()
            print(json.dumps({
                "available": True,
                "signedIn": False,
                "email": "",
                "tier": "",
                "usage": None,
            }))
            return

    print(json.dumps({
        "available": True,
        "signedIn": True,
        "email": probed_email or email,
        "tier": probed_tier or cached_tier,
        "usage": usage_data,
    }))


if __name__ == "__main__":
    main()
