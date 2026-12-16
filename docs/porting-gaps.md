# Snap → rock porting gaps

rag-cli was written for a strictly-confined snap. These are the places where it
assumes snapd and what the rock does about each. G1, G2 and G6 are fixed upstream
on a branch the rock stages; the others shape the charm.

Source references are to `../rag-snap` (module `github.com/jpnorenam/rag-snap`).

| ID | Gap | Where | Status |
|----|-----|-------|--------|
| G1 | Config is read and written only through `snapctl` | `pkg/storage/config.go` `NewConfig()` hardcodes `NewSnapctlStorage()`; `cmd/ragd/main.go` | **Fixed upstream** (branch channel): `RAG_CONFIG_FILE` |
| G2 | State paths come from `$SNAP_COMMON` | `internal/api/config.go` `ResolveSocketConfig`, `internal/api/token.go` `tokenPath` (fall back to `os.TempDir()`) | **Fixed upstream** (branch channel): `RAG_STATE_DIR` |
| G3 | Package-layer keys are registered by snap hooks | `snap/hooks/install`, `snap/hooks/post-refresh`, `apps/package-config.sh` | Decided: the charm renders every key from `juju config` |
| G4 | Unix-socket auth via `SO_PEERCRED` and group membership | `internal/api/auth.go` `userInGroup`, `api.socket.group` (default `rag`) | Resolved upstream (rag-cli revision 47, `latest/edge/container-runtime`): remote OIDC listener, see below |
| G5 | The TCP listener only binds loopback | `internal/api/loopback.go` `requireLoopbackHost` | Resolved upstream (rag-cli revision 47, `latest/edge/container-runtime`): remote OIDC listener, see below |
| G6 | `$SNAP` triggers snapctl calls | `cmd/cli/main.go` (`snapctl.Services()` when `$SNAP` is set), `cmd/cli/basic/status.go` | Mitigated: never set `SNAP` in the rock; `rag status` fixed upstream (branch channel) |
| G7 | Secrets are passed through a systemd drop-in | `snap/snapcraft.yaml` `ragd` comment | Rock: Pebble service `environment`, set by the charm |
| G8 | `elasticdump` is found under `$SNAP/usr/bin` | `cmd/cli/basic/knowledge/export.go` `findElasticdump` | OK: falls back to `PATH`, and the snap stages it to `/usr/bin` |
| G9 | Version reported from `$SNAP_VERSION` | `internal/buildinfo/buildinfo.go` | Bridged: `start-ragd.sh` sets a default |

## Upstream change

G1, G2 and G6 are addressed by the OpenSpec change `add-container-runtime-support` on the
rag-snap branch `feat/container-runtime` (`../rag-snap/openspec/changes/add-container-runtime-support/`).
It is implemented there (commit `55f141d`, version bump `ac2de62`) and published to the branch
channel `rag-cli/latest/edge/container-runtime` (0.0.10), which the rock stages. It is not merged
into `main` yet. It follows option 1 below, as a **read-only** store. `RAG_CONFIG_FILE` selects a
JSON file store that rag-cli never writes, and `RAG_STATE_DIR` sets the state directory.

In the rock, both variables are set in the image environment (`rockcraft.yaml`), so `ragd` and
an exec'd `rag` CLI see the same config. The `SNAP_COMMON` bridge is gone from `start-ragd.sh`.
`tests/smoke.sh` checks that `ragd` serves on its socket and that `GET /1.0/config` reports
`writable: false`. When the branch merges and reaches `latest/edge`, switch `stage-snaps` back
to that channel.

## Config ownership (decided)

`juju config` is the single source of truth for every setting:

- The charm exposes each relevant config key as a charm option, and renders
  `/etc/rag-cli/config.json` (`{"config": {"package": {...}, "user": {...}}}`). Charm
  defaults go in `package`; options the operator set explicitly go in `user`, so the
  provenance shown by `GET /1.0/config` stays meaningful.
- The source list of keys is `../rag-snap/apps/package-config.sh` plus the keys `ragd`
  requires at startup (`internal/api/config.go`: `chat.http.*`, `knowledge.http.*`,
  `tika.http.*`) and the model keys (`knowledge.model.*`, `chat.model`).
- Inside the workload, config is read-only: `rag set` and `PUT`/`DELETE /1.0/config` are
  refused (`409`), and `GET /1.0/config` reports `writable: false`.
- After re-rendering on `config-changed`, the charm runs `pebble signal HUP ragd`.
- `knowledge init` cannot persist model IDs. They are reported in the operation metadata
  (`embedding_model_id`, `rerank_model_id`, `*_persisted: false`), and the operator sets
  them through `juju config`. See "Model IDs: `knowledge-init` action" below.
- Secrets never go in the file. They are set as Pebble service environment variables.

## Model IDs: `knowledge-init` action (decided)

`knowledge init` becomes a charm action. It returns the model IDs to the operator, who then
sets them with `juju config`. The charm never stores them itself, so `juju config` stays the
only source of truth.

