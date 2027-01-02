# Desktop

Start with the [development guide](docs/plan.md) and the [spec](docs/README.md) of what you
change. Work on a component branch in an umbrella worktree. A change across components shares one.

## One path

- Each thing is done one way. A change that supersedes something removes it: no alias, no second
  form of a command, no setting nobody sets, no stand-in for a system nothing is built for.
- Nothing is kept for an older version: formats, settings and protocols change outright.
- Nothing is built ahead of its use, and a document states what is built. What is not is a row
  under Proposed or Open.
- Look in Core first. What is pure, or what a deck could run, is Core's: `build.zig.zon` names the
  one commit. Move it with `zig fetch --save`, or try both with `--fork=../zlktr-core`.
- What only tests need is in `src/app/net/testing.zig` or the test file, never in the program.

## Where a change goes

- The application's owner (`src/app/App.zig`) alone changes its state. Shells post commands, one
  line of text each, and draw what is published. What waits runs in a task, never in the owner.
- Bound each request's work and memory. A disk, a device or a conversion holds up its own task alone.
- A published section goes from `State.zig` through `platforms/macos/zlktr.h`, `Bridge.zig` and
  `Sections.swift` to the window, and is a line in `platforms/headless/Shell.zig`.
- What names an operating system is under `platforms/`. Xcode takes each Swift file under
  `platforms/macos/App` and `Tests`: the project file lists none.

## Check

- Reproduce the behaviour in a focused test, see it fail, make it pass and simplify. Use generated
  files, temporary directories and loopback: no personal settings, real library or network device.
- `zig fmt --check src build build.zig platforms`, then `zig build test -Dshell=headless -j2`.
  Without `-Dshell=headless` Xcode's tests run too, and open a window on the Mac's screen: origin
  runs them on every push.
- From the umbrella, `tools/test desktop-deck` for a change to serving, pairing, discovery or plays:
  it runs this program against the deck's own.
- A run of the program has its files where `ZLKTR_DATA` names. Never read or write a person's own
  under `~/Library/Application Support/ZLKTR`. No test opens the program through the system.
- Update the spec with the change, and what remains unchecked in the development guide.

## Land

- Push the branch, have a fresh reviewer read the commits, answer each finding, and land on origin's
  green run of that commit with the umbrella's `tools/land zlktr-desktop COMMIT --review NAME`.
- The program a person uses comes from the umbrella's main by `tools/desktop`, in
  `~/Applications`. A working tree's own stays in its `zig-out`, and is never installed.
- Once every commit on your topic branch is on main, delete the branch here and on origin. At
  the task's end remove `.zig-cache`, `zig-out` and `zig-pkg`.
- Keep personal identifiers, credentials, recordings, raw captures and machine paths out of Git.
