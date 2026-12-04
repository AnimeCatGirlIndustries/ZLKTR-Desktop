# ZLKTR-Desktop

The desktop application of ZLKTR: a DJ's library on a computer, served to an XDJ-XZ
running [ZLKTR-XZ](../zlktr-xz) over the local network. macOS first. A work in progress:
today it serves a folder of audio to a controller and pairs with it; the application and
its window are [planned](docs/plan.md).

```sh
zig build          # the program
zig build test     # the tests, on this machine, loopback only
```

Needs Zig 0.17.1 and a checkout of [ZLKTR-Core](../zlktr-core) beside this one
(`-Dzlktr-core=PATH` names another).

| Path | Holds |
|---|---|
| `src/app/` | the application: no operating system, no toolkit |
| `platforms/` | what names a platform |
| `build/` | the build, one file a concern |
| `docs/` | start at [docs/README.md](docs/README.md) |
