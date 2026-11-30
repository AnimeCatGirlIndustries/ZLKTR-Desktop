# Desktop discovery and reciprocal pairing

**Since 2026-11-30 the records are zlktr-core's.** `src/app/net/Discovery.zig` drives
`core.discovery`, the machine the deck runs, and `Advertisement.zig` is gone: the
announcements, answers and the browse for `_zlktr._tcp` are core's, and the desktop keeps
its socket, interface checks, answer hold, retry and log. `zlktr serve --advertise` now
also hears decks, and logs each as `heard deck "<name>" <uid> at <address>:<port>`, the
address `--pair` wants. IPv4 only, as the deck announces today; both families are agreed in
core's docs/spec/discovery.md and come when the deck's IPv6 does. What follows is the
branch's record from before that change.

Work on branch `ninep-resume`, based on `main` at `4f5f601`. The worktree is
`<desktop>/.tmp/ninep-resume`. This continues the XZ browser branch's integration
requirements without changing the running desktop server or the controller.

Unit integration and discovery diagnostics use direct LAN routes. Tunnels, VPN
routing, SSH port forwarding, proxies and tunneled diagnostic workarounds are
prohibited. SSH used for unit management has forwarding, tunnel and proxy
options disabled; it carries no forwarded 9P or mDNS traffic.

`zlktr serve` now has one process identity for its outgoing pairing, its 9P
server and its DNS-SD advertisement. The controller's NETWORK > PAIR code is
entered on the desktop. After mutual confirmation, the desktop keeps the shared
key in the server's in-memory session table, keyed by the controller identity.
The controller can then resume back into the desktop server and browse
`lib/<library>/audio` without a second code. A desktop restart still requires a
new pairing; keys are not written to disk.

For example, selecting a macOS interface by name and using a documentation
address in place of the controller's real address:

```sh
zig build
zig-out/bin/zlktr serve --root /path/to/audio --port 5640 \
  --listen-any \
  --advertise en0 --name Studio --pair 192.0.2.30:564
```

The command prompts for the controller's code. `--pair-code NNNNNN` can supply
it instead; this is separate from `--code`, which controls the desktop server's
own development pairing code. `--advertise` accepts an interface name or one
of its currently assigned IPv4 addresses. An address is resolved to a unique
interface name at startup. The socket joins mDNS on that interface and shares
port 5353 with the system responder.

Discovery follows the selected name through address changes and interface
loss/rejoin. It retains the selected address while present; if it disappears,
exactly one usable replacement address is required. Ambiguous choices are
reported and retried. It never follows a default-route change to another named
interface. The platform snapshot is bounded to 64 IPv4 rows and 512 total
address-list entries, and refuses overflow rather than choosing a partial result.

While announced, interface checks run at most a second apart, including when
UDP is idle and before a delayed reply is sent. A change withdraws the old
advertisement where possible, closes its socket, then rejoins and advertises
the new address with the same server identity and actual listening port.
Existing TCP connections remain subject to underlying network loss; discovery
does not reset the listener or retained pairing keys.

macOS uses media status where supported, otherwise UP/RUNNING flags. Linux
also uses the carrier-change counter when sysfs supplies it. Polling can miss
a brief macOS down/up cycle with the same address between checks; a route-event
adapter remains a follow-up.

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
uses interface, socket and receive callbacks through `std.Io`. The adapter
preserves source address/port, destination, ingress interface, TTL and both
payload/control truncation flags. Missing metadata remains explicit. Replies
require the selected ingress interface and either the multicast group or that
interface's own address as destination; truncated or unknown-scope packets are
dropped. Future responder policy owns QU/legacy reply routing and TTL/source rules.

The mDNS codec and wire constants come from `core.mdns` and
`core.constants.mdns`, requiring core commit `7dc9718` or later for the current
test suite, including zero-capacity message tables. The copied desktop codec
and vectors have been removed; core owns
their tests and independent reference data. Query decoding uses caller-owned
storage reused across packets and retries, and answers only IN/ANY questions.
Core preserves class, section, QU and TC information for the future responder,
validates the entire TXT structure, and rejects unsupported opcodes/response
codes. This branch makes no shared-core changes.

## Verification and remaining limits

- Native build and `zig build test --summary all`: 20/20 tests passed: 12
  application, one CLI and seven platform tests. Core's `7dc9718` handoff
  reports 169/169 host and 169/169 ARMv7 tests passed separately.
- Reciprocal loopback test: a controller accepts one outgoing code pairing,
  rejects a wrong identity and a wrong resume key, then resumes back, reads the
  selected 150,000-byte file and reconnects using the retained key. The desktop
  issues no second code.
