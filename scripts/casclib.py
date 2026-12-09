"""
casclib.py — read files straight out of a local WoW install's CASC storage.

A thin ctypes wrapper over CascLib (https://github.com/ladislav-zezula/CascLib),
plus duration readers for MP3 and Ogg Vorbis that only need the start (and,
for Ogg, the end) of a file. Nothing is extracted to disk.

CascLib is not bundled: build it once and point CASCLIB_DLL (or --casclib) at
the shared library. On Windows with MinGW (e.g. Strawberry Perl's toolchain):

    git clone https://github.com/ladislav-zezula/CascLib.git
    cd CascLib
    cmake -S . -B build -G "MinGW Makefiles" -DCMAKE_BUILD_TYPE=Release ^
          -DCMAKE_DISABLE_FIND_PACKAGE_ZLIB=ON ^
          -DCMAKE_CXX_STANDARD_LIBRARIES="-lws2_32 -lwininet" ^
          -DCMAKE_SHARED_LINKER_FLAGS="-static-libgcc -static-libstdc++ -static"
    cmake --build build -j8          # -> build/libCascLib.dll

DISABLE_FIND_PACKAGE_ZLIB makes CascLib use its bundled zlib, so the DLL needs
nothing beyond Windows' own libraries.
"""

import ctypes
import os
import struct
from ctypes import wintypes as wt

CASC_OPEN_BY_FILEID = 3
CASC_INVALID_ID = 0xFFFFFFFF


class _FindData(ctypes.Structure):
    # CASC_FIND_DATA from CascLib.h (Windows: MAX_PATH = 260)
    _fields_ = [
        ("szFileName", ctypes.c_char * 260),
        ("CKey", ctypes.c_ubyte * 16),
        ("EKey", ctypes.c_ubyte * 16),
        ("TagBitMask", ctypes.c_ulonglong),
        ("FileSize", ctypes.c_ulonglong),
        ("szPlainName", ctypes.c_void_p),
        ("dwFileDataId", wt.DWORD),
        ("dwLocaleFlags", wt.DWORD),
        ("dwContentFlags", wt.DWORD),
        ("dwSpanCount", wt.DWORD),
        ("bits", wt.DWORD),  # bFileAvailable:1
        ("NameType", ctypes.c_int),
    ]


def load(dll_path: str) -> ctypes.CDLL:
    lib = ctypes.CDLL(dll_path)
    H = ctypes.c_void_p
    sigs = {
        "CascOpenStorage": ([ctypes.c_char_p, wt.DWORD, ctypes.POINTER(H)], ctypes.c_bool),
        "CascCloseStorage": ([H], ctypes.c_bool),
        "CascFindFirstFile": ([H, ctypes.c_char_p, ctypes.POINTER(_FindData), ctypes.c_char_p], H),
        "CascFindNextFile": ([H, ctypes.POINTER(_FindData)], ctypes.c_bool),
        "CascFindClose": ([H], ctypes.c_bool),
        "CascOpenFile": ([H, ctypes.c_void_p, wt.DWORD, wt.DWORD, ctypes.POINTER(H)], ctypes.c_bool),
        "CascCloseFile": ([H], ctypes.c_bool),
        "CascGetFileSize64": ([H, ctypes.POINTER(ctypes.c_ulonglong)], ctypes.c_bool),
        "CascSetFilePointer64": ([H, ctypes.c_longlong, ctypes.POINTER(ctypes.c_ulonglong), wt.DWORD], ctypes.c_bool),
        "CascReadFile": ([H, ctypes.c_void_p, wt.DWORD, ctypes.POINTER(wt.DWORD)], ctypes.c_bool),
        "GetCascError": ([], wt.DWORD),
    }
    for name, (args, res) in sigs.items():
        fn = getattr(lib, name)
        fn.argtypes, fn.restype = args, res
    return lib


class CascFile:
    def __init__(self, lib, handle):
        self._lib, self._h = lib, handle
        size = ctypes.c_ulonglong()
        self.size = size.value if lib.CascGetFileSize64(handle, ctypes.byref(size)) else 0

    def read_at(self, offset: int, count: int) -> bytes:
        offset = max(0, offset)
        count = max(0, min(count, self.size - offset))
        if count == 0:
            return b""
        self._lib.CascSetFilePointer64(self._h, offset, None, 0)
        buf = ctypes.create_string_buffer(count)
        got = wt.DWORD()
        if not self._lib.CascReadFile(self._h, buf, count, ctypes.byref(got)):
            raise OSError(f"CascReadFile failed (error {self._lib.GetCascError()})")
        return buf.raw[:got.value]

    def close(self):
        if self._h:
            self._lib.CascCloseFile(self._h)
            self._h = None

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()


