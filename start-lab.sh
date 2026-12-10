#!/usr/bin/env bash
set +x
set -euo pipefail
cd "$(dirname "$0")"

if [[ ${1:-} == --help ]]; then
  printf 'Aufruf: bash start-lab.sh [--no-forward]\nKIDA_WEB_PORT setzt den lokalen Web-Port (Standard: 8080).\n'
  exit 0
fi
if [[ $# -gt 1 || ( $# -eq 1 && $1 != --no-forward ) ]]; then
  printf 'Aufruf: bash start-lab.sh [--no-forward]\n' >&2
  exit 2
fi
web_port=${KIDA_WEB_PORT:-8080}
if [[ ! $web_port =~ ^[0-9]{1,5}$ ]] || (( 10#$web_port < 1 || 10#$web_port > 65535 )); then
  echo 'KIDA_WEB_PORT muss zwischen 1 und 65535 liegen.' >&2
  exit 2
fi
for tool in podman kind kubectl curl jq; do
  command -v "$tool" >/dev/null || { printf 'Fehlendes Werkzeug: %s\n' "$tool" >&2; exit 1; }
done

export KIND_EXPERIMENTAL_PROVIDER=podman
cluster=kida-lab
context=kind-kida-lab
console=lab/mittelerde-console.txt
es_host=kida-logs-es-http.kida-logging.svc
tmp=$(mktemp -d)
forward_pid=
cleanup() {
  if [[ -n $forward_pid ]]; then
    kill "$forward_pid" 2>/dev/null || true
    wait "$forward_pid" 2>/dev/null || true
  fi
  rm -rf -- "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
k() { kubectl --context "$context" "$@"; }
lab() { k -n kida-logging "$@"; }

if ! podman info --format '{{.Host.Arch}}' >/dev/null 2>&1; then
  if [[ $(uname -s) != Darwin ]]; then
    echo 'Podman ist nicht erreichbar. Bitte die Podman-Konfiguration prüfen.' >&2
    exit 1
  fi
  machines=$(podman machine list --format '{{.Name}}')
  if [[ -z $machines ]]; then
    podman machine init --cpus 2 --memory 4096 --disk-size 50 podman-machine-default
  fi
  podman machine start
  podman info --format '{{.Host.Arch}}' >/dev/null
fi

if ! k get --raw=/readyz --request-timeout=5s >/dev/null 2>&1; then
  clusters=$(kind get clusters)
  if grep -Fxq "$cluster" <<< "$clusters"; then
    podman start "$cluster-control-plane"
    # Der Cluster kann auf dem Zielrechner existieren, bevor sein Kontext exportiert wurde.
    kind export kubeconfig --name "$cluster"
  else
    kind create cluster --name "$cluster" --image kindest/node:v1.37.0 --wait 5m
  fi
fi
k wait --for=condition=Ready node/kida-lab-control-plane --timeout=5m

echo 'Prüfe ECK und Elastic Stack …'
if [[ -z $(k -n elastic-system get statefulset elastic-operator --ignore-not-found -o name) ]]; then
  k apply -f https://download.elastic.co/downloads/eck/3.6.0/crds.yaml
  k apply -f https://download.elastic.co/downloads/eck/3.6.0/operator.yaml
fi
k -n elastic-system rollout status statefulset/elastic-operator --timeout=6m
if [[ -z $(k get namespace kida-logging --ignore-not-found -o name) ]]; then
  k create namespace kida-logging
fi
if [[ -z $(lab get elasticsearch kida-logs --ignore-not-found -o name) ]]; then
  k apply -f lab/elasticsearch.yaml
fi
lab wait --for=create pod/kida-logs-es-default-0 --timeout=5m
lab wait --for=condition=Ready pod/kida-logs-es-default-0 --timeout=8m
if [[ -z $(lab get kibana kida-logs --ignore-not-found -o name) ]]; then
  k apply -f lab/kibana.yaml
fi

echo 'Prüfe Beispieldaten und App-Zugang …'
open_forward() {
  lab port-forward --address 127.0.0.1 "$1" ":$2" >"$tmp/forward.log" 2>&1 &
  forward_pid=$!
  for (( attempt=0; attempt<100; attempt++ )); do
    local_port=$(sed -n 's/^Forwarding from 127\.0\.0\.1:\([0-9]*\) -> .*/\1/p' "$tmp/forward.log")
    if [[ -n $local_port ]]; then return 0; fi
    if ! kill -0 "$forward_pid" 2>/dev/null; then break; fi
    sleep 0.2
  done
  cat "$tmp/forward.log" >&2
  echo "Port-Forward für $1 konnte nicht gestartet werden." >&2
  return 1
}
close_forward() {
  kill "$forward_pid" 2>/dev/null || true
  wait "$forward_pid" 2>/dev/null || true
  forward_pid=
}

open_forward svc/kida-logs-es-http 9200
lab get secret kida-logs-es-http-certs-public -o go-template='{{index .data "ca.crt" | base64decode}}' >"$tmp/ca.crt"
# Zertifikat und DNS-Name des Kubernetes-Service auch über den lokalen Tunnel prüfen.
es() {
  local authorization=$1
  shift
  printf 'header = "Authorization: %s"\n' "$authorization" |
    curl --config - --noproxy '*' --silent --show-error --max-time 60 \
      --cacert "$tmp/ca.crt" --resolve "$es_host:$local_port:127.0.0.1" \
      "$@" "https://$es_host:$local_port$es_path"
}
# Die Kibana-Konsole ist zugleich die Quelle für Mapping, Beispieldaten und Rechte.
console_body() {
  awk -v request="$1" '$0 == request { capture=1; next } capture && NF == 0 { exit } capture { print }' "$console"
}

admin_password=$(lab get secret kida-logs-es-elastic-user -o go-template='{{.data.elastic | base64decode}}')
admin_auth="Basic $(printf 'elastic:%s' "$admin_password" | base64 | tr -d '\r\n')"
unset admin_password

es_path=/mittelerde-figuren
status=$(es "$admin_auth" --head --output /dev/null --write-out '%{http_code}')
case "$status" in
  200) ;;
  404)
    console_body 'PUT /mittelerde-figuren' >"$tmp/mapping.json"
    es "$admin_auth" --fail -X PUT -H 'Content-Type: application/json' --data-binary "@$tmp/mapping.json" |
      jq -e '.acknowledged == true' >/dev/null
    ;;
  *) printf 'Indexprüfung fehlgeschlagen (HTTP %s).\n' "$status" >&2; exit 1 ;;
esac
console_body 'POST /mittelerde-figuren/_bulk?refresh=wait_for' |
  jq -c 'if has("index") then {create: .index} else . end' >"$tmp/seed.ndjson"
es_path='/mittelerde-figuren/_bulk?refresh=wait_for'
es "$admin_auth" --fail -H 'Content-Type: application/x-ndjson' --data-binary "@$tmp/seed.ndjson" |
  jq -e '.items | length == 10 and all(.[]; .create.status == 201 or .create.status == 409)' >/dev/null
echo 'Die zehn Demo-Dokumente sind vorhanden.'

api_key=$(lab get secret kida-mittelerde-api --ignore-not-found -o go-template='{{index .data "encoded" | base64decode}}')
status=401
if [[ -n $api_key ]]; then
  es_path=/mittelerde-figuren/_count
  status=$(es "ApiKey $api_key" --output /dev/null --write-out '%{http_code}')
fi
key_changed=false
case "$status" in
  200) ;;
  401|403)
    console_body 'POST /_security/api_key' >"$tmp/key-request.json"
    es_path=/_security/api_key
    api_key=$(es "$admin_auth" --fail -H 'Content-Type: application/json' --data-binary "@$tmp/key-request.json" |
      jq -er '.encoded | select(type == "string" and length > 0)')
    printf '%s' "$api_key" >"$tmp/encoded"
    lab create secret generic kida-mittelerde-api --from-file=encoded="$tmp/encoded" --dry-run=client -o json |
      lab apply --server-side --force-conflicts --field-manager=kida-mittelerde -f -
    rm -f -- "$tmp/encoded"
    key_changed=true
    ;;
  *) printf 'API-Key-Prüfung fehlgeschlagen (HTTP %s).\n' "$status" >&2; exit 1 ;;
