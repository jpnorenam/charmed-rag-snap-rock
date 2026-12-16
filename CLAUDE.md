# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

Packaging metadata for **charmed-rag-snap**, an OCI image (a "rock", built with
[Rockcraft](https://github.com/canonical/rockcraft)) derived from the `rag-cli`
snap. The rock is the workload for a future Juju Kubernetes charm. It runs two
[Pebble](https://github.com/canonical/pebble) services:

- **`ragd`**: the rag-cli REST API daemon (knowledge bases, search, chat, batch
  answers). It talks to OpenSearch, an inference backend and Tika.
- **`tika`**: Apache Tika server, for document text extraction on `:9998`.

There is no application source code here. The binaries are staged from the
published snap (`stage-snaps: rag-cli/latest/edge/container-runtime`), following the
same pattern as [charmed-opensearch-rock](https://github.com/canonical/charmed-opensearch-rock).

## Status: packs, ragd and Tika run

The rock packs (Rockcraft 1.22.1, `ubuntu@26.04`, about 1.33 GB) and `tests/smoke.sh`
passes: Tika answers, and `ragd` serves on its socket from the read-only file config.
The CI workflows have not run yet.

- **Staged from a branch channel.** `rag-cli/latest/edge/container-runtime` carries
  rag-snap `feat/container-runtime` (`RAG_CONFIG_FILE`, `RAG_STATE_DIR`; gaps G1, G2,
  G6). When that branch merges and reaches `latest/edge`, switch `stage-snaps` back.
  The branch snap must be published with build info (`snap/manifest.yaml`), or the
  pack fails on purpose at the manifest copy.
- **Reachable through an opt-in remote OIDC listener.** Since rag-cli revision 47
  (rag-snap `d0e8530`), ragd can serve the API and UI on a remote listener behind an
  ingress, authenticated by OIDC, enabled only through `RAG_CONFIG_FILE`. That answers
  gap G4/G5; `compose/compose.oidc.yaml` exercises it locally. The charm side (ingress
  and `oauth` relations) is not written yet.
- **Verified layout** of the staged snap: `/opt/rag-cli/bin/{rag,ragd}`,
  `/opt/tika/tika-server.jar`, `/usr/lib/jvm/java-21-openjdk-amd64`,
  `/usr/bin/elasticdump`, `/usr/bin/curl`, the `snap.rag-cli/` metadata directory, and
  the Pebble layer `001-rockcraft-charmed-rag-snap.yaml`. Processes run as UID 584792.
- **How Rockcraft stages a snap:** the snap's `bin/` becomes `usr/bin/` (usrmerge),
  so its shell wrappers land in `usr/bin/`. `organize` still accepts `bin/<file>`
  through the `bin -> usr/bin` symlink. Snap metadata lands at the root as
  `meta.<snap>/` and `snap.<snap>/`, one pair for each staged snap, including the
  `yq` snap that rag-snap stages.

### Host setup for packing

On a host that also runs Docker, Docker's `FORWARD DROP` policy blocks internet
access from the LXD build instance. The pack then fails pulling the base image
(i/o timeout to `public.ecr.aws`). Allow `lxdbr0` through the `DOCKER-USER` chain:

```bash
sudo iptables -I DOCKER-USER -i lxdbr0 -j ACCEPT
sudo iptables -I DOCKER-USER -o lxdbr0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
```

These rules are lost on reboot unless you persist them. `tests/smoke.sh` also needs
`yq` on the host (`sudo snap install yq`).

Read `docs/porting-gaps.md` before changing anything about how ragd is configured,
started or reached.

## Sibling repositories

- **`../rag-snap`** is the source of truth for the workload. Read `../rag-snap/CLAUDE.md`
  and `../rag-snap/snap/snapcraft.yaml` before changing the rock. Changes that make
  rag-cli container-friendly (config backend, state dir, listeners) belong
  **upstream in rag-snap**, not as workarounds here. Propose them there as
  separate PRs. Do not edit `../rag-snap` from this repository's tasks unless asked.
- **charmed-opensearch-rock** is the structural reference: `rockcraft.yaml` from
  `stage-snaps`, `usr/share/rocks` security manifests, CI (build → Trivy scan + SBOM
  → test) and GHCR publishing.
- **Rockcraft docs:** https://github.com/canonical/rockcraft/tree/main/docs. The
  `rockcraft.yaml` reference is generated from `rockcraft/models/project.py`, so
  check the source when the docs only show a `kitbash-field` directive.

## Common commands

```bash
sudo snap install rockcraft --classic          # needs LXD: sudo lxd init --auto
rockcraft pack -v                              # -> charmed-rag-snap_<version>_amd64.rock
rockcraft pack --debug                         # drop into the build env on failure
rockcraft clean                                # after changing parts or stage-snaps

version="$(yq .version rockcraft.yaml)"
rockcraft.skopeo --insecure-policy copy \
  oci-archive:charmed-rag-snap_${version}_amd64.rock \
  docker-daemon:charmed-rag-snap:${version}

tests/smoke.sh                                 # run the image and check it
docker exec -it <container> pebble services    # service state inside the container
docker exec -it <container> pebble logs -n 100
shellcheck scripts/*.sh tests/*.sh
```

The `rock-iterate` skill (`.claude/skills/rock-iterate/`) walks through the
pack → load → run → inspect loop.

## Layout

- `rockcraft.yaml` defines three parts:
  - `rag-cli-snap` stages the snap, moves its binaries to `/opt/rag-cli/bin/`
    (`rag`, `ragd`), drops the snap's shell wrappers from `usr/bin/`, the
    `yq` binary and the snap metadata directories, and writes the security
    manifests to `/usr/share/rocks/`. Copying the manifests fails the build if
    they are missing. When rag-snap adds a wrapper under `apps/` or stages
    another snap, add it to the `stage` filter.
  - `state-dirs` creates `/var/lib/rag-cli` (state) and `/etc/rag-cli` (config),
    owned by 584792.
  - `entry` installs `scripts/` to `/usr/bin/`.
- `scripts/start-ragd.sh` and `scripts/start-tika.sh` are the Pebble entrypoints.
  They replace the snap's `apps/*.sh`.
- `tests/smoke.sh` is the post-pack check, used locally and in CI. It mounts
  `tests/config/` as `/etc/rag-cli`, standing in for the config the charm renders.
- `docs/porting-gaps.md` lists every snapd assumption in rag-cli and how the rock
  handles it.
- `.github/workflows/`: `ci.yaml` (build, Trivy scan and SBOM, smoke test) and
  `release.yaml` (publish to GHCR after CI passes).
- `licenses/` holds the rag-cli licence (GPL-3.0) and the packaging licence.

## Rules for this rock

- **Never set `SNAP` in the image environment.** rag-cli treats a non-empty `$SNAP`
  as "inside a snap" and calls `snapctl`. Setting `SNAP_VERSION` inside
  `start-ragd.sh` is a deliberate, documented bridge (G9). Don't add more `SNAP_*`
  variables without recording them in `docs/porting-gaps.md`. Config and state use
  `RAG_CONFIG_FILE` and `RAG_STATE_DIR`, set in the image environment.
- **Base matches the snap.** rag-cli is `core26`, so the rock is `ubuntu@26.04`.
  The staged JDK and other debs inside the snap link against that release. If the
  snap's base changes, change the rock's base in the same PR.
- **usrmerge:** on `ubuntu@26.04`, `bin` → `usr/bin`. The `nil` and `dump` plugins
  are exempt from Rockcraft's usrmerge handling, so never stage files into a
  top-level `bin/`, `lib/` or `lib64/`. Organize them under `usr/` or `opt/`.
- **Non-root:** `run_user: _daemon_` (UID/GID 584792) is built into Rockcraft. Do
  not `useradd` it. Anything a service writes must be owned by 584792.
  The snap ran ragd as root and Tika through `setpriv`. Neither applies here.
- **`juju config` owns all configuration.** The charm renders `/etc/rag-cli/config.json`.
  It is read-only to rag-cli, and nothing in the image may write to it or seed defaults
  into it. See "Config ownership" in `docs/porting-gaps.md`.
- **Secrets never go in `rockcraft.yaml`, scripts or files in the image.**
  `OPENSEARCH_USERNAME`, `OPENSEARCH_PASSWORD`, `CHAT_API_KEY`, `GEMINI_API_KEY`
  and `KAPA_API_KEY` come from the Pebble service environment, which the charm sets.
  The same rule as rag-snap: no baked-in defaults, which would shadow
  operator-supplied values.
- **Version:** `version:` tracks the snap version staged from the channel. Bump
  it when the snap's `version:` changes. `stage-snaps` cannot pin a revision, so
  the staged `manifest.yaml` in `/usr/share/rocks/` is the only record of what was
  built. Keep that step.
- Keep `tests/smoke.sh` the single source of the runtime checks. CI calls it
  rather than duplicating assertions inline (unlike the opensearch reference).
- Shell scripts use `set -euo pipefail` and must pass `shellcheck`.

## Verifying changes

A change to `rockcraft.yaml` or `scripts/` is done only after `rockcraft pack`
succeeds and `tests/smoke.sh` passes on the packed image. Report which of the two
you actually ran. Packing needs LXD and takes minutes. If you cannot run it, say
so, rather than reasoning that the YAML "should" work. For YAML-only checks
without a pack, `yq . rockcraft.yaml` catches syntax errors, but not schema errors.

## Open decisions

These are tracked in `docs/porting-gaps.md`. Do not settle them silently in code:

1. G1: the config backend for ragd outside snapd. This is decided: a read-only file
   store rendered by the charm from `juju config`. It is proposed upstream in rag-snap on
   the branch `feat/container-runtime`, as the OpenSpec change
   `add-container-runtime-support`. It is implemented (commit `55f141d`) and published to
   the branch channel `rag-cli/latest/edge/container-runtime`, which the rock stages. It
   is not merged into rag-snap `main` or published to `latest/edge` yet.
2. G4/G5: how the charm, and anything else in the cluster, reaches ragd. This is
   decided: an opt-in remote listener upstream, authenticated by OIDC (rag-snap
   OpenSpec change `add-oidc-authentication`, branch `feat/container-runtime`,
   published as revision 47 of the branch channel). Not merged into rag-snap `main`.
3. The rock name (`charmed-rag-snap`, after this repo; the snap is `rag-cli`). The
   GHCR namespace is decided: `ghcr.io/jpnorenam`, the repo owner, because the
   release workflow's `GITHUB_TOKEN` can push only there. Moving to an org means
   transferring the repo.
4. The licence of the packaging metadata. rag-cli itself is GPL-3.0.
