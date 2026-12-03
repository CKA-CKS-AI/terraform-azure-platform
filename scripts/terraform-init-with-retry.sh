#!/usr/bin/env bash
set -euo pipefail

if ! command -v terraform >/dev/null 2>&1; then
  echo "Terraform must be installed before initializing the backend." >&2
  exit 127
fi

max_attempts=6
retry_delay_seconds=15

for ((attempt = 1; attempt <= max_attempts; attempt++)); do
  if output="$(terraform init -input=false "$@" 2>&1)"; then
    printf '%s\n' "$output"
    exit 0
  else
    status=$?
  fi

  printf '%s\n' "$output" >&2
  if [[ "$attempt" -eq "$max_attempts" ]] ||
    ! grep -Eiq 'AuthorizationFailure|unexpected status 403|403.*not authorized' <<<"$output"; then
    exit "$status"
  fi

  echo "Azure denied backend initialization with HTTP 403; retrying in ${retry_delay_seconds}s (attempt $((attempt + 1))/$max_attempts)." >&2
  sleep "$retry_delay_seconds"
done
