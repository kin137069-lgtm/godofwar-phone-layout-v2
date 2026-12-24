#!/usr/bin/env python3
"""Inject GowV2Overlay.dylib into a copy of the build13 IPA.

Adds one LC_LOAD_DYLIB to ps2run (header has >27KB pad before the
first section, verified) and places the dylib in Frameworks/.
Every other entry is copied byte-identical with its permissions.
The result must be re-signed by the sideload installer (SideStore/
AltStore do this), same as any injected IPA.
"""
import struct
import sys
import zipfile

LOAD_PATH = b"@executable_path/Frameworks/GowV2Overlay.dylib"
DYLIB_ENTRY = "Payload/God of War.app/Frameworks/GowV2Overlay.dylib"
EXE_ENTRY = "Payload/God of War.app/ps2run"


def patch_macho(data: bytes) -> bytes:
    magic, cputype, _sub, filetype, ncmds, sizeofcmds, _flags, _res = (
        struct.unpack_from("<IIIIIIII", data, 0)
    )
    assert magic == 0xFEEDFACF, hex(magic)  # MH_MAGIC_64
    assert cputype == 0x0100000C, hex(cputype)  # arm64
    assert filetype == 2  # MH_EXECUTE
    if LOAD_PATH in data[: 32 + sizeofcmds]:
        raise SystemExit("load command already present")
    cmdsize = (24 + len(LOAD_PATH) + 1 + 7) & ~7
    # first section file offset bounds the usable header pad
    off = 32
    first_off = len(data)
    for _ in range(ncmds):
        cmd, size = struct.unpack_from("<II", data, off)
        if cmd == 0x19:  # LC_SEGMENT_64
            nsects = struct.unpack_from("<I", data, off + 64)[0]
            for s in range(nsects):
                so = off + 72 + s * 80
                offset = struct.unpack_from("<I", data, so + 48)[0]
                if offset:
                    first_off = min(first_off, offset)
        off += size
    end = 32 + sizeofcmds
    assert end + cmdsize <= first_off, (end, cmdsize, first_off)
    assert data[end : end + cmdsize] == b"\0" * cmdsize, "pad not zero"
    out = bytearray(data)
    # LC_LOAD_DYLIB: cmd, cmdsize, name.off, timestamp, cur_ver, compat_ver
    struct.pack_into("<IIIIII", out, end, 0xC, cmdsize, 24, 2, 0, 0)
    out[end + 24 : end + 24 + len(LOAD_PATH)] = LOAD_PATH
    struct.pack_into("<I", out, 16, ncmds + 1)
    struct.pack_into("<I", out, 20, sizeofcmds + cmdsize)
    return bytes(out)


def main() -> None:
    src_ipa, dylib_path, out_ipa = sys.argv[1:4]
    dylib = open(dylib_path, "rb").read()
    assert dylib[:4] == b"\xcf\xfa\xed\xfe", "dylib is not Mach-O 64"
    zin = zipfile.ZipFile(src_ipa)
    names = zin.namelist()
    assert EXE_ENTRY in names and DYLIB_ENTRY not in names
    with zipfile.ZipFile(out_ipa, "w", zipfile.ZIP_DEFLATED) as zout:
        for info in zin.infolist():
            data = zin.read(info.filename)
            if info.filename == EXE_ENTRY:
                data = patch_macho(data)
            zi = zipfile.ZipInfo(info.filename, info.date_time)
            zi.external_attr = info.external_attr
            zi.compress_type = zipfile.ZIP_DEFLATED
            zout.writestr(zi, data)
        zi = zipfile.ZipInfo(DYLIB_ENTRY)
        zi.external_attr = 0o100755 << 16
        zi.compress_type = zipfile.ZIP_DEFLATED
        zout.writestr(zi, dylib)
    print("wrote", out_ipa)


if __name__ == "__main__":
    main()
