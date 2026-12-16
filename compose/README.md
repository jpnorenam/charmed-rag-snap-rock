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

## Remote access with OIDC

`compose.oidc.yaml` is an overlay that turns on ragd's remote listener (rag-cli
`latest/edge/container-runtime` revision 47 or later) the way the charm will, with
stand-ins for the charm's two relations:

| Service | Stands in for |
|---------|---------------|
| `caddy` | The Kubernetes ingress: terminates TLS at `https://localhost:8443` and proxies to ragd's remote listener (`:8090`) |
| `idp` | The Identity Platform: [mock-oauth2-server](https://github.com/navikt/mock-oauth2-server), issuer `http://localhost:8180/default` |

ragd reads `oidc/config/config.json`, which is `config/config.json` merged with
`oidc/remote.json` (the `api.remote.*` and `auth.*` keys). Regenerate it after editing
either file:

```bash
cd compose
mkdir -p oidc/config
jq -s '.[0] * .[1]' config/config.json oidc/remote.json > oidc/config/config.json
chmod 644 oidc/config/config.json

docker compose -f compose.yaml -f compose.oidc.yaml up -d
docker compose exec rag curl -s --unix-socket /var/lib/rag-cli/ragd/unix.socket \
  http://ragd/1.0/status | jq .metadata.ragd.listeners.remote   # running, oidc "ready"
```

`oidc/003-oidc.yaml` adds `OIDC_CLIENT_SECRET` to ragd's Pebble layer. The mock IdP
accepts any secret, so the committed value is a placeholder, not a credential.

### Signing in

Open <https://localhost:8443/>. The browser warns once about Caddy's local certificate
authority. The IdP's login page accepts any username:

| Username | Groups | Result |
|----------|--------|--------|
| `admin` | `rag-admins` (= `auth.admin.groups`) | Signed in; the header shows "Admin" and *Sign out* |
| anything else | `rag-users` | `403`: the account is not authorized for this instance |

The groups come from `oidc/idp.json`. *Sign out* goes through the IdP's end-session
endpoint and back to its login page.

### Bearer tokens

API clients send a JWT access token. Get one from the IdP with the password grant:

```bash
token=$(curl -s -d grant_type=password -d username=admin -d password=x \
  -d client_id=rag-cli -d client_secret=x -d scope=openid \
  http://localhost:8180/default/token | jq -r .access_token)
curl -sk -H "Authorization: Bearer $token" https://localhost:8443/1.0 | jq .metadata.identity
```

### Why it is wired this way

- **One issuer URL for the browser and ragd.** The mock IdP derives its issuer from the
  request host, and ragd checks that discovery reports the configured issuer. The `idp`
  service therefore shares the `rag` container's network namespace (like `ui-proxy`):
  ragd reaches it on loopback and the browser through the published port, both as
  `localhost:8180`.
- **TLS only in front of ragd.** ragd refuses a non-`https://` `api.remote.url`, and its
  session cookie is `Secure`, so Caddy terminates TLS. The IdP stays plain HTTP: ragd
  would not trust Caddy's local CA for discovery and token calls.
- **Not a production topology.** A real deployment uses the Identity Platform (Hydra),
  registers the client with JWT access tokens and the redirect and post-logout URIs, and
  injects `OIDC_CLIENT_SECRET` and `RAG_SESSION_KEY` from Juju secrets. See
  `../rag-snap/docs/usage.md`, "Remote access and OIDC".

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