```bash
juju run rag/leader knowledge-init --wait=15m
#   embedding-model-id: <id>
#   rerank-model-id:    <id>
#   next-step: juju config rag knowledge-model-embedding=<id> knowledge-model-rerank=<id>
juju config rag knowledge-model-embedding=<id> knowledge-model-rerank=<id>
```

Why this works with rag-cli as it is (references are to `../rag-snap`):

- **No startup deadlock.** `ragd` does not need the model IDs to start. It requires only
  `chat.http.*`, `knowledge.http.*` and `tika.http.*` (`internal/api/config.go`,
  `ResolveBackendURLs`). The charm can start `ragd` and run the action before any model
  ID is configured.
- **Machine-readable results.** `POST /1.0/knowledge-engine` starts an operation, and
  `GET /1.0/operations/{id}/wait` blocks until it ends. The operation metadata carries
  `embedding_model_id` and `rerank_model_id`, and reports them even when a later step of
  init fails (`internal/api/handlers_engine.go`, `recordModelID`).
- **Safe to re-run.** Init reuses existing models and rewires the pipelines to them. The
  models live in OpenSearch and are shared by the whole cluster, so the action runs on the
  leader only.

Charm implementation notes:

1. **Reaching ragd.** The charm runs `curl --unix-socket /var/lib/rag-cli/ragd/unix.socket …`
   inside the workload container through Pebble exec. `curl` is in the rock, so no shared
   volume is needed. Pebble runs as the rock's `run_user` (`_daemon_`, UID 584792), and so
   does everything it execs. Verified on the published opensearch rock, whose image `USER`
   is 584792. The socket's peer-credential check admits root and members of
   `api.socket.group`, so the charm must render `api.socket.group=_daemon_`. The snap's
   default `rag` group does not exist in the image. The alternative is to mount the state
   volume in the charm container too.
2. **Result names.** Juju allows only lowercase letters, digits and hyphens in action result
   keys: `embedding-model-id`, `rerank-model-id`.
3. **Long runs.** Registering and deploying the models can take minutes. Call `/wait` with
   a timeout, report progress with `event.log()`, and document `--wait` for `juju run`. An
   init that fails late still returns any IDs it resolved, alongside the failure.
4. **`next-step` result.** Return the exact `juju config` command, as the CLI does today
   with `SuggestSetModelID`, so the operator does not copy IDs by hand.
5. **Status.** While `knowledge-model-embedding` or `knowledge-model-rerank` is empty, set
   Blocked with "run the knowledge-init action, then set knowledge-model-embedding and
   knowledge-model-rerank". Until then, search and chat fail with "embedding model ID not
   configured".
6. **Mapping.** The `knowledge-model-embedding` and `knowledge-model-rerank` options render
   to `knowledge.model.embedding` and `knowledge.model.rerank` in the `user` layer of
   `config.json`, followed by `pebble signal HUP ragd`.

Known cosmetic gap: the CLI's own hint after `rag knowledge init` still suggests
`sudo rag-cli.rag set …`, which does not apply in the container. The charm path never shows
it.

## G1: config backend

`ragd` calls `storage.NewConfig()`, which shells out to `snapctl get/set`. Inside
the container there is no snapd, so startup fails. `storage.NewFileConfig` exists,
but it is read-only, flat `key="value"`, and wired only to the CLI's `--debug` flag.

Options:

1. **Upstream a selectable backend in rag-snap (chosen).** `RAG_CONFIG_FILE` selects
   a file backend that implements the same `storage` interface (layers
   `package`/`user`, same flattening) in `NewConfig()`. It is **read-only**: the charm
   renders the whole file and `PUT`/`DELETE /1.0/config` are refused, so `juju config`
   stays the single source of truth (see "Config ownership"). Unit-testable without
   snapd. `RAG_STATE_DIR` was added at the same time, replacing the `SNAP_COMMON`
   bridge.
2. **Ship a `snapctl` shim in the rock.** A script on `PATH` that answers
   `get`/`set`/`unset` from a JSON file. No upstream change, but it couples the rock
   to go-snapctl's exact command lines and output format, and fails silently on drift.
3. **Environment-only config.** Read-only, no `PUT /1.0/config`; diverges from the
   snap's behaviour.

`start-ragd.sh` exits with a clear message while `RAG_CONFIG_FILE` is missing, which
is the expected state until the charm has rendered it.

## G4/G5: how clients reach ragd in Kubernetes

ragd serves on a unix socket (peer-credential auth) and, optionally, on a
**loopback-only** TCP listener (bearer token from `$SNAP_COMMON/ragd/ui.token`).
Neither is reachable from another pod. Choices for the charm:

- Keep ragd private to the pod. The charm talks to it through Pebble exec in the
  workload container, or over the socket on a shared volume. Every process in the
  rock runs as `_daemon_` (Pebble included), so `api.socket.group=_daemon_` is
  required. The default `rag` group does not exist in the image.
