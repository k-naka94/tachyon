#!/usr/bin/env python3
"""Runs the built app in an emulator against the command-line version: pairs them, sends both ways,
declines once, and leaves and returns. Use: test.py APK TACHYON_COMMAND SHOTS_FOLDER"""
import hashlib, os, pathlib, re, subprocess, sys, tempfile, time
import xml.etree.ElementTree as ET

apk, tool, shots = sys.argv[1], os.path.abspath(sys.argv[2]), pathlib.Path(sys.argv[3])
shots.mkdir(parents=True, exist_ok=True)
APP = "io.github.knaka94.tachyon"
home = pathlib.Path(tempfile.mkdtemp())
env = dict(os.environ, HOME=str(home), XDG_CONFIG_HOME=str(home / "config"), XDG_DATA_HOME=str(home / "data"))


def adb(*a, check=True, raw=False):
    r = subprocess.run(["adb", *a], capture_output=True, timeout=120)
    if check and r.returncode:
        raise SystemExit(f"adb {a} failed: {r.stdout.decode()} {r.stderr.decode()}")
    return r.stdout if raw else r.stdout.decode(errors="replace")


def shell(line, check=True): return adb("shell", line, check=check)
def shot(name): (shots / f"android-{name}.png").write_bytes(adb("exec-out", "screencap", "-p", raw=True))


def views():
    # The globe never rests, so the dump can need a few tries.
    for _ in range(8):
        shell("uiautomator dump /sdcard/ui.xml", check=False)
        text = shell("cat /sdcard/ui.xml", check=False)
        try: return [n.attrib for n in ET.fromstring(text[text.index("<?xml"):]).iter("node")]
        except (ValueError, ET.ParseError): time.sleep(1)
    return []


def evidence():
    """Keeps what explains a failure: the app's own log, and where it was stuck if it froze."""
    mine = [l for l in shell("logcat -d", check=False).split("\n") if re.search(r"tachyon|Skipped|Davey|ANR in|CPU usage|Load:", l, re.I)]
    (shots / "android-log.txt").write_text("\n".join(mine[-400:]))
    frozen = shell("cat $(ls -t /data/anr/* | head -1)", check=False)
    (shots / "android-frozen.txt").write_text(frozen[:400_000])
    print("load:", shell("uptime", check=False).strip(), "| frozen:", len(frozen), flush=True)


def find(pattern, seconds=120):
    end, seen = time.time() + seconds, []
    while time.time() < end:
        seen = views()
        for v in seen:
            if re.fullmatch(pattern, v.get("text", "")) or re.fullmatch(pattern, v.get("content-desc", "")): return v
        time.sleep(0.5)
    shot("failed")
    evidence()
    raise SystemExit(f"never saw {pattern!r}. On screen: {[v.get('text') or v.get('content-desc') for v in seen if v.get('text') or v.get('content-desc')]}")


def tap(pattern, seconds=120):
    x1, y1, x2, y2 = map(int, re.findall(r"\d+", find(pattern, seconds)["bounds"]))
    shell(f"input tap {(x1 + x2) // 2} {(y1 + y2) // 2}")


def write(field, text):
    """Types into a field and checks it, because a slow emulator can lose keys."""
    tap(field)
    for pause in (0.3, 0.8, 1.5):
        time.sleep(2)
        for letter in text: shell(f"input text {letter}"); time.sleep(pause)
        time.sleep(2)
        if any(v.get("text") == text for v in views()): return
        print("typed it wrong, trying again", flush=True)
        shell("input keyevent 123 " + "67 " * 40)
    shot("failed"); evidence(); raise SystemExit(f"could not type into {field}")


def ok(what): print("ok  " + what, flush=True)
def digest(data): return hashlib.sha256(data).hexdigest()
def start(): shell(f"am start -W -n {APP}/.Main")


adb("root", check=False); time.sleep(3); adb("wait-for-device")
# A new emulator is busy with its own setup at first, which says nothing about the app.
for _ in range(20):
    load = float(re.search(r"average: ([\d.]+)", shell("uptime"))[1])
    if load < 6: break
    time.sleep(15)
print("load before starting:", load, flush=True)
adb("install", "-r", apk)
shell("settings put global device_name 'Test phone'")
shell("logcat -c")
start()
find("Ready when you are"); time.sleep(12); shot("ready"); ok("opens")

