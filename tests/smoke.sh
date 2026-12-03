#!/usr/bin/env bash
# Smoke test for a packed rock. Usage: tests/smoke.sh [image-tag]
# Expects the image already loaded into the Docker daemon (see README).
#
# tests/config/ stands in for the config the charm renders. Its backends point at
# closed ports: the test checks that ragd starts and serves, not that it reaches
# OpenSearch or an inference backend.

set -euo pipefail

cd "$(dirname "$0")/.."

name="$(yq .name rockcraft.yaml)"
version="$(yq .version rockcraft.yaml)"
image="${1:-${name}:${version}}"
container="rag-smoke-$$"
sock=/var/lib/rag-cli/ragd/unix.socket

cleanup() { docker rm -f "${container}" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker run -d --name "${container}" -p 9998:9998 \
	-v "${PWD}/tests/config:/etc/rag-cli:ro" \
	"${image}" >/dev/null

fail() {
	echo "FAIL: $*" >&2
	docker exec "${container}" pebble logs -n 100 || docker logs "${container}" || true
	exit 1
}

# Tika: answers on /tika once the JVM is up.
for _ in $(seq 1 30); do
	if curl -fsS -o /dev/null http://127.0.0.1:9998/tika 2>/dev/null; then
		break
	fi
	sleep 2
done
curl -fsS -o /dev/null http://127.0.0.1:9998/tika || fail "tika did not come up"
echo "ok: tika answers on :9998"

# Binaries staged from the snap run inside the image.
docker exec "${container}" /opt/rag-cli/bin/rag --version || fail "rag --version"

# ragd: serves on its socket. docker exec runs as _daemon_, like the charm's Pebble
# exec, so this also checks that api.socket.group admits it.
for _ in $(seq 1 15); do
	docker exec "${container}" test -S "${sock}" && break
	sleep 2
done
api() { docker exec "${container}" curl -fsS --unix-socket "${sock}" "http://ragd$1"; }

api /1.0 >/dev/null || fail "ragd did not answer on ${sock}"
echo "ok: ragd answers on ${sock}"

# Config comes from the read-only file store (porting gap G1), not snapctl.
api /1.0/config | grep -q '"writable":false' || fail "GET /1.0/config is not read-only"
echo "ok: ragd config is the read-only file store"

echo "PASS"
