#!/usr/bin/env bash
# Every check, or one part of it. CI runs the parts side by side.
# Usage: scripts/check.sh [all|static|python|browser|docs] [extra-args...]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

check_privacy() {
  echo "==> Scanning tracked files for PANs, home-folder paths and private hostnames..."
  uv run python scripts/check_private_data.py
}

check_openapi() (
  echo "==> Checking OpenAPI TypeScript schema drift..."
  tmp_openapi="$(mktemp)"
  tmp_types="$(mktemp)"
  trap 'rm -f "$tmp_openapi" "$tmp_types"' EXIT

  uv run chavanni export-openapi --output "$tmp_openapi"
  ./frontend/node_modules/.bin/openapi-typescript "$tmp_openapi" -o "$tmp_types"

  if [ ! -f frontend/src/api/schema.d.ts ]; then
    echo "ERROR: frontend/src/api/schema.d.ts missing"
    exit 1
  fi

  if ! diff -u frontend/src/api/schema.d.ts "$tmp_types"; then
    echo "ERROR: OpenAPI TypeScript types drifted. Run:"
    echo "  uv run chavanni export-openapi --output /tmp/openapi.json && pnpm --dir frontend exec openapi-typescript /tmp/openapi.json -o frontend/src/api/schema.d.ts"
    exit 1
  fi
)

build_frontend() {
  echo "==> Building the frontend..."
  pnpm --dir frontend build
}

check_static_python() {
  echo "==> Running ruff lint..."
  uv run ruff check src tests apps/imap-cas

  check_privacy

  echo "==> Running apps/imap-cas tests..."
  uv --directory apps/imap-cas run --extra dev pytest -q

  check_openapi
}

check_static_frontend() {
  echo "==> Running frontend typecheck and component tests..."
  pnpm --dir frontend typecheck
  pnpm --dir frontend test
  build_frontend

  echo "==> Checking first-page JavaScript size..."
  node scripts/check_frontend_size.mjs
}

check_static() (
  py_log="$(mktemp)"
  fe_log="$(mktemp)"
  trap 'rm -f "$py_log" "$fe_log"' EXIT

  (check_static_python) >"$py_log" 2>&1 &
  py_pid=$!
  (check_static_frontend) >"$fe_log" 2>&1 &
  fe_pid=$!

  py_rc=0
  fe_rc=0
  wait "$py_pid" || py_rc=$?
  wait "$fe_pid" || fe_rc=$?

  cat "$py_log"
  cat "$fe_log"
  if [ "$py_rc" -ne 0 ] || [ "$fe_rc" -ne 0 ]; then
    exit 1
  fi
)

check_python() {
  echo "==> Running pytest..."
  ./scripts/pytest.sh "$@"
}

# Needs a built frontend.
check_browser() {
  echo "==> Running browser tests..."
  pnpm --dir frontend exec playwright test "$@"
}

# What a docs change can break: the privacy scan, and the tax tests that read docs/tax-rules.md.
check_docs() {
  check_privacy
  echo "==> Running the tax tests..."
  # Not the speed tests: a docs change can't slow the code, and beside other tests they time out.
  uv run pytest -n auto --dist worksteal -m "not speed" tests/tax
}

PART="${1:-all}"
if [ "$#" -gt 0 ]; then
  shift
fi

case "$PART" in
  all) check_static; check_python; check_browser ;;
  static) check_static ;;
  python) check_python "$@" ;;
  browser) build_frontend; check_browser "$@" ;;
  docs) check_docs ;;
  *)
    echo "Usage: scripts/check.sh [all|static|python|browser|docs] [extra-args...]" >&2
    exit 2
    ;;
esac

echo "==> All checks passed!"
