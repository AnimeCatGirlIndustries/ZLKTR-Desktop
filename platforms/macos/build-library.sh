#!/bin/sh
# The Xcode project's first build phase: the application as a static library, built by Zig
# for each architecture Xcode is building and joined into one file the program links
# (docs/spec/macos.md, The Xcode project). Xcode gives the settings named here.
set -eu

# ZIG names Zig. Left as the bare `zig`, it is looked for where Xcode's own PATH does not
# reach; a path that was named and is not there is an error, never replaced by another.
zig=$(command -v "${ZIG:-zig}" || true)
if [ "${ZIG:-zig}" = zig ]; then
    for candidate in "$HOME/.local/bin/zig" /opt/homebrew/bin/zig /usr/local/bin/zig; do
        if [ -z "$zig" ] && [ -x "$candidate" ]; then zig=$candidate; fi
    done
fi
[ -n "$zig" ] || {
    echo "error: Zig was not found as ${ZIG:-zig}: set ZIG to its path in platforms/macos/Config/Local.xcconfig" >&2
    exit 1
}

case $CONFIGURATION in
    Debug) optimize=debug ;;
    *) optimize=safe ;;
esac

set --
for arch in $ARCHS; do
    case $arch in
        arm64) cpu=aarch64 ;;
        x86_64) cpu=x86_64 ;;
        *) echo "error: no Zig target is known for the architecture $arch" >&2; exit 1 ;;
    esac
    # ZIG_JOBS, when set, is the most this build does at once. ZIG_FORK, when set, is a
    # Core checkout to build against in place of the commit build.zig.zon names: a path,
    # whole or relative to this component's root.
    (cd "$SRCROOT/../.." && "$zig" build lib ${ZIG_JOBS:+"-j$ZIG_JOBS"} ${ZIG_FORK:+"--fork=$ZIG_FORK"} "-Dtarget=$cpu-macos.$MACOSX_DEPLOYMENT_TARGET" "-Doptimize=$optimize" --prefix "$DERIVED_FILE_DIR/zig-$arch")
    set -- "$@" "$DERIVED_FILE_DIR/zig-$arch/lib/libzlktr.a"
done

# The file the program links is replaced only when the library changed.
lipo -create "$@" -output "$DERIVED_FILE_DIR/libzlktr.a.new"
if cmp -s "$DERIVED_FILE_DIR/libzlktr.a.new" "$DERIVED_FILE_DIR/libzlktr.a"; then
    rm "$DERIVED_FILE_DIR/libzlktr.a.new"
else
    mv "$DERIVED_FILE_DIR/libzlktr.a.new" "$DERIVED_FILE_DIR/libzlktr.a"
fi
