# Desktop discovery and reciprocal pairing

Work on branch `ninep-resume`, based on `main` at `4f5f601`. The worktree is
`<desktop>/.tmp/ninep-resume`. This continues the XZ browser branch's integration
requirements without changing the running desktop server or the controller.

`zlktr serve` now has one process identity for its outgoing pairing, its 9P
server and its DNS-SD advertisement. The controller's NETWORK > PAIR code is
entered on the desktop. After mutual confirmation, the desktop keeps the shared
key in the server's in-memory session table, keyed by the controller identity.
The controller can then resume back into the desktop server and browse
`lib/<library>/audio` without a second code. A desktop restart still requires a
new pairing; keys are not written to disk.

For example, using documentation addresses in place of the real interfaces:

```sh
zig build
zig-out/bin/zlktr serve --root /path/to/audio --port 5640 \
  --listen-any --i-know-it-is-unsealed \
  --advertise 192.0.2.20 --name Studio --pair 192.0.2.30:564
```

The command prompts for the controller's code. `--pair-code NNNNNN` can supply
it instead; this is separate from `--code`, which controls the desktop server's
own development pairing code. `--advertise` requires the explicit IPv4 address
of the local interface to use. The socket joins mDNS on that interface and
shares port 5353 with the system responder. Address changes require restarting
the command with the new interface address.

Each announcement and answer contains PTR, SRV, TXT (`uid`, `kind=desktop`,
`name`) and A records together, as the current XZ decoder requires. Two startup
announcements are sent a second apart. Query replies refresh the TTLs; there is
no periodic unsolicited broadcast. Clean cancellation, including SIGINT and
SIGTERM, sends a best-effort TTL-zero goodbye. These behaviors follow
[RFC 6762 sections 8 and 10](https://www.rfc-editor.org/rfc/rfc6762.html).

The platform-specific socket setup and signals are in
`platforms/posix/Network.zig`, selected by the build target. The application
uses the supplied socket through `std.Io`. The small pure mDNS codec and its
synthetic reference vectors were copied unchanged from the XZ browser
checkout's `src/deck/net/mdns.zig` and `testdata/mdns.txt`, checked at `8f4ffd9`.
Promotion of this codec to shared core remains a coordinated follow-up;
this branch makes no shared-core changes. Pairing and the 9P protocol still use
core's implementations.

## Verification and remaining limits

- Native build and `zig build test --summary all`: 14/14 tests passed.
- Reciprocal loopback test: a controller accepts one outgoing code pairing,
  rejects a wrong identity and a wrong resume key, then resumes back, reads the
  selected 150,000-byte file and reconnects using the retained key. The desktop
  issues no second code.
- Cancellation test and a real process check: an idle TCP peer no longer keeps
  the process alive after SIGTERM. Stream reader/writer errors retain their
  underlying cancellation cause.
- `python3 tools/check-discovery-peer.py --xz /path/to/ninep-browser`: the
  current XZ decoder recognizes the desktop advertisement and removes it on the
  TTL-zero goodbye. The check imports the peer's source without writing to it.
- A Linux x86_64-musl cross-build passed; Linux runtime behavior is untested.
- The native multicast smoke check currently fails with `HostUnreachable` on
  the first announcement. A Python socket with the same interface and socket
  options sends successfully. Both direct C `sendto` and `std.Io` fail in a
  native diagnostic process. The cause is unresolved; local-network permission
  is a possibility, not an established diagnosis. Live discovery, live query
  replies and live withdrawal are not yet verified.

Run the independent packet check with:

```sh
uv run tools/check-discovery.py --interface 192.0.2.20 \
  --evidence /path/to/xz-vault/runs/zlktr-desktop/new-run
```

It starts a separate temporary server with synthetic data, checks packets with
python-zeroconf 0.136.0, compares the advertised identity with the 9P challenge,
and checks withdrawal while a TCP connection is idle. Captures and process
output stay in the vault. The first failed run is at
`<projects>/xz-vault/runs/zlktr-desktop/20261125-discovery-pairing/`; its README
describes the evidence. No unit playback trial was performed here.

This remains an unsealed development server, with one connection at a time and
whole-file reads on open. The earlier readiness probes were recovered unchanged
from `/private/tmp/zlktr-ninep-readiness-20261125.iOA5HL` into `test/readiness/`.
They have not been run in this branch and are not part of the normal test suite;
their passing assertions characterize suspected defects, not readiness.
