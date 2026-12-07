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
# Materialize cached intermediates before the private pass disables caches;
# otherwise missing object/module outputs are unnecessarily executed again.
metrics_root="${RUNNER_TEMP}/myakogram-build-metrics/$1"
mkdir -p "$metrics_root"
echo "Bazel jobs: ${BAZEL_JOBS:-2}; Swift jobs: ${SWIFT_JOBS:-2}; disk cache enabled: $([[ -n "$disk_cache" ]] && echo yes || echo no)"
started=$SECONDS
set +e
build-input/bazel build Telegram/Telegram \
  --verbose_failures \
  --define=buildNumber=1 \
  -c opt \
  --ios_multi_cpus=arm64 \
  --watchos_cpus=arm64_32 \
  --//Telegram:disableExtensions \
  --//Telegram:disableProvisioningProfiles \
  --features=disable_legacy_signing \
  --jobs="${BAZEL_JOBS:-2}" \
  --@build_bazel_rules_swift//swift:copt="-j" \
  --@build_bazel_rules_swift//swift:copt="${SWIFT_JOBS:-2}" \
  --features=-swift.index_while_building \
  --features=-swift.use_global_index_store \
  --remote_download_outputs=all \
  --build_event_json_file="$metrics_root/events.jsonl" \
  --profile="$metrics_root/profile.json.gz" \
  --repository_cache="$cache_root/repository" \
  --disk_cache="$disk_cache" \
  --remote_cache= 2>&1 | tee "$metrics_root/progress.log"
build_status=${PIPESTATUS[0]}
set -e
printf '%s\n' "$((SECONDS - started))" > "$metrics_root/elapsed-seconds.txt"
exit "$build_status"