- For local testing only, `compose/` reaches the UI with a socat forwarder in the
  `rag` container's network namespace, relaying to the loopback listener. In
  Kubernetes the equivalent would be a sidecar, which still bypasses the intent of
  the loopback-only guard. It does not settle this decision.
- Add an opt-in, non-loopback listener upstream, exposed through a Kubernetes
  Service/ingress. **Chosen:** the rag-snap OpenSpec change `add-oidc-authentication`
  (`../rag-snap/openspec/changes/archive/2026-12-16-add-oidc-authentication/`) adds a remote listener
  authenticated by OIDC (bearer JWTs for API clients, an authorization-code login with
  an encrypted session cookie for the UI), following LXD. It is implemented on the
  rag-snap branch `feat/container-runtime` (commit `d0e8530`) and published to the
  branch channel the rock stages (`latest/edge/container-runtime`, revision 47), so
  rocks packed from that revision have it. It is not merged into rag-snap `main` yet.

### Remote listener

The listener is enabled only through `RAG_CONFIG_FILE` (the snap never registers its
keys) and fails closed: without a complete configuration it is not started, the reason
is reported in `GET /1.0/status`, and the socket and loopback listeners keep serving.
The charm will:

- relate to an ingress that terminates TLS, and render `api.remote.enabled=true`,
  `api.remote.address` (default `:8080`) and `api.remote.url` (the external
  `https://` URL);
- relate to the Identity Platform over `oauth` and render `auth.oidc.issuer` and
  `auth.oidc.client.id`; register the client with JWT access tokens
  (`access_token_strategy: jwt`), redirect URI `<url>/oidc/callback` and post-logout
  redirect URI `<url>/oidc/login?logged_out=1`;
- render `auth.admin.groups` (and optionally `auth.oidc.groups.filter`,
  `api.remote.egress.allow`) from `juju config`;
- pass `OIDC_CLIENT_SECRET` and, from a Juju secret, `RAG_SESSION_KEY` through the
  Pebble layer `environment`;
- add a NetworkPolicy restricting the remote port to the ingress, and keep OpenSearch
  reachable from ragd only (ragd uses one service account for every user).

`docs/usage.md` in rag-snap ("Remote access and OIDC") documents every key.
`compose/compose.oidc.yaml` runs the listener locally behind a TLS proxy, against a mock
IdP (see `compose/README.md`, "Remote access with OIDC").

### Authorization: the `openfga` relation

Without OpenFGA the remote listener admits administrators only (`auth.admin.groups`).
rag-snap's OpenSpec change `add-openfga-authorization` (branch `feat/container-runtime`,
not yet published to the branch channel) adds teams, per-knowledge-base grants and
instance roles, checked against an [OpenFGA](https://openfga.dev) store. ragd writes its
own authorization model into the store at startup and pins its ID, so the charm only
supplies the store. Missing inputs fail closed: the remote listener is not started and
`GET /1.0/status` says why.

The charm relates to `openfga-k8s` over `openfga`, with the requirer side of
`charms.openfga_k8s.v1.openfga` (`OpenFGARequires(self, store_name="rag-cli")`). The
provider creates the store and answers with:

| Relation data (`OpenfgaProviderAppData`) | Rendered as |
|------------------------------------------|-------------|
| `http_api_url` | `auth.openfga.api.url` (package scope, in `/etc/rag-cli/config.json`) |
| `store_id` | `auth.openfga.store.id` (package scope) |
| `token_secret_id` → secret field `token` | `OPENFGA_API_TOKEN` in the Pebble layer `environment` (never in the config file) |
| `grpc_api_url` | unused: ragd speaks HTTP |

The charm should:

- render the two keys and restart ragd on `openfga_store_created` and on relation
  changes; on `openfga_store_removed`, drop them, which returns the listener to
  admin-only;
- read the token with `get_store_info()` and pass it through the layer, like
  `OIDC_CLIENT_SECRET`;
- keep `auth.openfga.*` out of rag-snap's package-config script, which never registers
  these keys;
- offer adopting existing knowledge bases as an action (assign a base to a team, the
  same call as `PUT /1.0/knowledge/{name}/team`).

ragd has been tested against the `ghcr.io/canonical/openfga` rock at 1.10.1 (what
`openfga-k8s` deploys today) and 1.14.2. `compose/compose.openfga.yaml` runs the
1.14.2 rock locally, and `compose/openfga/setup.sh` does the provider's part (see
`compose/README.md`, "Authorization with OpenFGA"). `docs/usage.md` in rag-snap
("Teams and permissions") documents the roles.

## Tika

The snap runs Tika as an opt-in daemon (`install-mode: disable`). The rock enables
it by default so ragd has a local extractor (`tika.http.host=127.0.0.1`). If the
charm should support an external Tika, it can stop the `tika` Pebble service.
