"""Run the desktop advertisement against a current XZ discovery decoder.

    python3 tools/check-discovery-peer.py --xz /path/to/zlktr-xz

The peer is imported from its checkout without writing to it. The test filter
selects only this contract; it does not build or run the XZ hardware subsystems.
"""
import argparse
import subprocess
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--xz", required=True, type=Path)
    parser.add_argument("--core", type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    common = Path(subprocess.check_output(
        ["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
        cwd=root, text=True).strip())
    core = (args.core or common.parent.parent / "zlktr-core").resolve()
    return subprocess.call([
        "zig", "test", "--test-filter", "desktop discovery consumed",
        "--dep", "app", "--dep", "deck", "--dep", "zlktr_core",
        "-Mroot=test/discovery-peer.zig",
        "--dep", "zlktr_core", "-Mapp=src/app/root.zig",
        "--dep", "zlktr_core", f"-Mdeck={args.xz.resolve()}/src/deck/root.zig",
        f"-Mzlktr_core={core}/src/root.zig",
    ], cwd=root)


if __name__ == "__main__":
    raise SystemExit(main())
