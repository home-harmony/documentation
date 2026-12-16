#!/usr/bin/env bash
# Offline gates and builds (sprint-5-fresh-deploy.md Part B). Touches AWS only for `sam validate`.
#
# Usage: gates.sh [--skip-pg] [--skip-coverage] [--skip-frontend] [--skip-builds]
#
#   B.1  cargo fmt --check, clippy -D warnings, cargo test --workspace (counts vs expected)
#   B.2  the five PostgreSQL 16 suites (Docker)            --skip-pg
#   B.3  coverage of domain, threshold on 2 files           --skip-coverage
#   B.4  pnpm install / lint / test / build                 --skip-frontend
#   B.5  sam validate --lint on the 3 templates
#   B.6  cargo lambda build of the 11 packages (15 binaries) --skip-builds
#
# Stops at the first failing command. Test counts that differ from the expected numbers are
# reported as warnings (new commits change them); a coverage below the threshold fails.
set -euo pipefail
HH_NO_AUTOLOAD=1 source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh"

skip_pg=false; skip_cov=false; skip_fe=false; skip_builds=false
while [ $# -gt 0 ]; do
  case "$1" in
    --skip-pg) skip_pg=true ;;
    --skip-coverage) skip_cov=true ;;
    --skip-frontend) skip_fe=true ;;
    --skip-builds) skip_builds=true ;;
    -h|--help) sed -n '2,16p' "$0"; exit 0 ;;
    *) hh_die "unknown option: $1" ;;
  esac
  shift
done

hh_require cargo sam
hh_require_repos
export SQLX_OFFLINE=true
mkdir -p "$BACKEND_DIR/target"
summary=""
note() { summary="$summary\n    $*"; }

sum_results() {  # sums "test result: ok. N passed; F failed; I ignored; ..." lines of a log
  grep -E '^test result:' "$1" | awk '{p += $4; f += $6; i += $8} END {printf "%d %d %d", p, f, i}'
}

hh_step "B.1 cargo fmt, clippy, cargo test --workspace"
cd "$BACKEND_DIR"
cargo fmt --all --check
cargo clippy --workspace --all-targets -- -D warnings
log="$BACKEND_DIR/target/gates-cargo-test.log"
cargo test --workspace 2>&1 | tee "$log"
read -r passed failed ignored <<< "$(sum_results "$log")"
[ "$failed" -eq 0 ] || hh_die "$failed test(s) failed (log: $log)"
if [ "$passed" -eq "$EXPECTED_TESTS_PASSED" ] && [ "$ignored" -eq "$EXPECTED_TESTS_IGNORED" ]; then
  hh_ok "$passed passed, 0 failed, $ignored ignored"
else
  hh_warn "$passed passed, $ignored ignored (expected $EXPECTED_TESTS_PASSED / $EXPECTED_TESTS_IGNORED; fine if new tests were added since)"
fi
note "B.1 tests: $passed passed, $failed failed, $ignored ignored"

if ! $skip_pg; then
  hh_step "B.2 PostgreSQL 16 suites (Docker)"
  docker info >/dev/null 2>&1 || hh_die "Docker is not running"
  pg_log="$BACKEND_DIR/target/gates-pg.log"
  : > "$pg_log"
  cargo test -p infrastructure -- --ignored --test-threads=1 2>&1 | tee -a "$pg_log"
  cargo test -p ledger_service --test ledger_events_pg -- --ignored --test-threads=1 2>&1 | tee -a "$pg_log"
  cargo test -p debt_planner_service --test debt_events_pg -- --ignored --test-threads=1 2>&1 | tee -a "$pg_log"
  cargo test -p recurring_service --test recurring_events_pg -- --ignored --test-threads=1 2>&1 | tee -a "$pg_log"
  cargo test -p planning_service --test planning_events_pg -- --ignored --test-threads=1 2>&1 | tee -a "$pg_log"
  read -r pg_passed pg_failed _ <<< "$(sum_results "$pg_log")"
  [ "$pg_failed" -eq 0 ] || hh_die "$pg_failed PostgreSQL test(s) failed (log: $pg_log)"
  [ "$pg_passed" -eq "$EXPECTED_PG_PASSED" ] && hh_ok "$pg_passed passed" ||
    hh_warn "$pg_passed passed (expected $EXPECTED_PG_PASSED)"
  note "B.2 PostgreSQL 16: $pg_passed passed"
fi

if ! $skip_cov; then
  hh_step "B.3 coverage (domain), threshold $COVERAGE_THRESHOLD % on lines"
  hh_require cargo-llvm-cov
  report="$BACKEND_DIR/target/llvm-cov-domain-summary.txt"
  cargo llvm-cov -p domain --summary-only | tee "$report"
  for file in debt/repayment/mod.rs fx/mod.rs; do
    # llvm-cov summary columns: Filename Regions Missed Cover Functions Missed Executed Lines Missed Cover ...
    pct="$(awk -v f="$file" '$1 ~ f"$" {print $10; exit}' "$report" | tr -d '%')"
    [ -n "$pct" ] || hh_die "$file not found in $report"
    if awk -v p="$pct" -v t="$COVERAGE_THRESHOLD" 'BEGIN {exit !(p + 0 >= t + 0)}'; then
      hh_ok "$file $pct %"
    else
      hh_die "$file $pct % is below $COVERAGE_THRESHOLD % (do not lower the threshold; report the uncovered lines)"
    fi
    note "B.3 coverage $file: $pct %"
  done
  hh_info "saved for the PR: $report"
fi

if ! $skip_fe; then
  hh_step "B.4 frontend lint, test, build"
  hh_require pnpm
  cd "$FRONTEND_DIR"
  pnpm install --frozen-lockfile
  pnpm lint
  pnpm test
  build_log="$BACKEND_DIR/target/gates-spa-build.log"
  pnpm build 2>&1 | tee "$build_log"
  initial="$( { grep -E 'Initial total' "$build_log" || true; } | awk -F'|' '{gsub(/ /, "", $3); print $3}')"
  if grep -qiE 'budget|warning' "$build_log"; then hh_warn "the build printed a warning (see above)"; fi
  hh_ok "initial bundle $initial"
  note "B.4 frontend: build green, initial $initial"
fi

hh_step "B.5 sam validate --lint (3 templates)"
cd "$SAM_DIR"
for t in template.yaml data-stream-template.yaml services-template.yaml; do
  sam validate -t "$t" --lint --region "$REGION"
done
note "B.5 sam validate: 3 templates valid"

if ! $skip_builds; then
  hh_step "B.6 ARM64 Lambda builds (11 packages -> 15 binaries)"
  hh_require cargo-lambda
  cd "$BACKEND_DIR"
  for pkg in $HH_LAMBDA_PACKAGES; do
    cargo lambda build --release --arm64 --package "$pkg"
  done
  for bin in $HH_LAMBDA_BINARIES; do
    [ -f "target/lambda/$bin/bootstrap" ] || hh_die "missing target/lambda/$bin/bootstrap"
    if command -v file >/dev/null 2>&1; then
      file "target/lambda/$bin/bootstrap" | grep -q 'aarch64' || hh_die "$bin/bootstrap is not ARM aarch64"
    fi
  done
  hh_ok "15 binaries in target/lambda/"
  note "B.6 Lambda builds: 15 ARM64 binaries"
fi

hh_step "Gates passed"
printf '%b\n' "$summary"
