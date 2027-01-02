# Tachyon

Sends files, folders, photos and text straight between your own devices over the local network.
It has apps for Linux, Mac and Android, and a Home Screen version for iPhone.

Get it from the [releases page](https://github.com/k-naka94/tachyon/releases/latest).

## Linux

Download `Tachyon-x86_64.AppImage`, allow it to run (in its Properties, or with `chmod +x`) and open
it. It needs a 64-bit system from about 2022 or newer. On KDE it uses the desktop's own frosted glass.
To receive files, your firewall has to allow port 47810 (TCP, and UDP for iPhones), and mDNS so
devices can find each other.

To put it in the app menu on Fedora KDE instead, run this in the full package. It also offers to set
up the firewall:

    sh install.sh

Then open **Tachyon** from your app menu. Run `sh install.sh` again to update it, or
`sh install.sh --remove` to remove it.

Add things by dropping them in, pasting, or using the buttons, then press Send. Click any file to see
it large, remove it, or swap it for another. Received files go to Downloads. The app receives while its window is open.

## Mac

Download `Tachyon.dmg`, open it and drag Tachyon into Applications. It needs macOS 14 or newer. The
first time, macOS refuses to open it, because the app isn't signed with a paid Apple membership.
Choose Done, then go to System Settings, Privacy & Security, and choose Open Anyway.

To build it yourself instead, you need Xcode 16 or newer and Rust (`brew install rust`):

    sh mac.sh

This builds the app, puts it in Applications and opens it. Run it again to update. Devices you paired
with the command-line version stay paired. Received files go to Downloads.

## iPhone

This version is unfinished and hasn't been tried on an iPhone yet. To build it:

Needs a Mac with Xcode, signed in to your Apple account (Xcode, Settings, Accounts), and rustup
(`brew install rustup`). On the iPhone, turn on Developer Mode under Settings, Privacy & Security.
Plug it in, then:

    sh iphone.sh

With a free Apple account the app stops opening after 7 days, and running this again renews it.
With a paid account it lasts a year. Received files are in the Files app, under Tachyon, and photos can be saved to
Photos. Keep the app open while it sends or receives. If it is closed, the transfer carries on
when the same things are sent again.

## Command line

`sh tachyon.sh` runs the version without a window, on a Mac or on Linux. Run it alone to see every command.

## Several devices at once

Pair as many devices as you like, and they stay paired until you remove them. An iPhone can also pair
with several computers: in Tachyon on the iPhone, add a computer and scan its code. To send to more than
one device, pick them in the menu beside Send. Each one gets its own direct connection and accepts or
declines for itself.

## Passing things on

When something arrives on a Mac or Linux computer that is connected to other devices, choose Accept and
pass on, and tick who else gets it. Your computer saves it, then sends it to all of them, and each one
still accepts for itself. Anything that has arrived can also be sent again straight from the window.

## Who is who

Each phone that pairs gets its own color, one of 24, and is called after it until someone types a name:
"Blue iPhone". The phone's screen wears that color, and the computer shows it wherever you choose who to send
to. A phone keeps its color on the next computer if it's still free there. Computers are always purple.

## A party

For friends who are only here today. On a Mac or Linux computer, choose Devices, then Start a party.
Friends on the same Wi-Fi point their phone's camera at the code (iOS 26.4 or newer, or Chrome on
Android) and join from the browser, with nothing to install. Anyone who is in can show a code that lets
in the next person.

- An invitation is all a guest passes on. Everyone connects straight to your computer, which sends to
  all of them at the same time. Guests can send things to you, but not to each other.
- You see who is there and who invited them, can remove anyone, and can stop guests from inviting.
- Closing the page leaves the party within about ten seconds. A phone that is locked or out of reach has
  two minutes. Scanning the party's code again brings it back with the same color.
- A phone that is already paired with your computer keeps its color and name when it joins in the browser.
  Your computer recognises it by its network address and kind of device, so this is only a label: in
  the party it is still a guest, and it can do nothing that other guests can't.
- Guests are kept only in memory. They are forgotten when the party ends, when Tachyon closes, or after
  12 hours.

## How it stays safe

- Devices pair once, with a code that runs out. While it is open, one code can pair several
  devices. Anything not paired is refused before it can say
  anything, and nothing is saved until the receiving person accepts.
- Everything is encrypted with TLS 1.3, and each device only accepts the exact key it paired with.
- If the connection drops, the app says so and carries on by itself when it is back.
- Files are saved only inside the chosen folder. They never replace a file you have, and the
  app never opens a received file.
- There is no account, cloud service or tracking. It listens on TCP port 47810, and only while
  it is open. UDP port 47810 is open only while an iPhone is paired or being paired, or during a party.
- An iPhone uses a web page, which talks straight to your computer. The website only hands out
  the page and never sees your files. The code you scan carries the computer's fingerprint and a
  random word that works for a short time and for at most 12 iPhones. After that, the iPhone proves itself with a key that can't be copied off it.
- To be found, a device announces a random number on the local network, with a tag that only its
  paired devices recognise. It shows its name only while a pairing code is open. Finding a device doesn't mean trusting it: the key is checked every time.

## Code

- `crates/core`: networking, security and files. Every app uses it.
- `crates/bridge`: lets a window in any language drive the core.
- `crates/cli`: the command-line version.
- `apps/linux`: the Linux app, in Qt Quick. The globe is `globe.frag`. `appimage/build.py` packs it as one file.
- `apps/apple`: the Mac and iPhone apps, in SwiftUI. `Engine` holds the logic, tested with `sh apps/apple/Tests/run.sh`.
- `apps/android`: the Android app, in Kotlin. Also unfinished.
- `apps/web`: the iPhone home screen version, in plain JavaScript. `sh apps/web/build.sh` puts it together.
- `apps/tools`: makes the icon, the sounds and Apple's copy of the globe.

Run the tests with `cargo test --workspace`. To build the Fedora app from source:

    sudo dnf install gcc-c++ cmake ninja-build cargo qt6-qtdeclarative-devel qt6-qtshadertools-devel
    cmake -S apps/linux -B build -G Ninja && cmake --build build

## License

Tachyon is free software under the [GNU General Public License, version 3](LICENSE). The open source
parts it is built with are listed in [CREDITS.txt](CREDITS.txt).
