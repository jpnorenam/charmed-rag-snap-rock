#!/usr/bin/env bash
# Smoke test for a packed rock. Usage: tests/smoke.sh [image-tag]
# Expects the image already loaded into the Docker daemon (see README).

set -euo pipefail

name="$(yq .name rockcraft.yaml)"
version="$(yq .version rockcraft.yaml)"
image="${1:-${name}:${version}}"
container="rag-smoke-$$"

cleanup() { docker rm -f "${container}" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker run -d --name "${container}" -p 9998:9998 "${image}" >/dev/null

fail() {
	echo "FAIL: $*" >&2
	docker exec "${container}" pebble logs -n 100 || docker logs "${container}" || true
	exit 1
}

# Tika: answers on /tika once the JVM is up.
for _ in $(seq 1 30); do
	if curl -fsS -o /dev/null http://127.0.0.1:9998/tika; then
		echo "ok: tika answers on :9998"
		break
	fi
	sleep 2
done
curl -fsS -o /dev/null http://127.0.0.1:9998/tika || fail "tika did not come up"

# Binaries staged from the snap run inside the image.
docker exec "${container}" /opt/rag-cli/bin/rag --version || fail "rag --version"

# ragd: only asserted once porting gap G1 (config backend) is resolved.
if [ "${EXPECT_RAGD:-0}" = "1" ]; then
	sock=/var/lib/rag-cli/ragd/unix.socket
	for _ in $(seq 1 15); do
		docker exec "${container}" test -S "${sock}" && break
		sleep 2
	done
	docker exec "${container}" curl -fsS --unix-socket "${sock}" http://ragd/1.0 \
		|| fail "ragd did not answer on ${sock}"
	echo "ok: ragd answers on ${sock}"
else
	echo "skip: ragd checks (set EXPECT_RAGD=1 once G1 is resolved)"
fi

echo "PASS"
