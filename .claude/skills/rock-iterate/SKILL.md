---
name: rock-iterate
description: Pack the charmed-rag-snap rock, load it into Docker, run it and inspect the Pebble services. Use after any change to rockcraft.yaml or scripts/, or when debugging a failed pack or a service that won't start.
---

# Pack → load → run → inspect

Run from the repository root.

1. **Pack.** `rockcraft pack -v`. After changing `stage-snaps`, `stage-packages`
   or `organize`, run `rockcraft clean` first. A stale part cache hides the change.
   On a failure inside a part, rerun with `rockcraft pack --debug` to get a shell
   in the build environment, and inspect `$CRAFT_PRIME`.
2. **Check the prime layout** when paths are in doubt. Look inside the packed rock
   rather than guessing:
   ```bash
   version="$(yq .version rockcraft.yaml)"
   docker run --rm --entrypoint /bin/bash charmed-rag-snap:${version} -c \
     'ls -la /opt/rag-cli/bin /opt/tika /usr/lib/jvm /usr/share/rocks'
   ```
3. **Load into Docker.**
   ```bash
   rockcraft.skopeo --insecure-policy copy \
     oci-archive:charmed-rag-snap_${version}_amd64.rock \
     docker-daemon:charmed-rag-snap:${version}
   ```
4. **Smoke test.** `tests/smoke.sh`. It mounts `tests/config/` as the rendered
   config and checks Tika, `rag --version` and ragd on its socket.
5. **Inspect a running container.**
   ```bash
   docker run -d --name rag-dev charmed-rag-snap:${version}
   docker exec rag-dev pebble services
   docker exec rag-dev pebble logs -n 100 ragd
   docker exec rag-dev pebble logs -n 100 tika
   docker rm -f rag-dev
   ```

Report the result of each step you ran (pass/fail with the relevant output). A
step you skipped, for example because LXD was unavailable, is reported as skipped,
not as passed.
