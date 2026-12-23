# ZLKTR-Desktop

The desktop application of ZLKTR: a DJ's library on a computer, served to an XDJ-XZ
running `zlktr-xz` over the local network. macOS first. A work in progress:
today the application serves a folder of audio to a controller and pairs with it, from
one window on macOS or from lines of text anywhere; the library is [planned](docs/plan.md).

```sh
zig build          # on macOS: zig-out/ZLKTR.app
zig build test     # the tests, on this machine, loopback only
open zig-out/ZLKTR.app

zig build -Dshell=headless                       # zig-out/bin/zlktr, no window
ZLKTR_DATA="$(mktemp -d)" zig-out/bin/zlktr
```

Origin runs the format check, the build and the tests on every pushed branch and
tag, on macOS and on Linux with the headless shell, against the Core commit
`build.zig.zon` names ([workflow](.github/workflows/ci.yml)).

The temporary directory isolates headless state. To keep the device identity,
choose a persistent application data directory instead. In the headless shell
use `share` with a folder, `announce` with a local interface, and `pair` with
the controller address and displayed code. See the
[command reference](docs/spec/app.md) and [development guide](docs/plan.md).

Use Zig 0.17.1. Core is a Zig package and its own `build.zig` makes its
modules. `build.zig.zon` names the one Core commit this tree builds with, and
its hash. The first build fetches it. To take another Core commit:

```sh
zig fetch --save=zlktr_core git+https://github.com/AnimeCatGirlIndustries/ZLKTR-Core#COMMIT
```

To build against a Core checkout while changing both, pass
`--fork=../zlktr-core` to `zig build`.

| Path | Holds |
|---|---|
| `src/app/` | the application: no operating system, no toolkit |
| `src/main.zig` | the entry for every target |
| `platforms/` | what names a platform: the shells, and the sockets `std.Io` does not carry |
| `build/` | the build, one file a concern |
| `docs/` | start at [docs/README.md](docs/README.md) |
