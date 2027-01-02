# Pairing

Status: Built.

Source: `src/app/net/Outward.zig`, `src/app/net/Remote.zig`, `src/app/net/Serve.zig`.

The one thing this program asks of a player: to pair, by the code the player shows. What a code and
a kept key are, and how long each stands, is [defined](../../../docs/specs/link/pairing.md). The
exchange is core's ([ninep.md](../../../zlktr-core/docs/spec/ninep.md#pairing)).

## Implements

| | |
|---|---|
| spec:link/pairing#give-code "type the code on a desktop, for a player it has heard" | the command `pair UID DIGITS`, refused with no address heard for that uid |
| spec:link/pairing#one-pairing "A desktop pairs with one player at a time" | a second `pair` is refused while one is under way |
| spec:link/pairing#until-it-stops "A key is kept in memory alone" | the keys are in core's `ninep.pairs.Pairs`, four of them, and in no file |
| spec:link/pairing#comes-back "The player connects to the desktop again with the key, and no code is shown or typed" | [serving](serving.md) takes the key, and nothing else |
| spec:link/who-talks#the-one-chosen "A machine says whom it means to reach" | the call names the uid that was heard. Another that answers at its address is given no proof, whatever code it shows |

Access by a drive is [proposed](tied-drives.md) in place of all this.

## Interfaces

`Outward.pair` is called by a task of the [application's](application.md), with the uid, the address
heard and the digits. It ends with the key in the table that serving reads, or with why it failed,
in words. `Remote.zig` is the client's side of one connection: core's `ninep.link.Client`, with room
for 16 files and 8 requests. The program asks nothing of it but the opening.

## Behaviour

- One connection is made for a pairing, and closed. Its life until the session is open is core's
  `ninep.reach`: the deadline, and the first reason it is over.
- A call is cancelled wherever it waits, and does not wait its limit out when the program stops.
- A send under the limit is of 2 KiB at most: the limit is on the wait for room, and a larger send
  could wait past it.
- The connect is a task of its own, waited for by an event. Zig 0.17.1 has no time limit on a
  connect, and its `Io.Select` over a connect and a sleep lost the calling task's own cancellation
  about once in 26.

## Limits and budgets

| | |
|---|---|
| The connect and the opening together | 5 s (`Outward.open_ms`). Past it the pairing fails with "the device did not open a session within 5 s", and the next is taken |
| Keys kept | 4 |

## How it is checked

`src/app/test.zig`: "the application pairs with a controller, which then resumes into it and reads
while discovery fails", "a device that answers in place of the one asked for is not paired with,
though it holds the code", "a pairing is published while it is under way; with a device that closes
or says nothing it ends, and the next one is taken". `src/app/net/test.zig`: "a device that takes the
connection and says nothing is given up, and so is one that never takes it", "calling a device is
canceled wherever it is: in the connect, just after it, or in the opening".

The player in them is the tests' own, `src/app/net/testing.zig`: core's server over the loopback.

## Open

| Open | Settled by |
|---|---|
| The limit has been run against machines that the tests make. No unit has been let go silent under a call | a cable pulled, and a unit's power cut, during a pairing |
| No command lets a key go: core's table has no way to drop one | the grants [proposed](tied-drives.md#what-a-shell-may-ask) in its place, which can be ended |
