# Tachyon

Sends files, folders, photos and text straight between your own devices over the local network.
Fedora has an app with a window. The Mac uses the command-line version until its app exists.

## Fedora

    sh install.sh

Then open **Tachyon** from your app menu. Run `sh install.sh` again to update it, or
`sh install.sh --remove` to remove it.

Add things by dropping them in, pasting, or using the buttons, then press Send. Click any file to see
it large, remove it, or swap it for another. Received files go to Downloads. The app receives while its window is open.

## Mac

The first run builds the program, which needs Rust (`brew install rust`).

- Receive: `sh tachyon.sh receive`
- Send: `sh tachyon.sh send FEDORA-NAME file-or-folder`
- Pair: `sh tachyon.sh receive --pair` shows a code to type into the Fedora app.

Run `sh tachyon.sh` alone to see every command.

## How it stays safe

- Devices pair once with a one-time code. Anything not paired is refused before it can say
  anything, and nothing is saved until the receiving person accepts.
- Everything is encrypted with TLS 1.3, and each device only accepts the exact key it paired with.
- Files are saved only inside the chosen folder. They never replace a file you have, and the
  app never opens a received file.
- There is no website, account, cloud service or tracking. It listens on TCP port 47810,
  and only while it is open.
- To be found, a device announces a random number on the local network, with a tag that only its
  paired devices recognise. It shows its name only while a pairing code is open. Finding a device doesn't mean trusting it: the key is checked every time.

## Code

- `crates/core`: networking, security and files. Every app uses it.
- `crates/bridge`: lets a window in any language drive the core.
- `crates/cli`: the command-line version.
- `apps/linux`: the Fedora app, in Qt Quick. The globe is `globe.frag`.

Run the tests with `cargo test --workspace`. To build the Fedora app from source:

    sudo dnf install gcc-c++ cmake ninja-build cargo qt6-qtdeclarative-devel qt6-qtshadertools-devel
    cmake -S apps/linux -B build -G Ninja && cmake --build build
