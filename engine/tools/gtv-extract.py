#!/usr/bin/env python3
"""Pull partitions out of a Google TV emulator system-image zip without
unpacking the whole 8 GB disk image.

usage: gtv-extract.py <image.zip> <outdir> <partition> [<partition> ...]

The zip holds x86_64/system.img: a GPT disk whose 'super' partition is an
Android dynamic-partition (LP) container. The member is read once, start to
end, and only the extents of the wanted partitions are written out.
"""
import os
import struct
import sys
import zipfile

SECTOR = 512


def main():
    src, outdir, want = sys.argv[1], sys.argv[2], set(sys.argv[3:])
    os.makedirs(outdir, exist_ok=True)
    zf = zipfile.ZipFile(src)
    name = next(n for n in zf.namelist() if n.endswith('/system.img'))
    f = zf.open(name)
    pos = 0
    head = f.read(4 << 20)
    pos = len(head)

    # GPT: header at LBA1, entries at the LBA it names
    gpt = head[SECTOR:SECTOR + 92]
    if gpt[:8] != b'EFI PART':
        sys.exit('system.img is not a GPT disk')
    ent_lba, n_ent, ent_sz = struct.unpack('<QII', gpt[72:88])
    super_off = None
    for i in range(n_ent):
        e = head[ent_lba * SECTOR + i * ent_sz:ent_lba * SECTOR + (i + 1) * ent_sz]
        if e[:16] == b'\0' * 16:
            continue
        pname = e[56:128].decode('utf-16le').rstrip('\0')
        if pname == 'super':
            super_off = struct.unpack('<Q', e[32:40])[0] * SECTOR
    if super_off is None:
        sys.exit('no super partition in system.img')

    need = super_off + 3 * 4096 + 65536 * 2
    while len(head) < need:
        b = f.read(need - len(head))
        if not b:
            sys.exit('truncated image')
        head += b
        pos = len(head)

    # LP metadata: geometry at +4096, primary metadata slot 0 at +12288
    if struct.unpack('<I', head[super_off + 4096:super_off + 4100])[0] != 0x616c4467:
        sys.exit('super has no LP geometry')
    m = super_off + 3 * 4096
    hdr = head[m:m + 256]
    if struct.unpack('<I', hdr[:4])[0] != 0x414C5030:
        sys.exit('super has no LP metadata header')
    hsz = struct.unpack('<I', hdr[8:12])[0]
    tsz = struct.unpack('<I', hdr[44:48])[0]
    tables = head[m + hsz:m + hsz + tsz]

    def desc(o):
        return struct.unpack('<III', hdr[o:o + 12])

    po, pn, pe = desc(80)
    eo, en, ee = desc(92)
    exts = [struct.unpack('<QIQI', tables[eo + i * ee:eo + i * ee + 24]) for i in range(en)]

    jobs = []  # (abs_offset, length, out_file, offset_in_out)
    outs = {}
    for i in range(pn):
        p = tables[po + i * pe:po + (i + 1) * pe]
        pname = p[:36].rstrip(b'\0').decode()
        _, first, count, _ = struct.unpack('<IIII', p[36:52])
        if pname not in want:
            continue
        path = os.path.join(outdir, pname + '.img')
        fh = open(path, 'wb')
        outs[pname] = fh
        at = 0
        for k in range(count):
            nsec, ttype, tdata, _ = exts[first + k]
            if ttype == 0:  # LP_TARGET_TYPE_LINEAR
                jobs.append((super_off + tdata * SECTOR, nsec * SECTOR, fh, at))
            at += nsec * SECTOR
        fh.truncate(at)
    missing = want - set(outs)
    if missing:
        sys.exit('partitions not found: ' + ', '.join(sorted(missing)))

    jobs.sort(key=lambda j: j[0])
    buf_start, buf = 0, head
    for off, length, fh, at in jobs:
        # data already read into head?
        while length:
            if off < pos:
                lo = off - buf_start
                chunk = buf[lo:lo + length]
                if not chunk:
                    sys.exit('extent before stream position')
            else:
                skip = off - pos
                while skip:
                    b = f.read(min(skip, 1 << 24))
                    if not b:
                        sys.exit('truncated image')
                    skip -= len(b)
                    pos += len(b)
                chunk = f.read(min(length, 1 << 24))
                if not chunk:
                    sys.exit('truncated image')
                buf_start, buf = pos, chunk
                pos += len(chunk)
            fh.seek(at)
            fh.write(chunk)
            at += len(chunk)
            off += len(chunk)
            length -= len(chunk)
    for fh in outs.values():
        fh.close()
    for pname in sorted(outs):
        print(pname, os.path.getsize(os.path.join(outdir, pname + '.img')))


if __name__ == '__main__':
    main()
