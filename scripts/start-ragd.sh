#!/usr/bin/env bash
# Pebble entrypoint for ragd. Runs as _daemon_ (run_user).
#
# Secrets (OPENSEARCH_USERNAME, OPENSEARCH_PASSWORD, CHAT_API_KEY, GEMINI_API_KEY,
# KAPA_API_KEY) are expected in the service environment, injected by the charm
# through a Pebble layer. They are never written to disk by this script.

set -euo pipefail

RAG_STATE_DIR="${RAG_STATE_DIR:-/var/lib/rag-cli}"
mkdir -p "${RAG_STATE_DIR}"

# Interim bridge (porting gap G2): ragd derives its socket, token and prompt store
# paths from $SNAP_COMMON, falling back to $TMPDIR. Point it at the state volume.
# Remove once rag-snap reads a non-snap state-dir variable.
export SNAP_COMMON="${RAG_STATE_DIR}"

# Reported by internal/buildinfo (UI footer, `GET /1.0`). Without it ragd reports
# "dev"; the charm may override it with the workload version.
export SNAP_VERSION="${SNAP_VERSION:-rock}"

# Porting gap G1: ragd reads config only through snapctl (pkg/storage.NewConfig).
# Fail with a clear message instead of a snapctl exec error.
if ! command -v snapctl >/dev/null 2>&1 && [ -z "${RAG_CONFIG_FILE:-}" ]; then
	echo "start-ragd: no config backend available (snapctl missing, RAG_CONFIG_FILE unset)." >&2
	echo "start-ragd: see docs/porting-gaps.md, G1." >&2
	exit 1
fi

exec /opt/rag-cli/bin/ragd
