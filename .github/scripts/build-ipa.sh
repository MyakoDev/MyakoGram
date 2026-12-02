#!/usr/bin/env bash
set -euo pipefail

cache_root="${RUNNER_TEMP:?RUNNER_TEMP must be set}/myakogram-public-bazel-cache"
case "${1:-}" in
  public)
    # Always overwrite credentials before any action can enter the public cache.
    python3 .github/scripts/configure-build.py public
    disk_cache="$cache_root/actions"
    ;;
  private)
    # Local outputs from the public pass remain available in Bazel's output base.
    # No outputs containing real credentials may enter the public disk cache.
    disk_cache=""
    ;;
  *)
    echo "Usage: $0 public|private" >&2
    exit 2
    ;;
esac

# Keep both passes identical apart from cache access and API credentials.
build-input/bazel build Telegram/Telegram \
  --verbose_failures \
  --define=buildNumber=1 \
  -c opt \
  --ios_multi_cpus=arm64 \
  --watchos_cpus=arm64_32 \
  --//Telegram:disableExtensions \
  --//Telegram:disableProvisioningProfiles \
  --features=disable_legacy_signing \
  --jobs=3 \
  --@build_bazel_rules_swift//swift:copt="-j" \
  --@build_bazel_rules_swift//swift:copt="3" \
  --repository_cache="$cache_root/repository" \
  --disk_cache="$disk_cache" \
  --remote_cache=
