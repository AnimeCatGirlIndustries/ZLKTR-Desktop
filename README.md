# ZLKTR-Desktop

The desktop application of ZLKTR: a DJ's library on a computer, served to an XDJ-XZ
running `zlktr-xz` over the local network. macOS first. A work in progress:
today the application serves folders of audio to a controller and pairs with it, from
one window on macOS or from lines of text there and on Linux; the library is [planned](docs/plan.md).

```sh
zig build          # on macOS: zig-out/ZLKTR.app, made by Xcode
zig build test     # the tests, on this machine, loopback only; on macOS Xcode's as well
open zig-out/ZLKTR.app
open platforms/macos/ZLKTR.xcodeproj             # or work in Xcode: Run and Test there

zig build -Dshell=headless                       # zig-out/bin/zlktr, no window
ZLKTR_DATA="$(mktemp -d)" zig-out/bin/zlktr
```

On macOS the program is an [Xcode project](docs/spec/macos.md): Zig builds the
application as a static library and Xcode makes the program from it, signs it and
runs its tests. `zig build` drives Xcode, and Xcode asks Zig for the library, so
both make the same thing. It needs Xcode 16 or later. With no signing team named
the program is signed to run on the computer that built it; name a
[team](docs/spec/macos.md#signing) once a computer and every checkout uses it.

| Made | Where | Remove with |
|---|---|---|
| What is installed: `ZLKTR.app`, `bin/zlktr`, `lib/libzlktr.a` | `zig-out/`, or the directory `-p` names | `rm -rf zig-out` |
| Zig's cache, and Xcode's whole build directory in `xcode/` | `.zig-cache/` | `rm -rf .zig-cache`, when no build is running in this checkout |
| Core, as fetched | `zig-pkg/` | `rm -rf zig-pkg`; the next build fetches it |

Every one is inside the checkout and ignored by Git, so a worktree's builds are
its own and removing a worktree removes them. Zig's global cache alone is
outside (`zig env` names it): compiled pieces any checkout may reuse, which Zig
makes again when they are removed. To keep one built program at one place for a
computer, install there: `zig build -p /some/where`.

A debug build is for this computer: its bundle holds Xcode's debug library
beside a small program. `zig build -Doptimize=safe` makes the one to hand on,
whole and for both architectures. The tests are of the debug build either way.

Origin runs the format check, the build and the tests on every pushed branch and
tag, on macOS and on Linux with the headless shell, against the Core commit
`build.zig.zon` names ([workflow](.github/workflows/ci.yml)). What
no test shows is said in the specs ([net.md](docs/spec/net.md#tests)) and in the [development guide](docs/plan.md).

The program a person uses is installed by the umbrella's `tools/desktop`, from the commit its
main pins: no build of a working tree is anyone's installed program.

The temporary directory isolates headless state. To keep the device identity,
choose a persistent application data directory instead. The macOS program reads
the same variable, so a build being tried can keep its files apart from the
person's: `ZLKTR_DATA="$(mktemp -d)" zig-out/ZLKTR.app/Contents/MacOS/ZLKTR`. In the headless shell
use `add` with a folder, `announce` with a local interface's name, and `pair` with
the controller's uid, as its `device` line gives it, and the code it shows. See the
[command reference](docs/spec/app.md) and [development guide](docs/plan.md).

Use Zig 0.17.1. Core is a Zig package and its own `build.zig` makes its
modules. `build.zig.zon` names the one Core commit this tree builds with, and
its hash. The first build fetches it. To take another Core commit:

```sh
zig fetch --save=zlktr_core git+https://github.com/AnimeCatGirlIndustries/ZLKTR-Core#COMMIT
```

To build against a Core checkout while changing both, pass
`--fork=../zlktr-core` to `zig build`, from this component's root: the macOS
program's library is built against it as well. Zig 0.17.1 remembers a fork's
place as an earlier build spelt it, so a build with `--fork` started in another
directory can fail to find the checkout; it says so and stops. Built from
Xcode, name the checkout as `ZIG_FORK` in
`platforms/macos/Config/Local.xcconfig`.

| Path | Holds |
|---|---|
| `src/app/` | the application: no operating system, no toolkit |
| `src/main.zig` | the entry of the headless program |
| `platforms/` | what names a platform: the macOS program and its Xcode project, the headless shell, and the sockets `std.Io` does not carry |
| `build/` | the build, one file a concern |
| `docs/` | start at [docs/README.md](docs/README.md) |
