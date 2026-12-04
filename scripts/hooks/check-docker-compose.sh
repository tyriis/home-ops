#!/usr/bin/env bash
set -Eeuo pipefail

# /dev/null pins the SOPS_ENV_FILE indirection so compose can stat env_files without a secret.
# The stubs satisfy ${VAR:?} guards.
export SOPS_ENV_FILE="/dev/null"
export LITESTREAM_SOPS_ENV_FILE="/dev/null"
export ACME_EMAIL="ci@example.invalid"
export TLS_DOMAIN="example.com"
export MANAGER_API_URL="http://stub.invalid"
export ARCANE_MANAGER_API_URL="http://stub.invalid"
export HINDSIGHT_API_LLM_PROVIDER="stub"
export HINDSIGHT_API_LLM_MODEL="stub"
export HINDSIGHT_API_LLM_BASE_URL="http://stub.invalid"
export HINDSIGHT_API_TENANT_EXTENSION="stub"
export HINDSIGHT_API_WORKER_ID="stub"

# Fail up front on missing tooling (yq is pinned in mise, preinstalled on runners).
if ! docker compose version >/dev/null 2>&1; then
  echo "docker compose not found" >&2
  exit 1
fi
for cmd in yq python3; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    printf '%s not found\n' "${cmd}" >&2
    exit 1
  fi
done

# Resolve before the cd: BASH_SOURCE may be relative to the invocation cwd.
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Compose checks and doco-cd path checks resolve relative to the repository root.
if root="$(git rev-parse --show-toplevel 2>/dev/null)"; then
  cd "${root}"
fi

if (($# > 0)); then
  files=("$@")
else
  mapfile -t files < <(find docker -type f -name compose.yaml | sort)
fi

if ((${#files[@]} == 0)); then
  echo "no compose.yaml files found under docker/; run from the repository root" >&2
  exit 1
fi

compose_failed=0
for file in "${files[@]}"; do
  if output="$(docker compose -f "${file}" config -q 2>&1)"; then
    printf 'ok %s\n' "${file}"
  else
    printf 'fail %s\n' "${file}"
    # last line carries the actual cause
    printf '  %s\n' "$(printf '%s\n' "${output}" | grep -v '^[[:space:]]*$' | tail -n 1 || true)"
    compose_failed=$((compose_failed + 1))
  fi
done
printf 'compose: %s checked, %s failed\n' "${#files[@]}" "${compose_failed}"

# doco-cd stack manifests: stale working_dir/env_files entries only surface one
# host at a time in deploy logs, so validate them here too.
doco_failed=0
python3 "${script_dir}/check_doco_docs.py" || doco_failed=1

if ((compose_failed > 0 || doco_failed > 0)); then
  exit 1
fi