inbox = home / "in"; inbox.mkdir()
log = open(home / "receive.log", "w+")
server = subprocess.Popen([tool, "receive", "--pair", "--yes", "--into", str(inbox)], env=env, stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
code = None
for _ in range(60):
    time.sleep(0.5)
    found = re.search(r"pair\s+\S+\s+(\S+)", (home / "receive.log").read_text())
    if found: code = found[1]; break
if not code: raise SystemExit("no code: " + (home / "receive.log").read_text())
tap("Pair a device"); find("Show a code here"); time.sleep(4); shot("pairing")
write("192.168.1.20", "10.0.2.2"); write("Code", code); shell("input keyevent 111", check=False)
time.sleep(1)
if not any(v.get("text") == "Pair" for v in views()): start()
tap("Pair"); find(r"Send to .*"); ok("pairs with a code")

# From the phone.
shell(f"am start -W -a android.intent.action.SEND -t text/plain -n {APP}/.Main --es android.intent.extra.TEXT 'See you at eight'")
find("1 note"); ok("takes shared text"); time.sleep(2)
pictures = sorted(pathlib.Path(__file__).parent.parent.glob("linux/icons/*.png"))[-3:]
shell("mkdir -p /sdcard/Pictures")
for x in pictures: adb("push", str(x), f"/sdcard/Pictures/{x.name}")
shell("content call --uri content://media --method scan_volume --arg external_primary", check=False)
ids = []
for _ in range(20):
    listed = shell("content query --uri content://media/external/images/media --projection _id:_display_name", check=False)
    ids = [n for n, name in re.findall(r"_id=(\d+), _display_name=(\S+)", listed) if name in {x.name for x in pictures}]
    if len(ids) == len(pictures): break
    time.sleep(1)
if len(ids) != len(pictures): raise SystemExit("the phone's photo library doesn't list the pictures: " + listed)
# Two are shared from another app. Android lends what a share carries when an app starts it, but the
# command line only lends the intent's own address, so that is given too.
trouble = []
def words(): return [v.get("text") or v.get("content-desc") for v in views() if v.get("text") or v.get("content-desc")]
for n in ids[:2]:
    photo = f"content://media/external/images/media/{n}"
    print(shell(f"am start -W -a android.intent.action.SEND -d {photo} -t image/png --grant-read-uri-permission -n {APP}/.Main --eu android.intent.extra.STREAM {photo} 2>&1", check=False))
    print("just after:", words(), flush=True); time.sleep(4)
if "2 photos" in words(): ok("takes shared photos")
else:
    trouble.append("shared photos")
    print("\n".join(l[:300] for l in shell("logcat -d -t 4000", check=False).split("\n") if re.search(r"MediaProvider|UriGrants|Permission Denial|SecurityException|FileNotFound|ActivityTaskManager: START", l))[-6000:], flush=True)
# One is picked with the button, as most people would.
tap(r"\+"); tap("Photos and videos"); time.sleep(4); shot("picker"); print("picker:", words(), flush=True)
tap(r"Photo taken.*|Photo,.*|Photo", 40); time.sleep(1); print("picked:", words(), flush=True); tap(r"Add.*|Done", 40)
find("1 photo" if trouble else "3 photos", 40); ok("takes photos from the phone's picker")
time.sleep(3); shot("orbit")
size = list(map(int, re.findall(r"\d+", shell("wm size"))[:2]))
print("on screen:", [v["text"] for v in views() if v.get("text")])
tap(r"Send to .*"); time.sleep(0.9); shot("sending")
for _ in range(240):
    if (inbox / "Note.txt").exists() and len(list(inbox.iterdir())) > 3 - 2 * len(trouble): break
    time.sleep(0.5)
if (inbox / "Note.txt").read_text() != "See you at eight": raise SystemExit("the note is wrong")
# The picker gives photos names of its own, so the contents are what counts.
known = {digest(x.read_bytes()) for x in pictures}
got = [x for x in inbox.iterdir() if digest(x.read_bytes()) in known]
if len(got) != 3 - 2 * len(trouble) or len(list(inbox.iterdir())) != len(got) + 1: raise SystemExit(f"the photos didn't arrive unchanged: {sorted((y.name, y.stat().st_size) for y in inbox.iterdir())}")
ok(f"sends, {len(list(inbox.iterdir()))} things arrived: {sorted(x.name for x in inbox.iterdir())}")
find("Ready when you are"); ok("is ready again by itself")

# To the phone. The command line reaches it through a tunnel, because an emulator has no address of its own.
adb("forward", "tcp:47899", "tcp:47810")
out = home / "out"; (out / "Trip/day 1").mkdir(parents=True)
big = os.urandom(150_000_000)
(out / "big.bin").write_bytes(big); (out / "Trip/day 1/héllo 🪐.txt").write_text("hi"); (out / "notes.md").write_text("# Notes\n")
def send(*files): return subprocess.Popen([tool, "send", "Test phone", "--at", "127.0.0.1:47899", *map(str, files)], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL, text=True)
def saved(): return shell("cd /sdcard/Download/Tachyon 2>/dev/null && find . -type f", check=False).split("\n")

p = send(out / "notes.md"); tap("Decline"); text = p.communicate(timeout=60)[0]
if p.returncode == 0 or any("notes" in f for f in saved()): raise SystemExit("declined, but sent: " + text)
ok("declining saves nothing")

p = send(out / "big.bin", out / "Trip", out / "notes.md", *pictures); find("Accept"); time.sleep(1); shot("offer")
if any("big" in f for f in saved()): raise SystemExit("saved before accepting")
tap("Accept"); text = p.communicate(timeout=180)[0]
if p.returncode: raise SystemExit("sending to the phone failed: " + text)
find("Show in Files", 60); time.sleep(2); shot("received")
got = adb("exec-out", "cat /sdcard/Download/Tachyon/big.bin", raw=True)
if digest(got) != digest(big): raise SystemExit(f"big.bin differs, {len(got)} bytes")
files = saved()
for name in ["./Trip/day 1/héllo 🪐.txt", "./notes.md"] + [f"./{x.name}" for x in pictures]:
    if name not in files: raise SystemExit(f"{name} is missing from {files}")
ok("receives files and folders into Downloads, unchanged")

p = send(out / "notes.md"); tap("Accept"); p.communicate(timeout=60); time.sleep(3)
if sum("notes" in f for f in saved()) != 2: raise SystemExit(f"a second file with the same name went wrong: {saved()}")
ok("never replaces a file")

tap("Clear")

# Leaving and coming back.
shell("input keyevent 3"); time.sleep(2); start(); find(r"Send to .*"); time.sleep(1)
shell("am force-stop " + APP); start(); find(r"Send to .*"); ok("remembers its devices after a restart")
server.terminate()
crash = [l for l in shell("logcat -d").split("\n") if "FATAL EXCEPTION" in l or "The globe can't" in l or ("Fatal signal" in l and "tachyon" in l)]
(shots / "android-log.txt").write_text(shell("logcat -d -t 3000"))
if crash: raise SystemExit("\n".join(crash))
ok("no crashes")
if trouble: raise SystemExit(f"everything else works, but not: {trouble}")
