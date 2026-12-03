# Local test environment (docker compose)

Runs the rag-cli rock against the published charmed-opensearch rock, without Juju.
The files here stand in for what the charm will provide:

| File | Charm equivalent |
|------|------------------|
| `config/config.json` | The config file the charm renders from `juju config` (read-only to rag-cli) |
| `layers/002-dev.yaml` | The Pebble layer the charm pushes: secrets for `ragd` |

> The rock stages rag-cli from `latest/edge/container-runtime`, which carries the
> rag-snap change `add-container-runtime-support` (`RAG_CONFIG_FILE` / `RAG_STATE_DIR`,
> both set in the image). See `../docs/porting-gaps.md`.

## Setup

The `rag` service runs the published edge image,
`ghcr.io/jpnorenam/charmed-rag-snap:0-edge`, so you need only Docker: no Rockcraft
or LXD.

```bash
sudo sysctl -w vm.max_map_count=262144          # OpenSearch requirement

cd compose
cp layers/002-dev.yaml.example layers/002-dev.yaml   # then fill in CHAT_API_KEY
# Edit config/config.json: set the chat.http.* block for your inference backend.
chmod 644 config/config.json layers/002-dev.yaml     # readable by _daemon_ (584792)

docker compose pull
docker compose up -d
docker compose exec rag pebble services
```

`0-edge` moves with each release. Run `docker compose pull` again to update, or pin
an exact tag such as `0.0.10-26.04_edge` with `RAG_ROCK_IMAGE`.

### Testing a local build

To try changes to the rock before they are published, pack and load it, then point
compose at the local image:

```bash
# From the repo root.
rockcraft pack
version="$(yq .version rockcraft.yaml)"
rockcraft.skopeo --insecure-policy copy \
  oci-archive:charmed-rag-snap_${version}_amd64.rock \
  docker-daemon:charmed-rag-snap:${version}

cd compose
RAG_ROCK_IMAGE=charmed-rag-snap:${version} docker compose up -d
```

## Day-to-day

| To change | Do |
|-----------|----|
| A setting | Edit `config/config.json`, then `docker compose exec rag pebble signal HUP ragd` |
| A secret or env var | Edit `layers/002-dev.yaml`, then `docker compose restart rag` |
| See logs | `docker compose exec rag pebble logs -n 100 ragd` (or `tika`) |

### Browser UI

Open the UI with ragd's token (it is regenerated when the `rag-state` volume is reset):

```bash
echo "http://127.0.0.1:8080/ui/login?token=$(docker compose exec -T rag cat /var/lib/rag-cli/ragd/ui.token)"
```

`/ui/login` sets the token as a cookie and redirects into the UI, the same handoff
`rag ui` does in the snap. ragd serves the UI on its loopback-only listener
(`api.loopback.address=127.0.0.1:8081` in `config.json`). It refuses any other bind
(gap G5), so the dev-only `ui-proxy` service, a socat forwarder that shares the `rag`
container's network namespace, relays `eth0:8080` to it. Port 8080 is published on the
host's loopback only. This is a local workaround, not the answer to G4/G5 for the charm.

### REST API

Talk to `ragd` over its socket:

```bash
sock=/var/lib/rag-cli/ragd/unix.socket
docker compose exec rag curl -s --unix-socket $sock http://ragd/1.0 | jq .metadata.config
docker compose exec rag curl -s --unix-socket $sock http://ragd/1.0/config | jq .metadata.writable  # false
```

### Model IDs: the `knowledge-init` action by hand

Search and chat need the embedding and rerank model IDs, which `knowledge init`
creates in OpenSearch. Run it once, from the UI or over the socket:

```bash
op=$(docker compose exec rag curl -s --unix-socket $sock -X POST http://ragd/1.0/knowledge-engine | jq -r .operation)
docker compose exec rag curl -s --unix-socket $sock "http://ragd${op}/wait?timeout=900" \
  | jq '.metadata.metadata | {embedding_model_id, rerank_model_id}'
```

The config is read-only to ragd, so neither the UI nor the API can save the IDs.
Add them to the `user` layer of `config/config.json`, where the charm renders the
options an operator sets, then reload ragd:

```bash
embedding=<embedding_model_id> rerank=<rerank_model_id>
jq --arg e "$embedding" --arg r "$rerank" \
  '.config.user.knowledge.model = {embedding: $e, rerank: $r}' \
  config/config.json > config/config.json.new \
  && mv config/config.json.new config/config.json && chmod 644 config/config.json
docker compose exec rag pebble signal HUP ragd

# Check: both keys should show layer "user".
docker compose exec rag curl -s --unix-socket $sock http://ragd/1.0/config \
  | jq -c '.metadata.keys[] | select(.key | startswith("knowledge.model"))'
```

This is what the operator will do with `juju config rag knowledge-model-embedding=…
knowledge-model-rerank=…` after running the charm action.

- **The IDs last as long as the OpenSearch container.** The models live in
  OpenSearch, which has no volume here. `docker compose restart` keeps them;
  `docker compose down` loses them, so run init again and update the IDs.
- **Do not commit them.** `config/config.json` is tracked, and the IDs only mean
  something to your local OpenSearch. Reset the `user` layer to `{}` before
  committing other changes to the file.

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
