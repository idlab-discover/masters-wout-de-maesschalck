#!/usr/bin/env python3
"""pe_tools.py: PE/COFF helpers, standard library only.

  pe_tools.py hash FILE              Authenticode digest of a PE image (sha256, sha384)
  pe_tools.py section FILE NAME      raw bytes of one section (e.g. .cmdline of a UKI add-on)

Firmware measures the Authenticode hash into PCR 4, not the file's sha256: it skips the checksum,
the certificate-table entry and any signature (Microsoft Authenticode PE spec, "Calculating the PE Image Hash").
"""
import hashlib
import struct
import sys


# Not a valid PE/COFF image.
class PEError(Exception):
    pass


# Parse the headers: sections, checksum offset and certificate-table directory entry.
def _parse(data):
    if data[:2] != b"MZ":
        raise PEError("not a PE file (no MZ header)")
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    if data[pe:pe + 4] != b"PE\0\0":
        raise PEError("not a PE file (no PE signature)")
    coff = pe + 4
    nsec, = struct.unpack_from("<H", data, coff + 2)
    optsz, = struct.unpack_from("<H", data, coff + 16)
    opt = coff + 20
    magic, = struct.unpack_from("<H", data, opt)
    if magic == 0x20B:      # PE32+
        dirs = opt + 112
        nrva_off = opt + 108
    elif magic == 0x10B:    # PE32
        dirs = opt + 96
        nrva_off = opt + 92
    else:
        raise PEError("unknown optional header magic 0x%x" % magic)
    nrva, = struct.unpack_from("<I", data, nrva_off)
    size_of_headers, = struct.unpack_from("<I", data, opt + 60)
    sections = []
    sec = opt + optsz
    for i in range(nsec):
        o = sec + 40 * i
        name = data[o:o + 8].rstrip(b"\0").decode("ascii", "replace")
        vsize, vaddr, rawsz, rawptr = struct.unpack_from("<IIII", data, o + 8)
        sections.append({"name": name, "raw_size": rawsz, "raw_ptr": rawptr, "virt_size": vsize})
    return {
        "checksum_off": opt + 64,
        "cert_entry_off": dirs + 4 * 8 if nrva > 4 else None,
        "size_of_headers": size_of_headers,
        "sections": sections,
    }


def authenticode(data, algs=("sha256", "sha384")):
    """Return {alg: hexdigest} of the Authenticode hash of the PE image `data`."""
    p = _parse(data)
    cert_off = cert_size = 0
    if p["cert_entry_off"] is not None:
        cert_off, cert_size = struct.unpack_from("<II", data, p["cert_entry_off"])
    hs = {a: hashlib.new(a) for a in algs}

    # Feed a chunk to every hash.
    def feed(chunk):
        for h in hs.values():
            h.update(chunk)

    co = p["checksum_off"]
    if p["cert_entry_off"] is not None:
        ce = p["cert_entry_off"]
        feed(data[:co])
        feed(data[co + 4:ce])
        feed(data[ce + 8:p["size_of_headers"]])
    else:
        feed(data[:co])
        feed(data[co + 4:p["size_of_headers"]])
    hashed = p["size_of_headers"]
    for s in sorted((s for s in p["sections"] if s["raw_size"]), key=lambda s: s["raw_ptr"]):
        feed(data[s["raw_ptr"]:s["raw_ptr"] + s["raw_size"]])
        hashed += s["raw_size"]
    if len(data) > hashed:
        extra = len(data) - hashed - (cert_size if cert_off else 0)
        if extra > 0:
            feed(data[hashed:hashed + extra])
    return {a: h.hexdigest() for a, h in hs.items()}


# Raw bytes of one section, or None if it is absent.
def section(data, name):
    p = _parse(data)
    for s in p["sections"]:
        if s["name"] == name:
            return data[s["raw_ptr"]:s["raw_ptr"] + s["raw_size"]]
    raise PEError("no section %s" % name)


# Command line: hash FILE | section FILE NAME.
def main(argv):
    if len(argv) == 3 and argv[1] == "hash":
        with open(argv[2], "rb") as f:
            d = authenticode(f.read())
        for a, h in d.items():
            print("%s %s" % (a, h))
        return 0
    if len(argv) == 4 and argv[1] == "section":
        with open(argv[2], "rb") as f:
            sys.stdout.buffer.write(section(f.read(), argv[3]).rstrip(b"\0"))
        return 0
    print(__doc__.split("\n\n")[0], file=sys.stderr)
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except (PEError, OSError) as e:
        print("pe_tools: %s" % e, file=sys.stderr)
        sys.exit(1)
