"""Generate the existing unsigned build configuration without logging secrets."""

import argparse
import json
import os
import re
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("public", "private", "validate"))
    args = parser.parse_args()

    if args.mode == "public":
        # These deliberately unusable credentials are safe in a public cache.
        api_id = "1"
        api_hash = "0" * 32
    else:
        api_id = os.environ.get("API_ID", "")
        api_hash = os.environ.get("API_HASH", "")
        if not re.fullmatch(r"[0-9]+", api_id) or not re.fullmatch(
            r"[0-9a-fA-F]{32}", api_hash
        ):
            raise SystemExit("Invalid Telegram API credentials")
        if int(api_id) == 0 or api_hash == "0" * 32:
            raise SystemExit("Invalid Telegram API credentials")
        if args.mode == "validate":
            print("Telegram API credentials validated")
            return

    root = Path("build-input/configuration-repository")
    root.mkdir(parents=True, exist_ok=True)
    (root / "MODULE.bazel").write_text(
        'module(name = "build_configuration")\n', encoding="utf-8"
    )
    (root / "WORKSPACE").touch()
    (root / "BUILD").touch()
    provisioning = root / "provisioning"
    provisioning.mkdir(exist_ok=True)
    (provisioning / "BUILD").touch()

    values = {
        "telegram_bazel_path": str(Path("build-input/bazel").resolve()),
        "telegram_bundle_id": "com.myakogram.ios",
        "telegram_api_id": api_id,
        "telegram_api_hash": api_hash,
        "telegram_team_id": "",
        "telegram_app_center_id": "0",
        "telegram_is_internal_build": "true",
        "telegram_is_appstore_build": "false",
        "telegram_appstore_id": "0",
        "telegram_app_specific_url_scheme": "myakogram",
        "telegram_premium_iap_product_id": "",
        "telegram_aps_environment": "development",
    }
    lines = [f"{key} = {json.dumps(value)}" for key, value in values.items()]
    lines.extend([
        "telegram_use_xcode_managed_codesigning = False",
        "telegram_enable_siri = False",
        "telegram_enable_icloud = False",
        "telegram_enable_watch = False",
    ])
    (root / "variables.bzl").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"MyakoGram {args.mode} configuration generated")


if __name__ == "__main__":
    main()
