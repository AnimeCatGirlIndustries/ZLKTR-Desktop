# What is known of macOS

What was found out about the system, and where the code that lives with it is.

## The local network

| Fact | Evidence |
|---|---|
| The first announcement needs the local-network permission | the bundle, with both usage keys, asked on first use. After the permission was given the player paired and read files |
| The permission follows the process that launched the program | the same binary sent multicast from a terminal that had it, and failed with `EHOSTUNREACH` in a restricted launch. Look at Network.framework for `localNetworkDenied` before changing routing. A ready Bonjour browser alone does not show raw multicast access |
| A send refused that way looks like a host that cannot be reached | discovery reports the stage and the error and tries again, and serving is untouched: `src/app/net/Discovery.zig`, its retry test |
| The multicast socket shares UDP 5353 with the system's responder (`SO_REUSEADDR`, `SO_REUSEPORT`), is bound to one interface (`IP_BOUND_IF`, `IP_MULTICAST_IF`), and reads each datagram's interface and destination from its control data | `platforms/posix/Network.zig`, "kernel UDP metadata retains destination, interface and truncation" |
| An interface's link state is its media status where the driver gives one, else its up and running flags. A down and up between two looks with the same address is not seen | `platforms/posix/Interfaces.zig` |
| A program signed with a team keeps its permission from build to build, as the system is documented to | not seen here: no build has been signed with one. The first is the check |

## Files and disks

| Fact | So |
|---|---|
| File names come back in the form they were written, and compare without regard to normalisation. A player compares bytes | a path is bytes, and is written to a drive as it was read |
| Finder and Spotlight write `.Spotlight-V100`, `.fseventsd`, `.Trashes` and `._*` onto a drive | every name that begins with a dot is passed over, by a scan and by serving |
| The system opens a path of 1,023 bytes at the most in one call | the longest path [served](../contracts/serving.md#limits-and-budgets) |
