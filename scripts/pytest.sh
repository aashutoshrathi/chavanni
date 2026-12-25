#!/usr/bin/env bash
# The whole pytest suite. Speed tests run alone at the end: beside other tests they share a
# processor core and measure that instead of the app.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

extra_basetemp=()
has_basetemp=0
for arg in "$@"; do
  case "$arg" in
    --basetemp|--basetemp=*) has_basetemp=1 ;;
  esac
done

shm_dir=""
cleanup() {
  if [ -n "$shm_dir" ]; then
    rm -rf "$shm_dir"
  fi
}
trap cleanup EXIT

# On Linux (notably CI VMs), placing pytest's temporary SQLite databases on tmpfs (/dev/shm)
# avoids ext4 fsync stalls while keeping real SQLite WAL, locking, and permissions semantics.
if [ "$has_basetemp" -eq 0 ] && [ "$(uname -s)" = "Linux" ] && [ -d /dev/shm ] && [ -w /dev/shm ]; then
  shm_free_mb="$(df -Pm /dev/shm 2>/dev/null | awk 'NR==2 {print $4}')"
  case "$shm_free_mb" in
    ''|*[!0-9]*) shm_free_mb=0 ;;
  esac
  if [ "$shm_free_mb" -ge 1024 ]; then
    shm_dir="$(mktemp -d /dev/shm/chavanni-pytest.XXXXXX)"
    export TMPDIR="$shm_dir"
    extra_basetemp=("--basetemp=$shm_dir/base")
  fi
fi

main_rc=0
uv run pytest -n auto --dist worksteal -m "not speed" ${extra_basetemp[@]+"${extra_basetemp[@]}"} "$@" || main_rc=$?

speed_rc=5
if [ "${CHAVANNI_SKIP_SPEED_TESTS:-0}" != "1" ]; then
  speed_rc=0
  # Speed tests are few and run once unsharded on the designated job so none are skipped.
  CHAVANNI_PYTEST_SHARD="" uv run pytest -m speed ${extra_basetemp[@]+"${extra_basetemp[@]}"} "$@" || speed_rc=$?
fi

# Exit code 5 means "no tests collected": for targeted invocations (extra args), allow either
# phase to be empty as long as the other collected tests. Full runs (no args) require every
# enabled phase to collect and pass.
if [ "$#" -gt 0 ]; then
  if [ "$main_rc" -eq 5 ] && [ "$speed_rc" -eq 5 ]; then
    exit 5
  fi
  if [ "$main_rc" -ne 0 ] && [ "$main_rc" -ne 5 ]; then
    exit "$main_rc"
  fi
  if [ "$speed_rc" -ne 0 ] && [ "$speed_rc" -ne 5 ]; then
    exit "$speed_rc"
  fi
  exit 0
fi
if [ "$main_rc" -ne 0 ]; then
  exit "$main_rc"
fi
if [ "${CHAVANNI_SKIP_SPEED_TESTS:-0}" != "1" ] && [ "$speed_rc" -ne 0 ]; then
  exit "$speed_rc"
fi
exit 0
