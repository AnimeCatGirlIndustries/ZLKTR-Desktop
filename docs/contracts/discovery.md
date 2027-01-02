# Discovery

Status: Built.

Source: `src/app/net/Discovery.zig`, `platforms/posix/Network.zig`, `platforms/posix/Interfaces.zig`.

Core's discovery machine, driven on one interface of this computer: the socket, the check of the
interface, the wait before an answer, and trying again. What is announced and heard is
[defined](../../../docs/specs/link/discovery.md), and the records and the machine are core's
([discovery.md](../../../zlktr-core/docs/spec/discovery.md)).

## Implements

| | |
|---|---|
| spec:link/discovery#desktop-chooses "A desktop announces itself and hears others on one network, which a person chooses, or on none" | the interface is named, by `announce`, and another is never followed. At a first start with exactly one network the program chooses it: spec:drive/settings#desktop-finds-one |
| spec:link/discovery#its-own-network "Only what came on the joined network, to the group or to the machine's own address, is read" | each datagram is held to the interface's index and to its destination. One cut short, or whose interface is not known, is dropped |
| spec:link/discovery#address-changed "With its own address gone or another, a machine forgets all it heard and begins again" | the interface is looked at again at most a second apart. A change closes the socket and joins anew, under the same uid and port |
| spec:link/discovery#says-goodbye "It says goodbye once when it stops" | before the socket closes, if anything was announced, and never tried again |
| spec:link/discovery#harms-nothing "Where it fails, it is tried again, and what is served and played goes on" | the listener, the connections, the uid and the keys outlive every failure here |
| spec:link/discovery#eight-kept "A machine keeps eight others" | core's machine, made with room for eight |

## Interfaces

`Discovery.run` is a task the [application](application.md) starts for an interface, and ends by
cancelling it. It reports two things: how it stands (announced at an address, or trying again, with
the stage, the reason and the seconds), and the machines heard, whole, whenever they change.

`platforms/posix` has what `std.Io` does not carry: the multicast socket's options, a datagram's
interface and destination, and a snapshot of the interfaces.

## Behaviour

- The socket joins 224.0.0.251:5353 on the one interface and shares the port with the system's own
  responder.
- Of several addresses on the interface the first is announced, and kept to while it is there.
- A question is answered after it has waited 50 ms or more, and answers go at most one a second. The
  interface is checked again just before one is sent, as it may have moved meanwhile.
- A change of the name or of the port ends discovery and starts it again, so what was heard is
  forgotten. Nothing is announced while nothing is listening.

## Limits and budgets

| | |
|---|---|
| An answer's wait | 50 ms at the least, within RFC 6762's 20 to 120 ms |
| Between two answers | 1 s |
| Between two looks at the interface | 1 s at the most |
| After a failure | tried again in 1, 2, 4, 8, 16 and then every 30 s. The delay begins at 1 s again after a minute announced |
| A question to the network | every 60 s |

## How it is checked

The tests in `src/app/net/Discovery.zig`, `platforms/posix/Network.zig` and
`platforms/posix/Interfaces.zig`. `src/app/test.zig`: "a deck hears the uid and port that the
application answers with, also after the port has changed, and that it is gone when discovery is turned
off", "with one network to be found on and none chosen, discovery runs on it and the choice is kept;
turned off, it stays off".

The umbrella's `tools/test desktop-deck` runs the headless program on Linux beside the player's own
network threads, each in a container: they hear each other's announcements over a real multicast
socket. On macOS a unit has shown it: the window paired with a player it heard, and the player came
back by this computer's announcement.

## Open

| Open | Settled by |
|---|---|
| On macOS an interface that goes down and up with the same address between two looks is missed | the system's own notice of a change of route |
| The person refuses the system's permission for the local network ([what is known](../reference/macos.md#the-local-network)) | refusing it once, and allowing it later |
| On a real network: a late announcement, a lost link, pairing again after a restart, and another track chosen during a load | the headless program beside a unit |