esac
unset api_key admin_auth
close_forward

current_image=$(lab get deployment kida-mittelerde --ignore-not-found -o jsonpath='{.spec.template.spec.containers[0].image}')
expected_image=$(awk '$1 == "image:" { print $2; exit }' kubernetes.yaml)
if [[ $current_image != "$expected_image" ]]; then
  bash deploy-kind.sh
elif $key_changed; then
  lab rollout restart deployment/kida-mittelerde
fi
lab rollout status deployment/kida-mittelerde --timeout=4m
lab wait --for=create deployment/kida-logs-kb --timeout=5m
lab rollout status deployment/kida-logs-kb --timeout=8m

open_forward svc/kida-mittelerde 8080
curl --noproxy '*' --fail --silent --show-error --max-time 30 \
  "http://127.0.0.1:$local_port/?q=Gondor%20Schildkampf" >"$tmp/search.html"
grep -q '<h3>Boromir</h3>' "$tmp/search.html" || { echo 'WebApp-Suchtest hat Boromir nicht gefunden.' >&2; exit 1; }
close_forward
echo 'Suchtest erfolgreich: Gondor Schildkampf → Boromir.'

if [[ ${1:-} == --no-forward ]]; then exit 0; fi
printf 'WebApp: http://localhost:%s/ (Ctrl+C beendet den Port-Forward)\n' "$web_port"
lab port-forward svc/kida-mittelerde "$web_port:8080"