class CascStorage:
    """A local install's storage for one product, e.g. ("C:/World of Warcraft", "wowf")."""

    def __init__(self, lib, wow_root: str, product: str):
        self._lib = lib
        self.product = product
        params = f"{os.path.normpath(wow_root)}*{product}".encode()
        self._h = ctypes.c_void_p()
        if not lib.CascOpenStorage(params, 0, ctypes.byref(self._h)):
            raise OSError(f"Cannot open CASC storage {params.decode()} (error {lib.GetCascError()})")

    def file_ids(self) -> dict:
        """Every FileDataID the product's root lists -> its uncompressed size."""
        found = {}
        fd = _FindData()
        hfind = self._lib.CascFindFirstFile(self._h, b"*", ctypes.byref(fd), None)
        if not hfind:
            return found
        try:
            while True:
                if fd.dwFileDataId != CASC_INVALID_ID:
                    found[fd.dwFileDataId] = fd.FileSize
                if not self._lib.CascFindNextFile(hfind, ctypes.byref(fd)):
                    break
        finally:
            self._lib.CascFindClose(hfind)
        return found

    def open(self, file_id: int):
        """Open by FileDataID; None if the file is missing or not stored locally."""
        h = ctypes.c_void_p()
        if not self._lib.CascOpenFile(self._h, ctypes.c_void_p(file_id), 0, CASC_OPEN_BY_FILEID, ctypes.byref(h)):
            return None
        return CascFile(self._lib, h)

    def close(self):
        if self._h:
            self._lib.CascCloseStorage(self._h)
            self._h = None

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()


# ---------------------------------------------------------------------------
# Durations from partial reads
# ---------------------------------------------------------------------------

_MP3_BITRATES_V1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
_MP3_BITRATES_V2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]
_MP3_RATES = {3: [44100, 48000, 32000], 2: [22050, 24000, 16000], 0: [11025, 12000, 8000]}
HEAD_BYTES = 16384


def _parse_mp3_frame(header: int):
    """Decode a 4-byte MPEG audio Layer III header, or None if it is not one."""
    if header >> 21 != 0x7FF:
        return None
    ver, layer = (header >> 19) & 3, (header >> 17) & 3
    br_idx, sr_idx = (header >> 12) & 15, (header >> 10) & 3
    if ver == 1 or layer != 1 or br_idx in (0, 15) or sr_idx == 3:
        return None
    return ver, br_idx, sr_idx, ((header >> 6) & 3) == 3


def mp3_duration(f: CascFile) -> float:
    head = f.read_at(0, HEAD_BYTES)
    pos = 0
    if head[:3] == b"ID3":
        pos = 10 + ((head[6] << 21) | (head[7] << 14) | (head[8] << 7) | head[9])
        if head[5] & 0x10:  # ID3v2.4 footer
            pos += 10
        head = f.read_at(pos, HEAD_BYTES)
        base, pos = pos, 0
    else:
        base = 0
    # Find the first real frame: a valid header whose successor is also valid
    # guards against stray 0xFFE sync bits inside tag padding.
    frame = None
    while pos + 4 <= len(head) - 4:
        frame = _parse_mp3_frame(struct.unpack(">I", head[pos:pos + 4])[0])
        if frame:
            break
        pos += 1
    if not frame:
        raise ValueError("no MPEG audio frame found")
    ver, br_idx, sr_idx, mono = frame
    rate = _MP3_RATES[ver][sr_idx]
    samples = 1152 if ver == 3 else 576
    side = (17 if mono else 32) if ver == 3 else (9 if mono else 17)
    xing = head[pos + 4 + side:pos + 16 + side]
    if xing[:4] in (b"Xing", b"Info") and struct.unpack(">I", xing[4:8])[0] & 1:
        return struct.unpack(">I", xing[8:12])[0] * samples / rate
    vbri = head[pos + 36:pos + 54]
    if vbri[:4] == b"VBRI":
        return struct.unpack(">I", vbri[14:18])[0] * samples / rate
    kbps = (_MP3_BITRATES_V1 if ver == 3 else _MP3_BITRATES_V2)[br_idx]
    audio_bytes = f.size - base - pos
    if f.read_at(f.size - 128, 3) == b"TAG":  # ID3v1 trailer
        audio_bytes -= 128
    return audio_bytes * 8 / (kbps * 1000)


def ogg_duration(f: CascFile) -> float:
    head = f.read_at(0, HEAD_BYTES)
    i = head.find(b"\x01vorbis")
    if i < 0:
        raise ValueError("Ogg stream is not Vorbis")
    rate = struct.unpack("<I", head[i + 12:i + 16])[0]
    tail = f.read_at(f.size - 65536, 65536)
    j = tail.rfind(b"OggS")
    if j < 0 or rate == 0:
        raise ValueError("no final Ogg page")
    return struct.unpack("<q", tail[j + 6:j + 14])[0] / rate


def audio_duration(f: CascFile) -> float:
    """Seconds of audio in an MP3 or Ogg Vorbis file, from partial reads."""
    if f.read_at(0, 4) == b"OggS":
        return ogg_duration(f)
    return mp3_duration(f)
