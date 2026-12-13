# Local SSH terminal check

[tests/ssh_pty.py](../tests/ssh_pty.py) runs Projects and Choose over an SSH channel between two ends of a private Unix socket pair. It checks the interaction between SSH window requests, a Linux pseudo-terminal and the apps. It requires no remote machine, listening port, SSH daemon, shell session or user credentials.

## Run from the repository root

Use Linux with Python 3.11 or newer and access to PTYs (`/dev/ptmx` and a mounted `/dev/pts`). Install AsyncSSH in a test environment. The apps themselves have no SSH dependency.

```sh
python3 -m venv .venv-ssh
.venv-ssh/bin/python -m pip install asyncssh==2.24.2
zig build apps -Doptimize=ReleaseSafe
.venv-ssh/bin/python tests/ssh_pty.py --prefix zig-out
```

For an existing Linux x86-64 distribution on a compatible host, skip the build and use the following command. The prefix must contain executable `bin/projects` and `bin/choose` files.

```sh
.venv-ssh/bin/python tests/ssh_pty.py --prefix dist/linux-x64
```

Each case has a ten-second timeout and reports a separate pass. The harness generates an ephemeral Ed25519 host key in memory and pins it on the client. Only the local harness starts the apps. The SSH channel requests a fixed test subsystem and carries terminal input and output.

## Verified behavior

All three cases passed against both prefixes on Linux 6.18.64 x86-64 with Python 3.12.14 and AsyncSSH 2.24.2. Each requested an 84×20 `xterm-256color` PTY, checked raw input, typed `東京` one character at a time and resized through 40×12, 8×3 and back to 84×20. Both apps redrew the query after restoration. All runs exited with status zero and restored the original terminal attributes.

| Case | Observed terminal output |
| --- | --- |
| Projects, Ctrl+C | The query in the 40×12 stacked layout, a resize prompt at 8×3, then cursor restoration and alternate screen exit on quit |
| Choose, Ctrl+C | Filtered piped labels and canceled without printing a selection |
| Choose, Enter | Printed `東京` after restoring the cursor |

The test inspects terminal bytes and PTY settings. Both SSH endpoints use AsyncSSH. OpenSSH, remote networks, terminal emulator rendering, font metrics and Japanese IME composition remain outside this check.
