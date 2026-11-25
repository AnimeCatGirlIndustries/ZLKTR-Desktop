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

Discovery opens its socket after the TCP listener is ready. A join, send or
receive failure closes that attempt's socket and retries after 1, 2, 4, 8, 16,
then at most 30 seconds. The delay resets after an attempt has stayed announced
for at least a minute. Diagnostics identify the failing stage and error; the
first successful send produces the announcement status. The 9P listener,
active connection, identity and retained keys survive these discovery failures.
Cancellation interrupts a retry wait. Each announced attempt sends a best-effort
goodbye before closing. Concurrent discovery and connection log lines are
serialized; an output failure still ends the server.

Each announcement and answer contains PTR, SRV, TXT (`uid`, `kind=desktop`,
`name`) and A records together, as the current XZ decoder requires. Two startup
announcements are sent a second apart. Query replies refresh the TTLs; there is
no periodic unsolicited broadcast. Clean cancellation, including SIGINT and
SIGTERM, sends a best-effort TTL-zero goodbye. These behaviors follow
[RFC 6762 sections 8 and 10](https://www.rfc-editor.org/rfc/rfc6762.html).

The platform-specific socket setup and signals are in
`platforms/posix/Network.zig`, selected by the build target. The application
uses a socket factory through `std.Io`. The mDNS codec and wire constants now
come from `core.mdns` and `core.constants.mdns`, requiring core commit `895459b`
or later. The copied desktop codec and vectors have been removed; core owns
their tests and independent reference data. Query decoding uses caller-owned
storage reused across packets and retries, and answers only IN/ANY questions.
Core preserves class, section, QU and TC information for the future responder,
validates the entire TXT structure, and rejects unsupported opcodes/response
codes. This branch makes no shared-core changes.

## Verification and remaining limits

- Native build and `zig build test --summary all`: 11/11 desktop tests passed
  after shared codec adoption. The five copied codec tests moved out of this
  suite; core's handoff reports 165/165 host and 165/165 ARMv7 tests passed.
- Reciprocal loopback test: a controller accepts one outgoing code pairing,
  rejects a wrong identity and a wrong resume key, then resumes back, reads the
  selected 150,000-byte file and reconnects using the retained key. The desktop
  issues no second code.
- That loopback test now holds an authenticated connection across discovery
  retries, reads the selected file, then reconnects with the retained key.
  Injected open/send/receive failures also check bounded backoff, socket cleanup
  and goodbye ordering on cancellation.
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
  native diagnostic process. A later `NWConnection` probe to the local default
  gateway reports `localNetworkDenied`, establishing an OS permission blocker
  for native LAN access from this session. Raw multicast must be rechecked
  after access is enabled. Live discovery, query replies and withdrawal are
  not yet verified.
- A C diagnostic built with Apple's SDK reproduces `EHOSTUNREACH` and confirms
  the selected interface socket option. An `NWBrowser` diagnostic reaches
  `ready`, without reporting policy denial; this does not establish permission
  for raw multicast. No permission settings were changed.
- A separate native server reproduced send failures and retried at 1, 2 and 4
  seconds while the same TCP connection completed 9P version exchanges before
  and after the failures. SIGTERM then exited zero with that peer idle.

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
The lifecycle checks and SDK diagnostics are at
`<projects>/xz-vault/runs/zlktr-desktop/20261125-discovery-lifecycle/`.

This is the first desktop slice of core's MC5 work. Automatic interface/address
change handling, receive interface/destination metadata, probing/conflict
handling, QU/legacy replies, suppression and randomized response timing remain
open. The four-record bundles and existing query response timing are preserved
for the current XZ decoder while core develops the shared cache and responder.

This remains an unsealed development server, with one connection at a time and
whole-file reads on open. The earlier readiness probes were recovered unchanged
from `/private/tmp/zlktr-ninep-readiness-20261125.iOA5HL` into `test/readiness/`.
They have not been run in this branch and are not part of the normal test suite;
their passing assertions characterize suspected defects, not readiness.
