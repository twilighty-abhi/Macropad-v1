# CutPad file transfer over the data serial port (spec/SPEC.md §3).
#
# boot.py hides the CIRCUITPY drive and makes the filesystem writable by this code,
# so the Mac app sends profiles.json as lines on the data port instead of copying it
# to a drive:  PUT <size> <crc32 hex> · PUTD <base64 of <=384 bytes> … · PUTEND
# The file is written to profiles.json.tmp, checked (size + CRC-32) and renamed.
# GET streams the current file back (FILE <size> <crc> · FILED <base64> … · FILE END).
# DRIVE shows the drive for one boot (firmware updates) and resets the pad.
#
# Precompiled to padfs.mpy (build_mpy.sh), like the other modules.

import gc
import os
import binascii
import storage

PATH = "/profiles.json"
TMP = "/profiles.json.tmp"
MARK = "/drive_once"     # boot.py shows the drive once if this exists (and removes it)
CHUNK = 384              # raw bytes per FILED line (512 base64 chars)
TIMEOUT = 5.0            # a PUT with no data for this long is dropped

COMMANDS = ("PUT", "PUTD", "PUTEND", "GET", "DRIVE")
# host() results -> toast: 1 transfer started, 2 failed, 3 written (reload), 4 drive (reset)
TOASTS = (None, "SYNCING", "SYNC ERR", "SYNCED", "DRIVE ON")

_f = None
_size = 0
_crc = 0
_got = 0
_run = 0
_until = 0.0


def writable():
    """True when boot.py hid the drive, so this code may write files."""
    try:
        return not storage.getmount("/").readonly
    except Exception:
        return False


def _abort():
    global _f
    if _f is not None:
        try:
            _f.close()
        except OSError:
            pass
        _f = None
    try:
        os.remove(TMP)
    except OSError:
        pass


def check_timeout(now, send):
    """Drops a stalled PUT."""
    if _f is not None and now > _until:
        _abort()
        send("ERR PUT timeout")


def put(cmd, arg, now):
    """Handles PUT / PUTD / PUTEND. Returns (reply line or None, done).
    done is True once a complete, checked file replaced profiles.json."""
    global _f, _size, _crc, _got, _run, _until
    if cmd == "PUT":
        _abort()
        if not writable():
            return ("ERR PUT drive is shown; copy profiles.json to it", False)
        bits = arg.split()
        try:
            size = int(bits[0])
            crc = int(bits[1], 16)
        except (ValueError, IndexError):
            return ("ERR PUT bad header", False)
        if not 0 < size <= 262144:
            return ("ERR PUT bad size", False)
        try:
            _f = open(TMP, "wb")
        except OSError as e:
            return ("ERR PUT open: %r" % e, False)
        _size, _crc, _got, _run, _until = size, crc, 0, 0, now + TIMEOUT
        return (None, False)
    if _f is None:
        return (None, False)          # after an error: the rest of the transfer is ignored
    if cmd == "PUTD":
        try:
            b = binascii.a2b_base64(arg)
            _f.write(b)
        except Exception as e:
            _abort()
            return ("ERR PUT data: %r" % e, False)
        _got += len(b)
        _run = binascii.crc32(b, _run)
        _until = now + TIMEOUT
        if _got > _size:
            _abort()
            return ("ERR PUT too long", False)
        return (None, False)
    # PUTEND
    try:
        _f.close()
    except OSError:
        pass
    _f = None
    if _got != _size or (_run & 0xFFFFFFFF) != _crc:
        _abort()
        return ("ERR PUT check failed (%d/%d bytes)" % (_got, _size), False)
    try:
        try:
            os.remove(PATH)
        except OSError:
            pass
        os.rename(TMP, PATH)
    except OSError as e:
        return ("ERR PUT rename: %r" % e, False)
    return ("PUT OK %d" % _size, True)


def _w(serial, data):
    n = 0
    while n < len(data):
        k = serial.write(data[n:] if n else data)
        if not k:
            raise OSError("write timeout")
        n += k


def get(serial):
    """Streams profiles.json to the host. Blocks (up to ~1 s per line) while the host reads."""
    try:
        size = os.stat(PATH)[6]
    except OSError:
        _w(serial, b"FILE NONE\n")
        return
    crc = 0
    with open(PATH, "rb") as f:
        while True:
            b = f.read(CHUNK)
            if not b:
                break
            crc = binascii.crc32(b, crc)
    old = serial.write_timeout
    serial.write_timeout = 1.0
    try:
        _w(serial, ("FILE %d %08x\n" % (size, crc & 0xFFFFFFFF)).encode())
        with open(PATH, "rb") as f:
            while True:
                b = f.read(CHUNK)
                if not b:
                    break
                _w(serial, b"FILED " + binascii.b2a_base64(b))
        _w(serial, b"FILE END\n")
    finally:
        serial.write_timeout = old


def show_drive_once():
    """Marks the next boot to show the drive. Returns an error text, or None."""
    if not writable():
        return "drive already shown"
    try:
        with open(MARK, "w") as f:
            f.write("1")
    except OSError as e:
        return repr(e)
    return None


def host(cmd, arg, now, serial, send):
    """Handles a COMMANDS line from the host. Returns 0, or a TOASTS index: 3 = the
    caller reloads the code (new profiles), 4 = the caller resets the pad (drive)."""
    if cmd == "GET":
        if serial and serial.connected:
            get(serial)
        return 0
    if cmd == "DRIVE":
        e = show_drive_once()
        if e:
            send("ERR DRIVE " + e)
            return 0
        send("DRIVE OK")
        return 4
    reply, done = put(cmd, arg, now)
    if reply:
        send(reply)
    if done:
        return 3
    if reply:
        return 2
    return 1 if cmd == "PUT" else 0


def print_mem():
    gc.collect()
    free, alloc = gc.mem_free(), gc.mem_alloc()
    # The CircuitPython heap grows on demand, so also probe what can be allocated.
    blocks = []
    total = 0
    size = 65536
    while size >= 256:
        try:
            blocks.append(bytearray(size))
            total += size
        except MemoryError:
            size //= 2
    largest = len(blocks[0]) if blocks else 0
    blocks = None
    gc.collect()
    print("MEM free %d alloc %d allocatable %d largest %d" % (free, alloc, total, largest))
