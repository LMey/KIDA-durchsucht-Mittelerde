#!/usr/bin/env bash
set -euo pipefail

credential_file="$(mktemp)"
trap 'rm -f -- "$credential_file"' EXIT

read -r -s -p 'Encoded aus der Kibana-Antwort einfügen: ' encoded
printf '\n'
if [[ -z "$encoded" ]]; then
  echo 'Es wurde kein API-Key eingegeben.' >&2
  exit 1
fi
printf '%s' "$encoded" > "$credential_file"
unset encoded

kubectl --context kind-kida-lab -n kida-logging create secret generic kida-mittelerde-api \
  --from-file=encoded="$credential_file" --dry-run=client -o json \
  | kubectl --context kind-kida-lab -n kida-logging apply --server-side \
      --field-manager=kida-mittelerde -f -
