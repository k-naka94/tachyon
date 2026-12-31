# lan-drop (working name)

Sends files and folders straight between your own devices over the local network.
This is an early command-line version, for testing the core before the apps exist.

## Try it

You need this folder on both computers. Fedora uses the included program. A Mac builds it
the first time, which needs Rust (`brew install rust`).

1. On the Mac: `sh lan-drop.sh receive`. It shows a pairing command.
2. On Fedora: run the pairing command that the Mac shows.
3. On Fedora: `sh lan-drop.sh send MAC-NAME file-or-folder`. Use the name shown after pairing.
4. On the Mac: type `y` to accept. The files go to Downloads.

To send the other way, run `receive` on Fedora and `send` on the Mac. If the Mac can't reach
Fedora, its firewall is blocking the port. This opens it until the next restart:

    sudo firewall-cmd --add-port=47810/tcp

Run `sh lan-drop.sh` alone to see every command.

## How it stays safe

- Devices pair once with a one-time code. Anything not paired is refused before it can say
  anything, and nothing is saved until the receiving person accepts.
- Everything is encrypted with TLS 1.3, and each device only accepts the exact key it paired with.
- Files are saved only inside the folder you chose. They never replace a file you have.
- There is no website, account, cloud service or tracking. It listens on TCP port 47810,
  and only while `receive` is running.

`--yes` skips the question for paired devices, and `forget` unpairs a device.

## Not here yet

- Finding devices automatically. It uses the address a device had last, and `--at` overrides it.
- Windows needs one change before release, to flush files to disk before confirming.

## Code

`crates/core` is the shared part that every app will use. `crates/cli` is this program.
Run the tests with `cargo test`.
