"""Shared I/O and binary decoding helpers for tempo difftest drivers.

Batch file format: one case per line, ``target<TAB>hex-input``.
Output format: one line per case, ``OK:<payload>`` or ``ERR``, matching
``formal/Oracle/Codec.lean``.
"""


struct Case(Copyable, Movable):
    var target: String
    var data: List[UInt8]

    def __init__(out self, var target: String, var data: List[UInt8]):
        self.target = target^
        self.data = data^


def _nibble(c: UInt8) raises -> Int:
    if c >= 48 and c <= 57:
        return Int(c) - 48
    if c >= 97 and c <= 102:
        return Int(c) - 87
    if c >= 65 and c <= 70:
        return Int(c) - 55
    raise Error("difftest: bad hex digit")


def read_cases(path: String) raises -> List[Case]:
    var text: String
    with open(path, "r") as f:
        text = f.read()
    var b = text.as_bytes()
    var out = List[Case]()
    var i = 0
    var n = len(b)
    while i < n:
        var tab = i
        while tab < n and b[tab] != 9 and b[tab] != 10:
            tab += 1
        if tab >= n or b[tab] != 9:
            i = tab + 1
            continue
        var name = String(unsafe_from_utf8=b[i:tab])
        var j = tab + 1
        var data = List[UInt8]()
        while j + 1 < n and b[j] != 10:
            data.append(UInt8(_nibble(b[j]) * 16 + _nibble(b[j + 1])))
            j += 2
        while j < n and b[j] != 10:
            j += 1
        out.append(Case(name^, data^))
        i = j + 1
    return out^


def write_lines(path: String, lines: List[String]) raises:
    var out = String()
    for line in lines:
        out += line
        out += "\n"
    with open(path, "w") as f:
        f.write(out)


def read_be_u32(data: List[UInt8], pos: Int) -> UInt32:
    return (
        (UInt32(data[pos]) << 24)
        | (UInt32(data[pos + 1]) << 16)
        | (UInt32(data[pos + 2]) << 8)
        | UInt32(data[pos + 3])
    )


def read_be_i32(data: List[UInt8], pos: Int) -> Int32:
    return Int32(read_be_u32(data, pos))


def read_be_u64(data: List[UInt8], pos: Int) -> UInt64:
    return (UInt64(read_be_u32(data, pos)) << 32) | UInt64(
        read_be_u32(data, pos + 4)
    )


def read_be_i64(data: List[UInt8], pos: Int) -> Int64:
    return Int64(read_be_u64(data, pos))


def clamp_i64(x: Int64, lo: Int64, hi: Int64) -> Int64:
    if x < lo:
        return lo
    if x > hi:
        return hi
    return x


def append_be_u32(mut buf: List[UInt8], v: UInt32):
    buf.append(UInt8((v >> 24) & 0xFF))
    buf.append(UInt8((v >> 16) & 0xFF))
    buf.append(UInt8((v >> 8) & 0xFF))
    buf.append(UInt8(v & 0xFF))


def append_be_i32(mut buf: List[UInt8], v: Int32):
    append_be_u32(buf, UInt32(v))


def append_be_i64(mut buf: List[UInt8], v: Int64):
    var u = UInt64(v)
    append_be_u32(buf, UInt32((u >> 32) & 0xFFFFFFFF))
    append_be_u32(buf, UInt32(u & 0xFFFFFFFF))
