#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

image="localhost/kida-mittelerde:0.1.1"
image_archive="$(mktemp)"
trap 'rm -f -- "$image_archive"' EXIT
arch="$(podman info --format '{{.Host.Arch}}')"
case "$arch" in
  aarch64) arch=arm64 ;;
  x86_64) arch=amd64 ;;
esac
prebuilt="images/kida-mittelerde-linux-$arch.tar.gz"

kubectl --context kind-kida-lab -n kida-logging get secret \
  kida-mittelerde-api kida-logs-es-http-certs-public -o name

if [[ -f $prebuilt && ${KIDA_REBUILD:-0} != 1 ]]; then
  printf 'Verwende mitgeliefertes App-Image für linux/%s.\n' "$arch"
  gzip -dc "$prebuilt" >"$image_archive"
else
  podman build --tag "$image" --file Containerfile .
  podman save --format docker-archive --output "$image_archive" "$image"
fi
existing=$(kubectl --context kind-kida-lab -n kida-logging get deployment kida-mittelerde --ignore-not-found -o jsonpath='{.spec.template.spec.containers[0].image}')
KIND_EXPERIMENTAL_PROVIDER=podman kind load image-archive "$image_archive" --name kida-lab
kubectl --context kind-kida-lab apply -f kubernetes.yaml
if [[ $existing == "$image" ]]; then
  kubectl --context kind-kida-lab -n kida-logging rollout restart deployment/kida-mittelerde
fi
kubectl --context kind-kida-lab -n kida-logging rollout status deployment/kida-mittelerde --timeout=4m