- That loopback test now holds an authenticated connection across discovery
  retries, reads the selected file, then reconnects with the retained key.
  Injected open/send/receive failures also check bounded backoff, socket cleanup
  and goodbye ordering on cancellation.
- Interface tests cover a replacement address during a pending query, idle
  interface loss, unavailable startup and rejoin with a new interface index.
  They check identity/port preservation, complete records, old-address goodbye
  before close and recovery even when the goodbye send fails. The reciprocal
  loopback test changes the resolved address between failed socket attempts.
- Native kernel loopback checks verify source port, destination, ingress index,
  received TTL, payload truncation and cancellation before a receive deadline.
  Local interface/media queries are exercised without changing any interface.
- Cancellation test and a real process check: an idle TCP peer no longer keeps
  the process alive after SIGTERM. Stream reader/writer errors retain their
  underlying cancellation cause.
- `uv run tools/check-discovery-peer.py --xz /path/to/ninep-browser`: the
  current XZ decoder recognizes the desktop advertisement and removes it on the
  TTL-zero goodbye. The check imports the peer's source without writing to it.
- A Linux x86_64-musl cross-build passed; Linux runtime behavior is untested.
- The native multicast smoke check passes from the user's terminal with the
  pinned `2d1e8fe` executable. An independent decoder receives both startup
  announcements and a PTR query reply, checks the advertised identity against
  the 9P challenge, and observes a complete TTL-zero goodbye and clean shutdown
  with an idle TCP connection. This establishes native sending and host-side
  multicast reception on the selected interface. The later physical trial below
  establishes unit discovery, the authenticated return connection and LOAD.
- Earlier runs failed with `HostUnreachable` at the first announcement. Both
  direct C `sendto` and `std.Io` failed in native diagnostic processes while a
  Python socket with the same interface and options sent successfully. A native
  `NWConnection` probe established `localNetworkDenied` in the agent's terminal
  context, including a fresh check before the user's successful run. The cause
  of the changed outcome in the user's terminal has not been established;
  permission status is specific to the process context checked.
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
The interface slice's build, peer and separate-process evidence is at
`<projects>/xz-vault/runs/zlktr-desktop/20261125-discovery-interfaces/`.
The successful native terminal recheck, including four raw packet captures and
`result.json`, is at
`<projects>/xz-vault/runs/zlktr-desktop/20261125-native-recheck/terminal.oxQXeh/`.
The preceding `terminal.nY9H72` run in the same sitting records announcement
send failures and retries. The check starts its own temporary server, so it
does not require the user's library server to be running.

The first physical RAM trial of XZ implementation `383b829` stopped at the
PAIR control. The operator could switch tabs by touch, but touching PAIR did
nothing. Fresh network state had no published pairing snapshot; controls kept
pairing unavailable until reading one, while the network thread published one
only after a pairing change. The drawing path nevertheless labelled PAIR ready
from its publication pointer. XZ owns the initial-state publication fix and a
fresh-start integration regression. No valid code, reciprocal pairing, browser
navigation or network LOAD was reached in this trial. A local cached-track log
entry is not network playback evidence.

The unit had both a link-local and an assigned private LAN address. Its route
to the desktop used the assigned LAN address; multicast used the link-local
source on the same Ethernet interface. The single-address display obscured
that distinction, and the operator initially tried the connection-status row
as an action. These are separate UI findings; no network settings were changed.
The trial ended through its normal cleanup, with the installed executable path
and original hash verified, overrides and owned RAM files absent, and the unit
lease released. Evidence is in
`<projects>/xz-vault/sittings/20261125-ninep-browser/trial-20261126T0419Z-*` and
`<projects>/xz-vault/runs/zlktr-desktop/20261125-unit-pairing/trial-observations.json`.

XZ fixes the initial publication and drawing readiness in `c42909a`. The new
fresh-start regression fails on the old source and passes after the fix;
failed-start and actual display-pixel checks also pass. The corrected candidate
passed 69/69 build steps, 33/33 test steps, and nine affected emulator binaries
plus boot/root. Core checkout `452eab9` has the same source tree as `7dc9718`.

A second bounded trial ran that hash-verified candidate from 04:54:44 to
05:09:44 UTC on 2026-11-26. It received no PAIR request or operator result, and
the desktop remained at its code prompt. The corrected physical flow was not
exercised; this is not another functional failure. Normal deadline cleanup
restored the installed app and its original hash, removed all owned overrides
and RAM paths, and released the unit lease. The corrected candidate remains
staged for a coordinated retry. Evidence is in the same unit sitting under
`trial-20261126T0454Z-*` and the desktop run's
`corrected-trial-observations.json`.

