# ZLKTR-Desktop

The desktop application of ZLKTR: a DJ's library on a computer, served to an XDJ-XZ
running [ZLKTR-XZ](../zlktr-xz) over the local network. macOS first. A work in progress:
today the application serves a folder of audio to a controller and pairs with it, from
one window on macOS or from lines of text anywhere; the library is [planned](docs/plan.md).

```sh
zig build          # on macOS: zig-out/ZLKTR.app
zig build test     # the tests, on this machine, loopback only
open zig-out/ZLKTR.app

zig build -Dshell=headless                       # zig-out/bin/zlktr, no window
ZLKTR_DATA=~/.zlktr-desktop zig-out/bin/zlktr    # then, as lines:
share /path/to/audio
announce en0
pair 192.0.2.30:564 123456
```

The commands are in [docs/spec/app.md](docs/spec/app.md).

Needs Zig 0.17.1 and a checkout of [ZLKTR-Core](../zlktr-core)'s repository: the one
beside this one, which inside the ZLKTR umbrella repository is its `zlktr-core` submodule
(`-Dzlktr-core=PATH` names another). Core is built at the commit `core.lock` names,
whatever that checkout holds, so the checkout needs core's whole history.

| Path | Holds |
|---|---|
| `src/app/` | the application: no operating system, no toolkit |
| `src/main.zig` | the entry for every target |
| `platforms/` | what names a platform: the shells, and the sockets `std.Io` does not carry |
| `build/` | the build, one file a concern |
| `docs/` | start at [docs/README.md](docs/README.md) |
