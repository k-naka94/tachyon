#!/usr/bin/env python3
"""Writes CREDITS.txt: the open source parts inside Tachyon and their licenses. Run it after changing
Cargo.lock. Only what ends up in the apps is listed, not what the tests use."""
import collections, json, pathlib, subprocess
root = pathlib.Path(__file__).resolve().parents[2]
targets = ["x86_64-unknown-linux-gnu", "aarch64-apple-darwin", "aarch64-linux-android"]
used = {}
for target in targets:
    d = json.loads(subprocess.run(["cargo", "metadata", "--format-version", "1", "--locked", "--filter-platform", target], cwd=root, capture_output=True, check=True).stdout)
    packages = {p["id"]: p for p in d["packages"]}
    nodes = {n["id"]: n for n in d["resolve"]["nodes"]}
    todo = list(d["workspace_members"]); seen = set()
    while todo:
        at = todo.pop()
        if at in seen: continue
        seen.add(at)
        todo += [x["pkg"] for x in nodes[at]["deps"] if any(k["kind"] is None for k in x["dep_kinds"])]
    for i in seen - set(d["workspace_members"]): used[packages[i]["name"], packages[i]["version"]] = packages[i]
texts = collections.OrderedDict()
for (name, version), p in sorted(used.items()):
    folder = pathlib.Path(p["manifest_path"]).parent
    files = sorted(f for f in folder.iterdir() if f.is_file() and f.name.upper().startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE", "UNLICENSE")))
    found = "\n\n".join(f.read_text(errors="replace").strip() for f in files) or f"Licensed under {p['license']}. By {', '.join(p['authors']) or 'its authors'}."
    texts.setdefault(found, []).append(f"{name} {version} ({p['license']}) {p['repository'] or ''}".strip())
out = ["Tachyon is built with these open source parts. Thank you to everyone who made them.", "",
       "Also inside: the Rust standard library (MIT or Apache-2.0, https://github.com/rust-lang/rust), and on Android",
       "the Kotlin standard library (Apache-2.0, https://github.com/JetBrains/kotlin). The Linux app uses Qt under the","LGPL 3. Its license texts come inside the AppImage."]
for text, names in texts.items(): out += ["", "=" * 78, *names, "-" * 78, text]
# The iPhone page reads codes with this one. It isn't a Rust part, so it is named here.
apache = next(t for t in texts if "Apache License" in t and "Version 2.0" in t)
end = "END OF TERMS AND CONDITIONS"
apache = apache[:apache.index(end) + len(end)]
out += ["", "=" * 78, "jsQR 1.4.0 (Apache-2.0) https://github.com/cozmo/jsQR", "-" * 78, apache]
(root / "CREDITS.txt").write_text("\n".join(out) + "\n")
print(len(used), "parts,", len(texts), "different texts")
