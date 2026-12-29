#!/usr/bin/env python3
"""Build a small stand-in system.img for waydroid-nvidia's release gate.

Android 17 Waydroid system images are erofs, which the gate (it uses debugfs) can't read at all.
The gate (waydroid-nvidia packaging/native/release_gate.py) runs its test programs on the host with the image's
own bionic linker, which it copies out of system.img at the Android 13 paths:

    /system/apex/com.android.runtime/bin/linker{,64}        (flattened runtime APEX)
    /system/apex/com.android.runtime/lib{,64}/bionic/*.so
    /system/apex/com.android.vndk.current/lib{,64}/*.so     (VNDK APEX)
    /system/lib{,64}/*.so

Android 17 has neither: APEXes can no longer be flattened (the runtime is /system/apex/com.android.runtime.apex)
and VNDK is gone (vendor code loads its libraries from /vendor). This builds an ext4 image that has those paths
again, filled from the Android 17 images themselves:

    system/lib, system/lib64                      copied from the A17 system.img
    system/apex/com.android.runtime/...           unpacked from the A17 runtime APEX inside system.img
    system/apex/com.android.vndk.current/lib{,64} the vendor.img's lib, lib64 (where A17 vendor code gets them)

The installer is pointed at it only while it gates; the real A17 system.img goes back right after.

usage: gate-shim.py SYSTEM_IMG VENDOR_ZIP OUT_IMG
exit 0: OUT_IMG written; exit 3: SYSTEM_IMG already has the flattened layout, no stand-in needed.
"""
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

RUNTIME = '/system/apex/com.android.runtime'


def debugfs(image, request, check=True):
    p = subprocess.run(['debugfs', '-R', request, str(image)], capture_output=True)
    if check and p.returncode:
        raise SystemExit(f'gate-shim: debugfs "{request}" on {image} failed: {p.stderr.decode(errors="replace")}')
    return p.stdout.decode(errors='replace')


def ls(image, path):
    names = []
    for line in debugfs(image, f'ls -p {path}', check=False).splitlines():
        parts = line.split('/')
        if len(parts) > 5 and parts[5] not in ('', '.', '..'):
            names.append(parts[5])
    return names


def dump(image, src, dest):
    Path(dest).unlink(missing_ok=True)
    debugfs(image, f'dump {src} {dest}')
    if not Path(dest).is_file() or Path(dest).stat().st_size == 0:
        raise SystemExit(f'gate-shim: {src} not found in {image}')


def rdump(image, src, dest_dir):
    """Copy directory src of an ext4 image into dest_dir/<basename src>; False if the image lacks it."""
    if not ls(image, src):
        return False
    Path(dest_dir).mkdir(parents=True, exist_ok=True)
    debugfs(image, f'rdump {src} {dest_dir}')
    return (Path(dest_dir) / Path(src).name).is_dir()


def fs_type(img):
    with open(img, 'rb') as f:
        head = f.read(2048)
    if len(head) >= 1082 and struct.unpack_from('<H', head, 1080)[0] == 0xEF53:
        return 'ext4'
    if len(head) >= 1028 and struct.unpack_from('<I', head, 1024)[0] == 0xE0F5E1E2:
        return 'erofs'
    return 'unknown'


def unpack_payload(payload, dest):
    """Unpack an APEX payload image (ext4 or erofs) into dest/{bin,lib,lib64}."""
    kind = fs_type(payload)
    dest.mkdir(parents=True, exist_ok=True)
    if kind == 'ext4':
        for sub in ('bin', 'lib', 'lib64'):
            rdump(payload, '/' + sub, dest)
    elif kind == 'erofs':
        if not shutil.which('fsck.erofs'):
            raise SystemExit('gate-shim: the runtime APEX is erofs and fsck.erofs is missing: sudo pacman -S erofs-utils')
        tmp = dest.parent / 'erofs-root'
        erofs_extract(payload, tmp)
        for sub in ('bin', 'lib', 'lib64'):
            if (tmp / sub).is_dir():
                shutil.copytree(tmp / sub, dest / sub, symlinks=True)
        shutil.rmtree(tmp)
    else:
        raise SystemExit(f'gate-shim: {payload}: unknown APEX payload filesystem')


def erofs_extract(img, dest):
    if not shutil.which('fsck.erofs'):
        raise SystemExit('gate-shim: fsck.erofs is missing (the Android 17 system image is erofs): sudo pacman -S erofs-utils')
    p = subprocess.run(['fsck.erofs', f'--extract={dest}', str(img)], capture_output=True)
    if p.returncode:
        raise SystemExit(f'gate-shim: fsck.erofs --extract of {img} failed: {p.stderr.decode(errors="replace")}')


