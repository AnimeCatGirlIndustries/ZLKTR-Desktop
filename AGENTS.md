# Desktop

Start with [development](docs/plan.md) and the relevant [spec](docs/README.md).
Use a component branch. Cross-component changes share an umbrella worktree
with independent clones. Keep edits in the active worktree.

- Reproduce the behavior in a focused test, make it pass and simplify.
  Use generated files, temporary stores and loopback peers. Keep tests
  independent of personal settings, real libraries and network devices.
- Keep state changes in the application owner. Shells post commands and
  draw published state. Isolate platform calls under `platforms/`.
- Keep scans, database operations and networking away from the audio
  callback. Bound work and memory before playback. Never wait, allocate,
  log or perform I/O on a real-time path.
- Keep shared formats and pure deck logic in Core. `build.zig.zon` names
  the Core commit. Move it with `zig fetch --save`, then verify the build.
- Run `zig fmt --check src build build.zig platforms` and `zig build test`.
  Build affected shells. On macOS that one command also builds the program
  with Xcode and runs its tests. Add Swift files under `platforms/macos/App`
  or `Tests` and Xcode takes them: the project file lists no source.
  Update the contract and record remaining checks
  in the development guide.
- Keep personal identifiers, credentials, recordings, raw captures and
  machine paths private. Land and push verified changes without a separate
  approval round. Follow umbrella rules for pins and preserve unrelated work.
