#!/usr/bin/env python3
"""vendor_reference.py -- write vendor-reference.json: the values an OS vendor
would PUBLISH for one image build, derived from the build's own files.

Called by build-image.sh after the UKI stage. Standard library only.

What is in it (all computed here from files, none copied from a booted VM):
  rootfs   dm-verity root hash, the two partition UUIDs derived from it,
           sha256 of the disk image
  uki      sha256 of the file, the PE Authenticode digests (what firmware
           measures into PCR 4: see pe_tools.py), the command line
  kernel   version, sha256 of the vmlinuz and initrd that went into the UKI
  inputs   layout number, Ubuntu version, sha256 of the base .debs

What is NOT in it, on purpose:
  PCR 0     firmware: the platform operator's value (igvmmeasure, E1)
  PCR 4/11  predictions: not yet derived from the digests above; the plan
            tracks verifying that offline against a booted VM
  PCR 12    the developer's UKI add-on

The initrd inside the UKI is not reproducible, so these values describe THIS
build. Publish them next to the artifacts they were computed from.
"""
import argparse
import datetime
import hashlib
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pe_tools  # noqa: E402


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def fmt_uuid(h):
    h = h.lower()
    return "%s-%s-%s-%s-%s" % (h[0:8], h[8:12], h[12:16], h[16:20], h[20:32])


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--out", required=True)
    ap.add_argument("--layout", required=True)
    ap.add_argument("--ubuntu-version-id", required=True)
    ap.add_argument("--mode", required=True, choices=["verity", "rw"])
    ap.add_argument("--uki", required=True)
    ap.add_argument("--uki-cmdline-file", required=True)
    ap.add_argument("--kernel-ver", required=True)
    ap.add_argument("--kernel-dir", required=True)
    ap.add_argument("--rootfs-img")
    ap.add_argument("--roothash-file")
    ap.add_argument("--base-debs-dir")
    ap.add_argument("--components", help="JSON file: attestation components shipped in the root fs")
    a = ap.parse_args()

    with open(a.uki, "rb") as f:
        uki_bytes = f.read()
    with open(a.uki_cmdline_file) as f:
        cmdline = f.read()
    try:
        auth = pe_tools.authenticode(uki_bytes)
    except pe_tools.PEError as e:
        sys.exit("vendor_reference: %s: %s" % (a.uki, e))

    # The UKI file must carry the command line we say it carries
    try:
        embedded = pe_tools.section(uki_bytes, ".cmdline").rstrip(b"\0").decode()
    except pe_tools.PEError:
        embedded = None
    # ukify's padding of the section is not verified: compare without surrounding whitespace
    cmdline_ok = (embedded is not None and embedded.strip() == cmdline.strip())

    rootfs = {"mode": a.mode, "root_hash": None}
    if a.mode == "verity":
        rh = open(a.roothash_file).read().strip()
        if not re.fullmatch(r"[0-9a-f]{64}", rh):
            sys.exit("vendor_reference: %s is not a sha256 root hash" % a.roothash_file)
        m = re.search(r"(?:^| )roothash=([0-9a-f]{64})(?: |$)", cmdline)
        if not m or m.group(1) != rh:
            sys.exit("vendor_reference: the UKI command line does not carry roothash=%s" % rh)
        rootfs.update({
            "root_hash": rh,
            "data_partuuid": fmt_uuid(rh[:32]),
            "hash_partuuid": fmt_uuid(rh[32:]),
            "image": os.path.basename(a.rootfs_img),
            "image_sha256": sha256_file(a.rootfs_img),
            "image_bytes": os.path.getsize(a.rootfs_img),
        })

    kv = a.kernel_ver
    kernel = {"version": kv}
    for key, name in (("vmlinuz_sha256", "vmlinuz-%s" % kv), ("initrd_sha256", "initrd.img-%s" % kv)):
        p = os.path.join(a.kernel_dir, name)
        kernel[key] = sha256_file(p) if os.path.exists(p) else None

    debs = []
    if a.base_debs_dir and os.path.isdir(a.base_debs_dir):
        for n in sorted(os.listdir(a.base_debs_dir)):
            if n.endswith(".deb"):
                debs.append({"file": n, "sha256": sha256_file(os.path.join(a.base_debs_dir, n))})

    doc = {
        "schema": "vendor-reference/1",
        "created": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
        "producer": "build-image.sh",
        "note": "Describes this build only: the initrd inside the UKI is not reproducible, so "
                "rebuilding gives a new UKI and new values. PCR 0 (firmware) and PCR 12 (add-on) "
                "are other parties' values.",
        "inputs": {
            "image_layout": a.layout,
            "ubuntu_version_id": a.ubuntu_version_id,
            "base_debs": debs,
        },
        "kernel": kernel,
        "rootfs": rootfs,
        "uki": {
            "file": os.path.basename(a.uki),
            "sha256": hashlib.sha256(uki_bytes).hexdigest(),
            "authenticode_sha256": auth["sha256"],
            "authenticode_sha384": auth["sha384"],
            "cmdline": cmdline,
            "cmdline_matches_embedded_section": cmdline_ok,
        },
    }
    if a.components:
        with open(a.components) as f:
            doc["components"] = json.load(f)
    tmp = a.out + ".tmp"
    with open(tmp, "w") as f:
        json.dump(doc, f, indent=2)
        f.write("\n")
    os.replace(tmp, a.out)

    print("vendor-reference.json:")
    if a.mode == "verity":
        print("  root hash            %s" % rootfs["root_hash"])
    print("  UKI sha256           %s" % doc["uki"]["sha256"])
    print("  UKI authenticode256  %s" % auth["sha256"])
    if not cmdline_ok:
        print("  WARNING: the saved command line differs from the UKI's .cmdline section "
              "(embedded: %r)" % embedded, file=sys.stderr)


if __name__ == "__main__":
    main()
