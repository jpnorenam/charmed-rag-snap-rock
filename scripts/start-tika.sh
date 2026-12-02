#!/usr/bin/env bash
# Pebble entrypoint for Apache Tika. Mirrors rag-snap/apps/tika-start.sh, minus the
# setpriv step: Pebble already runs the service as _daemon_.

set -euo pipefail

TIKA_JAR="${TIKA_JAR:-/opt/tika/tika-server.jar}"
TIKA_HOST="${TIKA_HOST:-0.0.0.0}"
TIKA_PORT="${TIKA_PORT:-9998}"

# shellcheck disable=SC2086 # JAVA_OPTS is intentionally word-split
exec "${JAVA_HOME}/bin/java" \
	${JAVA_OPTS:-} \
	-cp "${TIKA_JAR}" \
	org.apache.tika.server.core.TikaServerCli \
	-h "${TIKA_HOST}" \
	-p "${TIKA_PORT}" \
	-noFork
