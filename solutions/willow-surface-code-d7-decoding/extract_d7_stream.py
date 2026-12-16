#!/usr/bin/env python3
"""
CRC32-verified extractor for patch d7_at_q6_7 from Zenodo 13273331
(google_105Q_surface_code_d3_d5_d7.zip).

Works both on a completed .zip archive and on an in-progress sequential .zip
download once the stream has passed all 30 d7_at_q6_7 runs (15 X + 15 Z),
verifying exact uncompressed byte length and IEEE CRC-32 against every entry's
ZIP local header / PK\x07\x08 data descriptor.
"""
import argparse
import os
import pathlib
import struct
import sys
import zlib

EXPECTED_RUNS = {
    f"{b}/r{r:02d}" if r < 100 else f"{b}/r{r}"
    for b in ("X", "Z")
    for r in (1, 10, 13, 30, 50, 70, 90, 110, 130, 150, 170, 190, 210, 230, 250)
}
PREFIX = "google_105Q_surface_code_d3_d5_d7/d7_at_q6_7/"


def extract_d7(zip_path: pathlib.Path, out_root: pathlib.Path, start_mb: int = 750) -> int:
    sz = zip_path.stat().st_size
    start_off = min(sz, start_mb * 1024 * 1024)
    print(f"[extract_d7] Scanning {zip_path} from {start_off/1e6:.1f} MB to {sz/1e6:.1f} MB...")

    # First pass: locate all PK\x03\x04 offsets for d7_at_q6_7 and verify a subsequent header follows
    headers = []
    after_d7_patch = None
    seen_d7 = False
    chunk_sz = 64 * 1024 * 1024
    with open(zip_path, "rb") as f:
        f.seek(start_off)
        base_off = start_off
        carry = b""
        while base_off < sz:
            to_read = min(chunk_sz, sz - base_off)
            chunk = f.read(to_read)
            if not chunk:
                break
            buf = carry + chunk
            buf_abs_start = base_off - len(carry)
            pos = 0
            limit = len(buf) - 300 if (base_off + len(chunk) < sz) else len(buf) - 30
            while pos <= limit:
                idx = buf.find(b"PK\x03\x04", pos)
                if idx < 0 or idx > limit:
                    break
                ver, flag, comp, mtime, mdate, crc, csize, usize, nlen, elen = struct.unpack_from(
                    "<HHHHHIIIHH", buf, idx + 4
                )
                if 5 < nlen < 240 and idx + 30 + nlen + elen <= len(buf):
                    name = buf[idx + 30 : idx + 30 + nlen].decode("utf-8", "ignore")
                    abs_hdr = buf_abs_start + idx
                    if name.startswith("google_105Q_surface_code_d3_d5_d7/"):
                        parts = name.split("/")
                        patch = parts[1] if len(parts) >= 2 else ""
                        if patch == "d7_at_q6_7":
                            seen_d7 = True
                            headers.append((abs_hdr, name, flag, comp, crc, csize, usize, nlen, elen))
                        elif seen_d7 and patch:
                            after_d7_patch = (abs_hdr, patch)
                            break
                pos = idx + 30
            if after_d7_patch is not None:
                break
            carry = buf[-300:]
            base_off += len(chunk)

    # Deduplicate headers by abs_hdr
    uniq = {}
    for h in headers:
        uniq[h[0]] = h
    headers = [uniq[k] for k in sorted(uniq)]

    runs_found = set()
    for _, name, *_ in headers:
        rel = name[len(PREFIX) :]
        parts = rel.split("/")
        if len(parts) >= 2 and parts[0] in ("X", "Z") and parts[1]:
            runs_found.add(f"{parts[0]}/{parts[1]}")

    missing = sorted(EXPECTED_RUNS - runs_found)
    print(f"[extract_d7] Found {len(headers)} d7 entries across {len(runs_found)}/30 runs. Next patch: {after_d7_patch}")
    if missing:
        print(f"[extract_d7] INCOMPLETE: still waiting for {len(missing)} runs: {missing}")
        return 2
    if after_d7_patch is None and sz < 5716907033:
        print("[extract_d7] Waiting for end of last d7 entry to finish streaming...")
        return 2

    out_root.mkdir(parents=True, exist_ok=True)
    extracted_files = 0
    skipped_existing = 0

    with open(zip_path, "rb") as f:
        for i, (abs_hdr, name, flag, comp, crc_hdr, csize_hdr, usize_hdr, nlen, elen) in enumerate(headers):
            rel = name[len(PREFIX) :]
            if not rel or rel.endswith("/"):
                (out_root / rel).mkdir(parents=True, exist_ok=True)
                continue
            dest = out_root / rel
            if dest.exists() and dest.stat().st_size == usize_hdr and usize_hdr > 0:
                skipped_existing += 1
                continue
            dest.parent.mkdir(parents=True, exist_ok=True)

            data_start = abs_hdr + 30 + nlen + elen
            if i + 1 < len(headers):
                next_hdr = headers[i + 1][0]
            elif after_d7_patch is not None:
                next_hdr = after_d7_patch[0]
            else:
                next_hdr = sz

            f.seek(data_start)
            comp_span = f.read(next_hdr - data_start)
            if comp == 0:
                raw = comp_span[:usize_hdr]
                rem = comp_span[usize_hdr:]
            elif comp == 8:
                dobj = zlib.decompressobj(-15)
                raw = dobj.decompress(comp_span) + dobj.flush()
                rem = dobj.unused_data
            else:
                raise RuntimeError(f"Unsupported compression {comp} on {rel}")

            if len(raw) != usize_hdr:
                raise RuntimeError(f"Size mismatch on {rel}: got {len(raw)} != {usize_hdr}")

            calc_crc = zlib.crc32(raw) & 0xFFFFFFFF
            if flag & 0x08:
                # Verify PK\x07\x08 data descriptor in unused_data
                if rem.startswith(b"PK\x07\x08"):
                    dd_crc = struct.unpack_from("<I", rem, 4)[0]
                else:
                    dd_crc = struct.unpack_from("<I", rem, 0)[0]
                if calc_crc != dd_crc:
                    raise RuntimeError(f"CRC32 mismatch on {rel}: {calc_crc:08x} != {dd_crc:08x}")
            elif crc_hdr != 0 and calc_crc != crc_hdr:
                raise RuntimeError(f"Header CRC32 mismatch on {rel}: {calc_crc:08x} != {crc_hdr:08x}")

            tmp = dest.with_suffix(dest.suffix + ".tmp")
            tmp.write_bytes(raw)
            tmp.replace(dest)
            extracted_files += 1

    print(
        f"[extract_d7] SUCCESS: {extracted_files} files newly extracted & CRC32-verified "
        f"({skipped_existing} already verified) into {out_root}"
    )
    return 0


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument(
        "--zip",
        type=pathlib.Path,
        default=pathlib.Path(
            str(pathlib.Path(__file__).resolve().parent / "data" / "google_105Q_surface_code_d3_d5_d7.zip")
        ),
    )
    ap.add_argument(
        "--out",
        type=pathlib.Path,
        default=pathlib.Path(
            os.environ.get("WILLOW_D7_ROOT", str(pathlib.Path(__file__).resolve().parent / "data" / "d7_at_q6_7"))
        ),
    )
    args = ap.parse_args()
    sys.exit(extract_d7(args.zip, args.out))
