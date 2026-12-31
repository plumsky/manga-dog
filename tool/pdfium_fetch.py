#!/usr/bin/env python3
"""Fetch the PDFium native library at build time from a PyPI-compatible mirror.

Extracts the binary from pypdfium2 wheels (BSD-3-Clause / Apache-2.0 AND
LicenseRef-PdfiumThirdParty). The macOS build combines arm64 and x86_64 slices
into a universal Mach-O so both Apple Silicon and Intel are supported.

Environment overrides:
  PDFIUM_MIRROR           Base URL for PyPI package paths
                          (default: https://pypi.tuna.tsinghua.edu.cn/packages)
  PDFIUM_MIRROR_FLAT=1    Treat PDFIUM_MIRROR as a flat directory of wheels
  PDFIUM_WHEEL_URL_<KEY>  Full wheel URL override, e.g. PDFIUM_WHEEL_URL_LINUX_X64
  PDFIUM_CACHE_DIR        Wheel cache directory
"""

import argparse
import hashlib
import os
import struct
import sys
import urllib.request
import zipfile
from pathlib import Path

VERSION = "4.30.0"
DEFAULT_MIRROR = "https://pypi.tuna.tsinghua.edu.cn/packages"

# (PyPI package path, path inside wheel)
WHEELS = {
    ("windows", "x64"): (
        "25/bd/56d9ec6b9f0fc4e0d95288759f3179f0fcd34b1a1526b75673d2f6d5196f/"
        "pypdfium2-4.30.0-py3-none-win_amd64.whl",
        "pypdfium2_raw/pdfium.dll",
    ),
    ("linux", "x64"): (
        "65/cd/3f1edf20a0ef4a212a5e20a5900e64942c5a374473671ac0780eaa08ea80/"
        "pypdfium2-4.30.0-py3-none-manylinux_2_17_x86_64.manylinux2014_x86_64.whl",
        "pypdfium2_raw/libpdfium.so",
    ),
    ("linux", "arm64"): (
        "11/63/28a73ca17c24b41a205d658e177d68e198d7dde65a8c99c821d231b6ee3d/"
        "pypdfium2-4.30.0-py3-none-manylinux_2_17_aarch64.manylinux2014_aarch64.whl",
        "pypdfium2_raw/libpdfium.so",
    ),
    ("macos", "x64"): (
        "c7/9a/c8ff5cc352c1b60b0b97642ae734f51edbab6e28b45b4fcdfe5306ee3c83/"
        "pypdfium2-4.30.0-py3-none-macosx_10_13_x86_64.whl",
        "pypdfium2_raw/libpdfium.dylib",
    ),
    ("macos", "arm64"): (
        "21/8b/27d4d5409f3c76b985f4ee4afe147b606594411e15ac4dc1c3363c9a9810/"
        "pypdfium2-4.30.0-py3-none-macosx_11_0_arm64.whl",
        "pypdfium2_raw/libpdfium.dylib",
    ),
}

CPU_X86_64 = 0x01000007
CPU_ARM64 = 0x0100000C
ELF_X86_64 = 62
ELF_AARCH64 = 183


def wheel_url(platform, arch, mirror):
    key = f"{platform.upper()}_{arch.upper()}"
    override = os.environ.get(f"PDFIUM_WHEEL_URL_{key}")
    if override:
        return override
    rel_path, _ = WHEELS[(platform, arch)]
    filename = rel_path.rsplit("/", 1)[-1]
    if os.environ.get("PDFIUM_MIRROR_FLAT") == "1":
        return f"{mirror.rstrip('/')}/{filename}"
    return f"{mirror.rstrip('/')}/{rel_path}"


def download(url, dest):
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(dest.suffix + ".part")
    try:
        urllib.request.urlretrieve(url, tmp)
        if zipfile.is_zipfile(tmp):
            os.replace(tmp, dest)
        else:
            raise RuntimeError(f"Downloaded file is not a valid wheel: {url}")
    finally:
        if tmp.exists():
            tmp.unlink()
    print(f"downloaded {dest.name} ({dest.stat().st_size} bytes)")


def extract_from_wheel(wheel_path, inner_path):
    with zipfile.ZipFile(wheel_path) as z:
        return z.read(inner_path)