A third physical window, 05:14:44 to 05:29:44 UTC, proved the corrected first
PAIR path: the unit displayed a code, the desktop paired successfully, and a
later PAIR/CANCEL was acknowledged. The desktop listened and announced, but
the unit never opened the return connection and no network LOAD occurred.
Source inspection found that Net did not wake an idle Disk after publishing
peers, and Disk did not arm its idle peer-retry deadline. Their contribution to
that window's stall was not isolated: matching advertisement reception and
association were not observed during that window.
Opening BROWSE changes Controls state only, so it cannot test that wakeup gap.

The real test path was checked as direct host `en0` to unit `eth0`, with no
SSH forwarding, tunnel or proxy configuration. A direct diagnostic multicast
send from the agent context was refused before sending; no alternate route
was used. The desktop filter does not reject an on-interface link-local source.
The operator's INFO/PEER association observation was still pending at normal
deadline restoration. Installed path/hash and all owned cleanup were verified,
and the unit lease released. Evidence is in the unit sitting under
`trial-20261126T0514Z-*` and the desktop run's `paired-trial-observations.json`.

XZ implementation `9d0bf27` fixes both idle transitions: Net signals Disk's
existing event counter after publishing peers, and Disk arms a separate retry
timer without delaying its ordinary work. Two real-Disk regressions fail on
the old behavior and pass after the fix, without unrelated UI or track activity.
The clean source passed format, 69/69 build steps, 33/33 test steps, and eight
affected emulator binaries plus boot/root; the emulator run needed no retry.
The staged candidate and unchanged bounded-trial wrapper match the hashes in
XZ's `be707d2` handover. Core's source remains unchanged from `7dc9718`.
Evidence is in the unit sitting's `idle-peer-*.log` and
`idle-peer-verification.json`.

The fourth physical trial started at 05:53:48 UTC with that candidate and a
fresh desktop pairing prompt. The unit paired and reached authenticated
`peer_present` about 96 ms later, without an intervening UI or LOAD request.
The desktop logged the return connection. This establishes direct discovery,
matching identity/key association and the automatic connection on the unit.

Two distinct selected `lib/` files then loaded on lanes 0 and 1, with
whole-track-resident milestones for both. Their logged frame counts and sample
rates match the original served WAV headers, for durations of about 22.03 and
22.36 seconds. The operator confirmed selected-track audible playback and
loading another deck while the original track kept playing without issue.
Encoder rotation and touching another file row both select correctly.
NEXT reaches all three file pages and PREV returns to the first. A separate
second-lane audible check, captured selection during an in-flight load and
physical reconnect still need results. Eight completed loads across five
distinct library files are recorded; every logged frame count/sample rate
matches the served WAV header. Replacements began after prior loads completed,
so they do not establish cancellation during an in-flight load. Normal cleanup
at the 06:08:48 UTC deadline restored `/usr/bin/deck` with its original hash,
removed the owned overrides, staging/RAM paths and captured wrapper log, and
released the unit lease. No new activation followed. Evidence is in
the unit sitting's `trial-20261126T0553Z-*` and the desktop run's
`idle-fix-trial-observations.json`, `selected-load-check.json`,
`all-load-check.json` and `session.azRDSp/`.

This completes the current desktop MC5 polling and receive-metadata slice.
Multiple-interface browsing, route-event monitoring, probing/conflict handling,
QU/legacy replies, suppression and randomized response timing remain open.
The four-record bundles and existing query response timing are preserved while
core develops the shared cache and responder. Live physical address changes and
recovery after actual connection loss remain unverified.

## Running the tested binary

Development stays in `<desktop>/.tmp/ninep-resume`; `main`'s existing binary
predates discovery. At a restart checkpoint, copy the tested executable to
`<desktop>/.tmp/run/9p-<commit>/zlktr` and record its hash. Run that versioned
copy so subsequent worktree builds cannot alter the running executable.
Restarting the process changes its UID and discards memory-only pairing keys.

Connections are sealed from `Tattach` on (zlktr-core's H3). Since 2026-11-26 each connection is a
task of its own (eight at once), a request is answered when its disk work finishes and in
any order, and a file is read at the offset asked through its handle, never whole
(zlktr-core's docs/ninep-plan.md, the remediation's R3). The readiness probes of
2026-11-25 are gone with the defects they characterized: a walk in place losing a node
(core's machine now tells the host), a fid outliving its attach's root (the roots are no
table entry), a snapshot read against live metadata and two copies of one file (nothing
is copied), truncation and remove-at-close taken at an open (refused). A file swapped
for a link between its walk and its open is refused by its inode; a directory swapped
for one below the root is still followed, which a no-follow open beneath the root would
close.
