#!/usr/bin/env python3
"""List libraries that vendor code NEEDS but an Android 17 vendor process can't load.

Android 13 vendor code (and the sphal namespace that EGL/Vulkan drivers load in) got libc++, libbase, libutils,
libcutils, libz, libhidlbase and friends from the VNDK APEX. Android 17 has no VNDK: those libraries must be in
/vendor itself, or be LLNDK (a short list the system exports to vendor). A prebuilt built against Android 13
(the nvidia-prolapse bundle, ANGLE) silently loses them, and the first dlopen fails at boot.

usage: vendor-deps.py PRODUCT_OUT        (e.g. out/target/product/waydroid_nvidia_tv_x86_64)
exit 0: everything resolves; exit 1: the missing libraries are listed.
"""
import os
import subprocess
import sys
from pathlib import Path

# LLNDK: what the system partition exports to vendor processes (Android 17, x86_64)
LLNDK = {'libEGL.so', 'libGLESv1_CM.so', 'libGLESv2.so', 'libGLESv3.so', 'libandroid_net.so', 'libbinder_ndk.so',
         'libc.so', 'libcgrouprc.so', 'libdl.so', 'libdl_android.so', 'libft2.so', 'liblog.so', 'libm.so',
         'libmediandk.so', 'libnativewindow.so', 'libneuralnetworks.so', 'libselinux.so', 'libsync.so',
         'libvndksupport.so', 'libvulkan.so', 'libapexsupport.so', 'libaconfig_storage_read_api_cc.so',
         'libstatssocket.so', 'libRS.so', 'libmediandk.so', 'libandroid_net.so'}


def is_elf(p):
    try:
        with open(p, 'rb') as f:
            return f.read(4) == b'\x7fELF'
    except OSError:
        return False


def needed(p):
    out = subprocess.run(['readelf', '-dW', str(p)], capture_output=True, text=True).stdout
    return [l.split('[', 1)[1].split(']', 1)[0] for l in out.splitlines() if '(NEEDED)' in l]


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    po = Path(sys.argv[1])
    roots = [po / 'vendor', po / 'odm', po / 'vendor' / 'odm']
    missing = {}
    for lib in ('lib', 'lib64'):
        # the sphal/vendor namespaces search these (Android 17 linkerconfig)
        dirs = [r / lib / s for r in roots for s in ('', 'egl', 'hw')]
        have = {f for d in dirs if d.is_dir() for f in os.listdir(d)}
        for d in dirs:
            if not d.is_dir():
                continue
            for f in sorted(d.iterdir()):
                if f.is_file() and is_elf(f):
                    for n in needed(f):
                        if n not in have and n not in LLNDK:
                            missing.setdefault((lib, n), []).append(str(f.relative_to(po)))
    for r in roots:                                   # executables: their bitness decides the lib dir
        for bindir in (r / 'bin',):
            if not bindir.is_dir():
                continue
            for f in bindir.rglob('*'):
                if f.is_file() and is_elf(f):
                    with open(f, 'rb') as fh:
                        lib = 'lib64' if fh.read(5)[4] == 2 else 'lib'
                    have = {x for s in ('', 'hw') for r2 in roots if (r2 / lib / s).is_dir()
                            for x in os.listdir(r2 / lib / s)}
                    for n in needed(f):
                        if n not in have and n not in LLNDK:
                            missing.setdefault((lib, n), []).append(str(f.relative_to(po)))
    if not missing:
        print('vendor-deps: every library vendor code needs is in /vendor or LLNDK')
        return 0
    print(f'vendor-deps: {len(missing)} libraries vendor code needs are neither in /vendor nor LLNDK:')
    for (lib, n), users in sorted(missing.items()):
        print(f'  {lib}/{n:40s} needed by {", ".join(users[:4])}{" ..." if len(users) > 4 else ""}')
    return 1


if __name__ == '__main__':
    sys.exit(main())
