#!/usr/bin/env bash
# Pebble entrypoint for ragd. Runs as _daemon_ (run_user).
#
# RAG_CONFIG_FILE and RAG_STATE_DIR come from the image environment
# (rockcraft.yaml). The charm renders RAG_CONFIG_FILE from `juju config`; ragd only
# reads it (docs/porting-gaps.md, "Config ownership").
#
# Secrets (OPENSEARCH_USERNAME, OPENSEARCH_PASSWORD, CHAT_API_KEY, GEMINI_API_KEY,
# KAPA_API_KEY) are expected in the service environment, injected by the charm
# through a Pebble layer. They are never written to disk by this script.

set -euo pipefail

: "${RAG_CONFIG_FILE:?start-ragd: RAG_CONFIG_FILE is not set}"
: "${RAG_STATE_DIR:?start-ragd: RAG_STATE_DIR is not set}"

# ragd only reports a missing file once it reads a key. Say so up front: until the
# charm renders the file, this is the expected state, not a crash.
if [ ! -r "${RAG_CONFIG_FILE}" ]; then
	echo "start-ragd: ${RAG_CONFIG_FILE} is missing or unreadable; waiting for the charm to render it." >&2
	exit 1
fi

mkdir -p "${RAG_STATE_DIR}"

# Reported by internal/buildinfo (UI footer, `GET /1.0`). Without it ragd reports
# "dev"; the charm may override it with the workload version (porting gap G9).
export SNAP_VERSION="${SNAP_VERSION:-rock}"

exec /opt/rag-cli/bin/ragd