def make_universal(arm64_data, x64_data):
    """Combine two 64-bit Mach-O slices into a universal (fat) dylib."""
    slices = []
    for data in (arm64_data, x64_data):
        if struct.unpack("<I", data[:4])[0] != 0xFEEDFACF:
            raise RuntimeError("Unexpected Mach-O header in PDFium dylib")
        cputype, cpusubtype = struct.unpack("<ii", data[4:12])
        slices.append((cputype, cpusubtype, data))
    align = 14  # 16 KiB, satisfies arm64 alignment
    step = 1 << align
    cursor = step
    offsets = []
    for _, _, data in slices:
        offsets.append(cursor)
        cursor = ((cursor + len(data) + step - 1) // step) * step

    out = bytearray(cursor)
    struct.pack_into(">II", out, 0, 0xCAFEBABE, len(slices))
    for i, ((cputype, cpusubtype, data), off) in enumerate(zip(slices, offsets)):
        struct.pack_into(">iiIII", out, 8 + 20 * i, cputype, cpusubtype, off, len(data), align)
        out[off:off + len(data)] = data
    return bytes(out)


def validate(data, platform, arch):
    if len(data) < 1_000_000:
        raise RuntimeError(f"PDFium binary too small: {len(data)} bytes")
    if platform == "windows":
        if data[:2] != b"MZ":
            raise RuntimeError("Invalid PE header in pdfium.dll")
    elif platform == "linux":
        if data[:4] != b"\x7fELF" or data[4] != 2:
            raise RuntimeError("Invalid 64-bit ELF header in libpdfium.so")
        machine = struct.unpack("<H", data[18:20])[0]
        expected = ELF_X86_64 if arch == "x64" else ELF_AARCH64
        if machine != expected:
            raise RuntimeError(f"ELF machine mismatch: got {machine}, expected {expected}")
    elif platform == "macos":
        if struct.unpack("<I", data[:4])[0] == 0xFEEDFACF:
            cputype = struct.unpack("<i", data[4:8])[0]
            expected = CPU_ARM64 if arch == "arm64" else CPU_X86_64
            if cputype != expected:
                raise RuntimeError(f"Mach-O cputype mismatch: {cputype} != {expected}")
            return
        if struct.unpack(">I", data[:4])[0] != 0xCAFEBABE:
            raise RuntimeError("Invalid Mach-O / fat header in libpdfium.dylib")
        count = struct.unpack(">I", data[4:8])[0]
        cputypes = set()
        for i in range(count):
            cputype, _, off, size, _ = struct.unpack(">iiIII", data[8 + 20 * i:8 + 20 * (i + 1)])
            if struct.unpack("<I", data[off:off + 4])[0] != 0xFEEDFACF:
                raise RuntimeError("Invalid Mach-O slice in universal dylib")
            if off + size > len(data):
                raise RuntimeError("Universal dylib slice out of bounds")
            cputypes.add(cputype)
        if not {CPU_ARM64, CPU_X86_64}.issubset(cputypes):
            raise RuntimeError(f"Universal dylib missing architecture: {cputypes}")
    else:
        raise RuntimeError(f"Unsupported platform: {platform}")


def write_output(out, data):
    meta = Path(str(out) + ".pdfium-meta")
    digest = hashlib.sha256(data).hexdigest()
    token = f"{VERSION} {digest}\n"
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_suffix(out.suffix + ".part")
    try:
        tmp.write_bytes(data)
        os.replace(tmp, out)
        meta.write_text(token)
    finally:
        if tmp.exists():
            tmp.unlink()
    print(f"installed {out} ({len(data)} bytes, sha256={digest[:16]})")


def fetch_library(platform, arch, out, cache_dir, mirror, force=False):
    out = Path(out)
    if not force and out.exists():
        meta = Path(str(out) + ".pdfium-meta")
        if meta.exists():
            digest = hashlib.sha256(out.read_bytes()).hexdigest()
            if meta.read_text() == f"{VERSION} {digest}\n":
                try:
                    validate(out.read_bytes(), platform, arch)
                    print(f"using cached {out} ({out.stat().st_size} bytes)")
                    return
                except Exception:
                    pass

    cache_dir = Path(cache_dir)
    cache_dir.mkdir(parents=True, exist_ok=True)
    needs = [("macos", "arm64"), ("macos", "x64")] if platform == "macos" else [(platform, arch)]
    payloads = {}
    for key in needs:
        rel_path, inner = WHEELS[key]
        wheel = cache_dir / rel_path.rsplit("/", 1)[-1]
        if not wheel.exists() or force:
            url = wheel_url(key[0], key[1], mirror)
            print(f"fetching {url}")
            try:
                download(url, wheel)
            except Exception as e:
                raise RuntimeError(
                    f"Failed to fetch {url} ({e}); set PDFIUM_MIRROR / "
                    "PDFIUM_WHEEL_URL_* to point at an internal mirror"
                ) from e
        payloads[key] = extract_from_wheel(wheel, inner)

    if platform == "macos":
        data = make_universal(payloads[("macos", "arm64")], payloads[("macos", "x64")])
    else:
        data = payloads[(platform, arch)]
    validate(data, platform, arch)
    write_output(out, data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform", required=True, choices=["windows", "linux", "macos"])
    parser.add_argument("--arch", default="x64", choices=["x64", "arm64"])
    parser.add_argument("--out", required=True, help="Output native library path")
    parser.add_argument("--cache-dir", default=os.environ.get("PDFIUM_CACHE_DIR", "build/pdfium_cache"))
    parser.add_argument("--mirror", default=os.environ.get("PDFIUM_MIRROR", DEFAULT_MIRROR))
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()
    try:
        fetch_library(args.platform, args.arch, args.out, args.cache_dir, args.mirror, args.force)
    except Exception as e:
        print(f"pdfium_fetch: {e}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
