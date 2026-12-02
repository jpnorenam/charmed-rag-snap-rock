# Charmed rag-cli rock

An OCI image ([rock](https://documentation.ubuntu.com/rockcraft/)) derived from
the [rag-cli snap](https://snapcraft.io/rag-cli). It runs `ragd` (the rag-cli REST
API daemon) and an Apache Tika server under Pebble. It is intended as the workload
of a Juju Kubernetes charm.

> **Status: draft.** The rock has not been packed yet, and `ragd` cannot start in a
> container until rag-cli gets a non-snapctl config backend. See
> [docs/porting-gaps.md](docs/porting-gaps.md).

## Build

```bash
sudo snap install rockcraft --classic
sudo snap install lxd && sudo lxd init --auto
sudo snap install docker yq

rockcraft pack
version="$(yq .version rockcraft.yaml)"
rockcraft.skopeo --insecure-policy copy \
  oci-archive:charmed-rag-snap_${version}_amd64.rock \
  docker-daemon:charmed-rag-snap:${version}
```

## Run

```bash
docker run -d --rm -p 9998:9998 --name rag charmed-rag-snap:${version}
docker exec rag pebble services
tests/smoke.sh
```

| Service | Port / socket | Notes |
|---------|---------------|-------|
| `tika` | `:9998` | Apache Tika server |
| `ragd` | `/var/lib/rag-cli/ragd/unix.socket` | Secrets via service environment: `OPENSEARCH_USERNAME`, `OPENSEARCH_PASSWORD`, `CHAT_API_KEY`, `GEMINI_API_KEY`, `KAPA_API_KEY` |

Mount a persistent volume at `/var/lib/rag-cli`.

## License

rag-cli is distributed under the GPL-3.0 ([licenses/LICENSE-rag-cli](licenses/LICENSE-rag-cli)).
Bundled components keep their own licences (Apache Tika, OpenJDK, Node.js, elasticdump).