class Image:
    """Read access to system.img, whichever filesystem it is (Android 17 Waydroid images are erofs; the gate
    itself can only read ext4, which is why it fails on them)."""
    def __init__(self, img, work):
        self.img, self.kind, self.root = img, fs_type(img), None
        if self.kind == 'erofs':
            self.root = work / 'system-root'
            erofs_extract(img, self.root)
        elif self.kind != 'ext4':
            raise SystemExit(f'gate-shim: {img}: neither ext4 nor erofs')

    def ls(self, path):
        if self.root is None:
            return ls(self.img, path)
        d = self.root / path.lstrip('/')
        return sorted(os.listdir(d)) if d.is_dir() else []

    def copytree(self, path, dest_dir):
        if self.root is None:
            return rdump(self.img, path, dest_dir)
        src = self.root / path.lstrip('/')
        if not src.is_dir():
            return False
        Path(dest_dir).mkdir(parents=True, exist_ok=True)
        shutil.copytree(src, Path(dest_dir) / src.name, symlinks=True)
        return True

    def copyfile(self, path, dest):
        if self.root is None:
            return dump(self.img, path, dest)
        shutil.copyfile(self.root / path.lstrip('/'), dest)


def runtime_apex(image, work):
    names = [n for n in image.ls('/system/apex') if n.startswith('com.android.runtime') and
             n.endswith(('.apex', '.capex'))]
    if not names:
        raise SystemExit(f'gate-shim: {image.img} has no /system/apex/com.android.runtime.apex or .capex '
                         f'(/system/apex holds {len(image.ls("/system/apex"))} entries)')
    name = sorted(names, key=len)[0]
    apex = work / name
    image.copyfile(f'/system/apex/{name}', apex)
    if name.endswith('.capex'):                      # compressed APEX: a zip holding the real one
        with zipfile.ZipFile(apex) as z:
            with z.open('original_apex') as src, open(work / 'runtime.apex', 'wb') as dst:
                shutil.copyfileobj(src, dst, 16 << 20)
        apex.unlink()
        apex = work / 'runtime.apex'
    with zipfile.ZipFile(apex) as z:
        with z.open('apex_payload.img') as src, open(work / 'runtime_payload.img', 'wb') as dst:
            shutil.copyfileobj(src, dst, 16 << 20)
    apex.unlink()
    return work / 'runtime_payload.img'


def main():
    if len(sys.argv) != 4:
        raise SystemExit(__doc__)
    system_img, vendor_zip, out = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
    if fs_type(system_img) == 'ext4' and 'linker64' in ls(system_img, RUNTIME + '/bin'):
        print('gate-shim: the system image already has a flattened runtime APEX; no stand-in needed')
        return 3
    work = Path(tempfile.mkdtemp(prefix='gate-shim-', dir=out.parent))
    try:
        image = Image(system_img, work)
        root = work / 'root'
        system = root / 'system'
        if image.ls(RUNTIME + '/bin'):                       # flattened, but erofs: the gate still can't read it
            image.copytree(RUNTIME, system / 'apex')
        else:
            payload = runtime_apex(image, work)
            unpack_payload(payload, system / 'apex/com.android.runtime')
            payload.unlink()
        for sub in ('lib', 'lib64'):
            if not image.copytree('/system/' + sub, system):
                raise SystemExit(f'gate-shim: {system_img} has no /system/{sub} (top level: {image.ls("/")}, '
                                 f'/system: {image.ls("/system")[:20]})')
        if image.root is not None:
            shutil.rmtree(image.root)
        for linker, sub in (('linker64', 'lib64'), ('linker', 'lib')):
            if not (system / 'apex/com.android.runtime/bin' / linker).is_file():
                raise SystemExit(f'gate-shim: the runtime APEX has no bin/{linker}')
            if not (system / 'apex/com.android.runtime' / sub / 'bionic/libc.so').is_file():
                raise SystemExit(f'gate-shim: the runtime APEX has no {sub}/bionic/libc.so')
        with zipfile.ZipFile(vendor_zip) as z:
            with z.open('vendor.img') as src, open(work / 'vendor.img', 'wb') as dst:
                shutil.copyfileobj(src, dst, 16 << 20)
        vndk = system / 'apex/com.android.vndk.current'
        for sub in ('lib', 'lib64'):
            if not rdump(work / 'vendor.img', '/' + sub, vndk):
                raise SystemExit(f'gate-shim: the vendor image has no /{sub}')
        (work / 'vendor.img').unlink()
        size = sum(f.stat().st_size for f in root.rglob('*') if f.is_file() and not f.is_symlink())
        mb = size * 13 // 10 // (1 << 20) + 64
        tmp = out.with_name(out.name + '.tmp')
        tmp.unlink(missing_ok=True)
        subprocess.run(['mke2fs', '-q', '-F', '-t', 'ext4', '-O', '^metadata_csum', '-d', str(root), str(tmp), f'{mb}M'],
                       check=True, stdout=subprocess.DEVNULL)
        os.chmod(tmp, 0o644)
        os.replace(tmp, out)
        print(f'gate-shim: {out} ({mb} MB): A17 bionic, /system/lib{{,64}} and vendor libraries at the paths the '
              'gate reads')
        return 0
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == '__main__':
    sys.exit(main())
