# Installation

Build locally with the repo recipes (`.make.lua`, via [oslo](https://github.com/termworks/oslo)):

```sh
nix develop .#ci
oslo make build
```

(Inside an `oslo` prompt in the repository, `make` runs `oslo make` directly.)

The static musl binary is written to `./temp`. For a faster dynamic build against the host libc
while iterating, use `oslo make build-gnu`.

Run the local verification gate:

```sh
oslo make verify
oslo make build
oslo make clean
```

Install the binary into `~/.local/bin`:

```sh
oslo make install
```

Initialize your unified store (or clone your existing store repo):

```sh
temp init
# or: temp store init --from owner/repo
```
