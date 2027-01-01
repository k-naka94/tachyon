#!/usr/bin/env python3
"""Packs the Fedora app as one file that runs on other desktops too.
   build.py APP QT HELPERS OUT TOOL RUNTIME
APP is the built program, QT the Qt folder of an unpacked PySide6_Essentials wheel, which holds
Qt's own builds for old and new systems. HELPERS holds a few small X11 libraries that some
systems leave out, taken from the oldest system supported (Ubuntu 22.04), with their licenses in c. TOOL and RUNTIME come from github.com/AppImage."""
import glob, json, os, re, shutil, struct, subprocess, sys
app, qt, helpers, out, tool, runtime = map(os.path.abspath, sys.argv[1:])
here = os.path.dirname(os.path.abspath(__file__)); d = out + '.dir'
shutil.rmtree(d, ignore_errors=True)
for p in ('bin', 'lib', 'plugins', 'qml'): os.makedirs(f'{d}/usr/{p}')
shutil.copy2(app, f'{d}/usr/bin/tachyon-app')

def relax(path):
    """Two calls from glibc 2.39 are optional to the program. Marks that version optional as well,
    so older systems start it. The program checks for the calls before using them."""
    data = bytearray(open(path, 'rb').read())
    shoff, = struct.unpack_from('<Q', data, 40); size, count, names = struct.unpack_from('<HHH', data, 58)
    heads = [struct.unpack_from('<IIQQQQIIQQ', data, shoff + i * size) for i in range(count)]
    need = next(h for h in heads if h[1] == 0x6ffffffe); text = heads[need[6]][4]; at = need[4]
    for _ in range(need[7]):
        _, n, _, aux, step = struct.unpack_from('<HHIII', data, at); a = at + aux
        for _ in range(n):
            _, flags, _, name, more = struct.unpack_from('<IHHII', data, a)
            s = text + name
            if data[s:data.index(0, s)] == b'GLIBC_2.39': struct.pack_into('<H', data, a + 4, flags | 2)
            a += more
        at += step
    open(path, 'wb').write(data)
strong = [l for l in subprocess.run(['objdump', '-T', app], capture_output=True, text=True).stdout.splitlines() if re.search(r'GLIBC_2\.(3[5-9]|[4-9]\d)', l) and ' w ' not in l]
assert not strong, strong
relax(f'{d}/usr/bin/tachyon-app')

plugins = ['platforms/libqxcb.so', 'platforms/libqwayland.so', 'platforms/libqoffscreen.so', 'platformthemes/libqxdgdesktopportal.so', 'platformthemes/libqgtk3.so',
           'platforminputcontexts/libcomposeplatforminputcontextplugin.so', 'platforminputcontexts/libibusplatforminputcontextplugin.so', 'iconengines/libqsvgicon.so',
           *(f'imageformats/libq{k}.so' for k in ('gif', 'icns', 'ico', 'jpeg', 'svg', 'tiff', 'webp'))]
plugins += [os.path.relpath(p, qt + '/plugins') for k in ('xcbglintegrations', 'wayland-shell-integration', 'wayland-decoration-client') for p in glob.glob(f'{qt}/plugins/{k}/*.so')]
plugins += ['wayland-graphics-integration-client/libqt-plugin-wayland-egl.so']
for p in plugins:
    os.makedirs(os.path.dirname(f'{d}/usr/plugins/{p}'), exist_ok=True); shutil.copy2(f'{qt}/plugins/{p}', f'{d}/usr/plugins/{p}')
skip = shutil.ignore_patterns('*.qmltypes', 'designer', 'Fusion', 'Imagine', 'Material', 'Universal', 'FluentWinUI3', 'iOS', 'macOS', 'Windows')
for m in ('QtQml', 'QtQuick/Controls', 'QtQuick/Dialogs', 'QtQuick/Layouts', 'QtQuick/Templates', 'QtQuick/Window', 'QtQuick/Shapes', 'QtQuick/Effects', 'QtCore', 'Qt/labs/folderlistmodel'):
    shutil.copytree(f'{qt}/qml/{m}', f'{d}/usr/qml/{m}', ignore=skip)
for f in ('qmldir', 'libqtquick2plugin.so'): shutil.copy2(f'{qt}/qml/QtQuick/{f}', f'{d}/usr/qml/QtQuick/{f}')

# Every Qt library these need, and the helpers.
env = dict(os.environ, LD_LIBRARY_PATH=qt + '/lib'); others = set(); lost = set()
def needs(f):
    for line in subprocess.run(['ldd', f], capture_output=True, text=True, env=env).stdout.splitlines():
        m = re.match(r'\s*(\S+) => (not found|\S+)', line)
        if m: yield m[1], m[2]
for f in [app, *glob.glob(d + '/usr/plugins/**/*.so', recursive=True), *glob.glob(d + '/usr/qml/**/*.so', recursive=True)]:
    origin = f.replace(d + '/usr', qt) if f != app else f
    for name, path in needs(origin):
        if path == 'not found': lost.add((os.path.basename(f), name)); continue
        ours = os.path.realpath(path).startswith(os.path.realpath(qt))
        if os.path.exists(f'{helpers}/{name}'): path, ours = f'{helpers}/{name}', True
        if ours:
            if not os.path.exists(f'{d}/usr/lib/{name}'): shutil.copy2(path, f'{d}/usr/lib/{name}')
        else: others.add(name)
print('from the system:', ' '.join(sorted(others))); print('missing here:', sorted(lost))
for f in glob.glob(d + '/usr/**/*.so*', recursive=True): subprocess.run(['strip', '--strip-unneeded', f], capture_output=True)

shutil.copy2(here + '/AppRun', d); shutil.copy2(here + '/tachyon.desktop', d)
icons = os.path.dirname(here) + '/icons'
shutil.copy2(icons + '/256.png', d + '/tachyon.png'); os.symlink('tachyon.png', d + '/.DirIcon')
for p in glob.glob(icons + '/*.png'):
    n = os.path.basename(p)[:-4]; os.makedirs(f'{d}/usr/share/icons/hicolor/{n}x{n}/apps'); shutil.copy2(p, f'{d}/usr/share/icons/hicolor/{n}x{n}/apps/tachyon.png')
shutil.copytree(here + '/licenses', d + '/usr/share/licenses/tachyon'); shutil.copytree(helpers + '/c', d + '/usr/share/licenses/tachyon/x11')
# The licenses of every Rust library built into the program.
root = os.path.abspath(here + '/../../..')
meta = json.loads(subprocess.run(['cargo', 'metadata', '--format-version', '1', '--locked', '--filter-platform', 'x86_64-unknown-linux-gnu'], cwd=root, capture_output=True, check=True).stdout)
with open(d + '/usr/share/licenses/tachyon/rust.txt', 'w') as f:
    for p in sorted((p for p in meta['packages'] if p['source']), key=lambda p: p['name']):
        f.write(f"\n==== {p['name']} {p['version']}: {p['license']}\n")
        for t in sorted(glob.glob(os.path.dirname(p['manifest_path']) + '/*')):
            if re.match(r'(?i)(licen[cs]e|copying|notice|copyright)', os.path.basename(t)) and os.path.isfile(t): f.write(open(t, errors='replace').read() + '\n')
subprocess.run([tool, '--appimage-extract-and-run', '--no-appstream', '--runtime-file', runtime, d, out], check=True, env=dict(os.environ, ARCH='x86_64'))
os.chmod(out, 0o755); print(os.path.getsize(out) // 1000000, 'MB')
