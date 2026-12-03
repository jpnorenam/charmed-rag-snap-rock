# Local test environment (docker compose)

Runs the rag-cli rock against the published charmed-opensearch rock, without Juju.
The files here stand in for what the charm will provide:

| File | Charm equivalent |
|------|------------------|
| `config/config.json` | The config file the charm renders from `juju config` (read-only to rag-cli) |
| `layers/002-dev.yaml` | The Pebble layer the charm pushes: secrets for `ragd` |

> The rock stages rag-cli from `latest/edge/container-runtime`, which carries the
> rag-snap change `add-container-runtime-support` (`RAG_CONFIG_FILE` / `RAG_STATE_DIR`,
> both set in the image). See `../docs/porting-gaps.md`. The UI is not reachable from
> the host yet: ragd serves it on a loopback-only listener (gap G5).

## Setup

```bash
sudo sysctl -w vm.max_map_count=262144          # OpenSearch requirement

# Build and load the rag rock (from the repo root).
rockcraft pack
version="$(yq .version rockcraft.yaml)"
rockcraft.skopeo --insecure-policy copy \
  oci-archive:charmed-rag-snap_${version}_amd64.rock \
  docker-daemon:charmed-rag-snap:${version}

cd compose
cp layers/002-dev.yaml.example layers/002-dev.yaml   # then fill in CHAT_API_KEY
# Edit config/config.json: set the chat.http.* block for your inference backend.
chmod 644 config/config.json layers/002-dev.yaml     # readable by _daemon_ (584792)

RAG_ROCK_VERSION=${version} docker compose up -d
docker compose exec rag pebble services
```

## Day-to-day

| To change | Do |
|-----------|----|
| A setting | Edit `config/config.json`, then `docker compose exec rag pebble signal HUP ragd` |
| A secret or env var | Edit `layers/002-dev.yaml`, then `docker compose restart rag` |
| See logs | `docker compose exec rag pebble logs -n 100 ragd` (or `tika`) |

Talk to `ragd` over its socket:

```bash
sock=/var/lib/rag-cli/ragd/unix.socket
docker compose exec rag curl -s --unix-socket $sock http://ragd/1.0 | jq .metadata.config
docker compose exec rag curl -s --unix-socket $sock http://ragd/1.0/config | jq .metadata.writable  # false
```

### Model IDs: the `knowledge-init` action by hand

```bash
op=$(docker compose exec rag curl -s --unix-socket $sock -X POST http://ragd/1.0/knowledge-engine | jq -r .operation)
docker compose exec rag curl -s --unix-socket $sock "http://ragd${op}/wait?timeout=900" \
  | jq '.metadata.metadata | {embedding_model_id, rerank_model_id}'
```

Put the IDs in `knowledge.model.embedding` and `knowledge.model.rerank` in
`config/config.json`, then send the HUP. This is what the operator will do with
`juju config` after running the charm action.

## Notes

- **Socket access.** Pebble, `docker compose exec` and the charm's Pebble exec all run as
  `_daemon_` (UID 584792, the rock's `run_user`), not root. `ragd` admits root and members
  of `api.socket.group`, so `config.json` sets that to `_daemon_`. The snap's default group
  `rag` does not exist in the image.
- **ML settings.** The `opensearch-setup` one-shot sets
  `plugins.ml_commons.only_run_on_ml_node=false` and a relaxed native memory threshold. A
  single dev node needs both to deploy models, and rag-cli does not set them.
- **OpenSearch security is off** in that rock (its `start.sh` disables the security
  plugin), so this runs over plain HTTP. It is not a production topology.
- **Reset state.** `docker compose down -v` removes the `rag-state` volume (prompts, chats,
  token).
