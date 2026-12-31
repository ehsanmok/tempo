"""POSIX platform layer for clocks, sleep, env, and file I/O.

Calls POSIX functions through the shared declarations in `libc`. They work
across 64-bit Linux (x86_64, aarch64), macOS (arm64), and BSD targets:

- `clock_gettime(2)` for wall-clock (`CLOCK_REALTIME`) and monotonic
  (`CLOCK_MONOTONIC`) nanosecond timestamps, plus Linux coarse fast clocks.
- `nanosleep(2)` with `EINTR` retry loop for monotonic sleeping.
- `open(2)`/`read(2)`/`close(2)`, `readlink(2)`, and `getenv(3)` for reading
  system `/usr/share/zoneinfo` TZif files, `/etc/localtime`, and `$TZ`.
"""

from std.collections import Array, List, Optional
from std.ffi import CStringSpan, c_char
from std.sys.info import CompilationTarget

import libc

# POSIX clock identifiers across Linux, macOS, and BSD.
comptime _CLOCK_REALTIME: Int32 = 0
comptime _CLOCK_MONOTONIC: Int32 = (
    Int32(6) if CompilationTarget.is_macos() else (
        Int32(1) if CompilationTarget.is_linux() else Int32(4)
    )
)
comptime _CLOCK_REALTIME_COARSE: Int32 = (
    Int32(5) if CompilationTarget.is_linux() else _CLOCK_REALTIME
)
comptime _CLOCK_MONOTONIC_COARSE: Int32 = (
    Int32(6) if CompilationTarget.is_linux() else _CLOCK_MONOTONIC
)

# Safety bound for reading system TZif files (real zoneinfo files are < 16 KiB).
comptime _MAX_ZONE_FILE_BYTES: Int = 2 * 1024 * 1024


struct _Timespec:
    """POSIX `struct timespec` (64-bit Linux, macOS, and BSD ABI)."""

    var tv_sec: Int64
    var tv_nsec: Int64

    @always_inline
    def __init__(out self, sec: Int64 = 0, nsec: Int64 = 0):
        self.tv_sec = sec
        self.tv_nsec = nsec


@always_inline
def realtime_now() -> Tuple[Int64, Int32]:
    """Return current UTC wall-clock `(secs, nsecs)` via `CLOCK_REALTIME`."""
    var ts = _Timespec()
    _ = libc.clock_gettime(_CLOCK_REALTIME, Pointer(to=ts))
    return (ts.tv_sec, Int32(ts.tv_nsec))


@always_inline
def realtime_now_coarse() -> Tuple[Int64, Int32]:
    """Return fast coarse UTC `(secs, nsecs)` (`CLOCK_REALTIME_COARSE` on Linux).
    """
    var ts = _Timespec()
    _ = libc.clock_gettime(_CLOCK_REALTIME_COARSE, Pointer(to=ts))
    return (ts.tv_sec, Int32(ts.tv_nsec))


@always_inline
def monotonic_now() -> Tuple[Int64, Int32]:
    """Return current monotonic `(secs, nsecs)` via `CLOCK_MONOTONIC`."""
    var ts = _Timespec()
    _ = libc.clock_gettime(_CLOCK_MONOTONIC, Pointer(to=ts))
    return (ts.tv_sec, Int32(ts.tv_nsec))


@always_inline
def monotonic_now_coarse() -> Tuple[Int64, Int32]:
    """Return fast coarse monotonic `(secs, nsecs)` (`CLOCK_MONOTONIC_COARSE` on Linux).
    """
    var ts = _Timespec()
    _ = libc.clock_gettime(_CLOCK_MONOTONIC_COARSE, Pointer(to=ts))
    return (ts.tv_sec, Int32(ts.tv_nsec))


def sleep_ns(secs: Int64, nsecs: Int32):
    """Sleep for `(secs, nsecs)` using POSIX `nanosleep(2)`, retrying on `EINTR`.
    """
    if secs < 0 or (secs == 0 and nsecs <= 0):
        return
    var req = _Timespec(secs, Int64(nsecs))
    var rem = _Timespec()
    while True:
        var rc = libc.nanosleep(Pointer(to=req), Pointer(to=rem))
        if rc == 0:
            break
        if rem.tv_sec <= 0 and rem.tv_nsec <= 0:
            break
        req = _Timespec(rem.tv_sec, rem.tv_nsec)
        rem = _Timespec()


def _to_cstr(s: StringSpan) -> List[UInt8]:
    """Copy `s` into a NUL-terminated byte buffer for C FFI."""
    var b = s.as_bytes()
    var n = len(b)
    var out = List[UInt8](capacity=n + 1)
    for i in range(n):
        out.append(b[i])
    out.append(0)
    return out^


@always_inline
def string_from_bytes[
    origin: Origin
](ptr: Pointer[UInt8, origin], length: Int) -> String:
    """Copy `length` ASCII/UTF-8 bytes from `ptr` into a `String`."""
    return String(
        StringSpan(unsafe_from_utf8=Span(unsafe_ptr=ptr, length=length))
    )


def get_env(name: StringSpan) -> Optional[String]:
    """Read a POSIX environment variable via `getenv(3)`."""
    var c_name = _to_cstr(name)
    var opt_ptr = libc.getenv(
        CStringSpan(
            unsafe_from_ptr=c_name.unsafe_ptr().unsafe_bitcast[c_char]()
        )
    )
    if not opt_ptr:
        return None
    var ptr = opt_ptr.value().unsafe_bitcast[UInt8]()
    var length = 0
    while ptr[unsafe_offset=length] != 0:
        length += 1
    return string_from_bytes(ptr, length)


def read_file_bytes(path: StringSpan) raises -> List[UInt8]:
    """Read an entire file into a `List[UInt8]` bounded by `_MAX_ZONE_FILE_BYTES`.
    """
    var out = List[UInt8](capacity=4096)
    with open(String(path), "r") as f:
        while True:
            var chunk = f.read_bytes(4096)
            var count = len(chunk)
            if count == 0:
                break
            if len(out) + count > _MAX_ZONE_FILE_BYTES:
                raise Error(
                    "tempo: zone file exceeds size limit: " + String(path)
                )
            for i in range(count):
                out.append(chunk[i])
    return out^


def readlink_path(path: StringSpan) -> Optional[String]:
    """Read a POSIX symlink target via `readlink(2)`."""
    var c_path = _to_cstr(path)
    var buf = Array[UInt8, 1024](uninitialized=True)
    var n = libc.readlink(
        CStringSpan(
            unsafe_from_ptr=c_path.unsafe_ptr().unsafe_bitcast[c_char]()
        ),
        buf.unsafe_ptr(),
        1024,
    )
    if n <= 0:
        return None
    return string_from_bytes(buf.unsafe_ptr(), Int(n))
