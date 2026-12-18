#!/usr/bin/env python3
"""sha256 Authenticode digest of PE files (what UEFI firmware extends into PCR 4)."""
import hashlib, struct, sys

# PE/COFF Authenticode sha256 of an image (what UEFI firmware extends into PCR 4).
def authenticode_sha256(data: bytes) -> str:
    if data[:2] != b"MZ": raise ValueError("no MZ header")
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    if data[pe:pe+4] != b"PE\0\0": raise ValueError("no PE signature")
    coff = pe + 4
    nsect, = struct.unpack_from("<H", data, coff + 2)
    opt_size, = struct.unpack_from("<H", data, coff + 16)
    opt = coff + 20
    magic, = struct.unpack_from("<H", data, opt)
    dd = opt + (112 if magic == 0x20B else 96)
    checksum = opt + 64
    cert_entry = dd + 4 * 8
    size_hdrs, = struct.unpack_from("<I", data, opt + 60)
    cert_off, cert_len = struct.unpack_from("<II", data, cert_entry)
    h = hashlib.sha256()
    h.update(data[:checksum]); h.update(data[checksum+4:cert_entry]); h.update(data[cert_entry+8:size_hdrs])
    hashed = size_hdrs
    secs = []
    for i in range(nsect):
        s = opt + opt_size + 40 * i
        raw_size, raw_ptr = struct.unpack_from("<II", data, s + 16)
        if raw_size: secs.append((raw_ptr, raw_size))
    for ptr, size in sorted(secs):
        h.update(data[ptr:ptr+size]); hashed = max(hashed, ptr + size)
    end = cert_off if (cert_len and cert_off >= hashed) else len(data)
    if end > hashed: h.update(data[hashed:end])
    return h.hexdigest()

# Raw bytes of the named section.
def section(data: bytes, name: bytes) -> bytes:
    pe = struct.unpack_from("<I", data, 0x3C)[0]; coff = pe + 4
    nsect, = struct.unpack_from("<H", data, coff + 2); opt_size, = struct.unpack_from("<H", data, coff + 16)
    for i in range(nsect):
        s = coff + 20 + opt_size + 40 * i
        if data[s:s+8].rstrip(b"\0") == name:
            vsize, _, raw_size, raw_ptr = struct.unpack_from("<IIII", data, s + 8)
            return data[raw_ptr:raw_ptr + min(vsize, raw_size)]
    raise KeyError(name)

if __name__ == "__main__":
    if sys.argv[1] == "--extract-linux":
        open(sys.argv[3], "wb").write(section(open(sys.argv[2], "rb").read(), b".linux"))
    else:
        for p in sys.argv[1:]: print(authenticode_sha256(open(p, "rb").read()), p)
