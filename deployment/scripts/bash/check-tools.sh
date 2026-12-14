#!/usr/bin/env bash
# Checks the workstation for every tool the deploy needs (sprint-5-fresh-deploy.md A.1–A.3).
# Usage: check-tools.sh
# Exit code 1 when a required tool is missing, Docker is not running or AWS is not signed in.
set -euo pipefail
HH_NO_AUTOLOAD=1 source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/env.sh"

failures=0
check() {  # check <name> <required|optional> <command...>
  local name="$1" need="$2"; shift 2
  local out
  if out="$("$@" 2>&1 | head -1)" && [ -n "$out" ]; then
    hh_ok "$(printf '%-16s %s' "$name" "$out")"
  elif [ "$need" = required ]; then
    hh_err "$(printf '%-16s missing or not working' "$name")"; failures=$((failures + 1))
  else
    hh_warn "$(printf '%-16s missing (optional)' "$name")"
  fi
}

hh_step "Tools"
check git            required git --version
check cargo          required cargo --version
check cargo-lambda   required cargo lambda --version
check zig            required zig version
check cargo-llvm-cov required cargo llvm-cov --version
check cargo-audit    optional cargo audit --version
check docker         required docker --version
check aws            required aws --version
check sam            required sam --version
check node           required node --version
check pnpm           required pnpm --version
check jq             required jq --version
check curl           required curl --version
check file           optional file --version
if command -v psql >/dev/null 2>&1; then
  check psql optional psql --version
else
  hh_warn "psql             missing: the grants step uses Docker (postgres:16-alpine) instead"
fi

hh_step "Docker engine"
if docker info --format '{{.ServerVersion}}' >/dev/null 2>&1; then
  hh_ok "running (server $(docker info --format '{{.ServerVersion}}'))"
else
  hh_err "not running: start Docker Desktop or Rancher Desktop"; failures=$((failures + 1))
fi

hh_step "AWS identity"
if acct="$(aws sts get-caller-identity --query Account --output text 2>/dev/null)"; then
  hh_ok "account $acct, region $REGION, ENV $ENV"
else
  hh_err "not signed in: run 'aws configure' or 'aws sso login'"; failures=$((failures + 1))
fi

hh_step "Repositories under $WORKSPACE"
for repo in backend frontend-web documentation; do
  if [ -d "$WORKSPACE/$repo/.git" ]; then
    hh_ok "$(printf '%-14s %s  %s' "$repo" "$(git -C "$WORKSPACE/$repo" branch --show-current)" \
      "$(git -C "$WORKSPACE/$repo" log --oneline -1)")"
  else
    hh_err "$repo: not cloned"; failures=$((failures + 1))
  fi
done

[ "$failures" -eq 0 ] || hh_die "$failures problem(s) above"
hh_step "Workstation ready"
