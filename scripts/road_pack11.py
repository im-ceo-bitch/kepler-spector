"""Lossless build-time transport of SPCTRT01. Raw SGR pins remain authoritative."""
from array import array
from itertools import chain
from pathlib import Path
from struct import pack as u32
import sys
import zlib


def _deltas(values):
    previous = 0
    for value in values:
        d = value - previous
        yield (d << 1) ^ (d >> 31)
        previous = value


def _times(lengths, times):
    # Most static durations are the integer ceiling at an integer speed.
    # Only use that shorter representation when it round-trips exactly.
    for length, duration in zip(lengths, times):
        if not 0 < duration < 2**31 or not length:
            raise ValueError("Invalid road metrics")
        scaled = 36 * length
        k = (scaled + 5 * duration) // (10 * duration)
        if 0 < k < 256 and (scaled + 10 * k - 1) // (10 * k) == duration:
            yield k
        else:
            yield duration | 0x80000000


def _targets(nodes, sources, targets, remap, offsets, arcs):
    # A legal turn leads to an edge starting at the previous edge's end.
    # Store its rank in that node's *original edge order*, never reorder it.
    degree = array("I", [0]) * nodes
    ranks = array("I")
    for node in sources:
        ranks.append(degree[node])
        degree[node] += 1
    edges = len(sources)
    for state, (begin, end) in enumerate(zip(offsets, offsets[1:])):
        node = targets[state if state < edges else remap[state - edges]]
        for i in range(begin, end):
            nxt = arcs[i]
            if nxt < edges and sources[nxt] == node:
                yield ranks[nxt]
            else:
                # Via-way states and any non-local transition stay literal.
                yield nxt | 0x80000000


def _codec(source: Path, destination: Path, checking: bool):
    """Package a city graph. No external tools or code generation required."""
    data = source.read_bytes()
    if (sys.byteorder != "little" or array("I").itemsize != 4 or len(data) % 4
            or len(data) < 144 or data[:8] != b"SPCTRT01" or len(data) > 36_000_000):
        raise ValueError("Expected a little-endian SPCTRT01 graph")
    words = memoryview(data).cast("I")
    n, e, states, arcs, width, height, refs = words[22:29]
    roads = 36 + n * 2
    remap = roads + 4 * e
    offsets = remap + states - e
    turns = offsets + states + 1
    cells = turns + arcs
    grid = cells + width * height + 1
    if not (0 < n <= 1_000_000 and 0 < e <= states <= 1_000_000
            and width and height and grid + refs == len(words)
            and words[offsets] == 0 and words[turns - 1] == arcs):
        raise ValueError("Unsupported graph layout")
    output = bytearray(b"SPCRDZ01" + data[:144])
    position = len(output)
    if checking:
        if destination.stat().st_size >= len(data):
            raise ValueError("Packed graph larger than source")
        packed = destination.read_bytes()
        if not packed.startswith(output):
            raise ValueError("Invalid packed graph header")

    def lane(values, count):
        nonlocal position
        raw = array("I", values).tobytes()
        if len(raw) != count * 4:
            raise ValueError("Unexpected lane length")
        if raw:
            planes = b"".join(raw[i::4] for i in range(4))
            if checking:
                size = int.from_bytes(packed[position:position+4], "little")
                position += 4
                if not 0 < size <= len(packed) - position:
                    raise ValueError("Invalid lane size")
                stream = zlib.decompressobj()
                try:
                    actual = stream.decompress(packed[position:position+size], len(planes) + 1)
                except zlib.error as error:
                    raise ValueError("Damaged road lane") from error
                if not stream.eof or stream.unused_data or actual != planes:
                    raise ValueError("Road lane mismatch")
                position += size
                return
            payload = zlib.compress(planes, 5)
            output.extend(u32("<I", len(payload)))
            output.extend(payload)

    lane(_deltas(words[36:roads:2]), n)
    lane(_deltas(words[37:roads:2]), n)
    sources, targets, lengths, times = (words[roads+i:remap:4] for i in range(4))
    lane(_deltas(v for pair in zip(sources, targets) for v in pair), 2 * e)
    lane((v if v != old else 0 for v, old in zip(lengths, chain([0], lengths))), e)
    lane(_times(lengths, times), e)
    lane(words[remap:offsets], states - e)
    lane(_deltas(words[offsets:turns]), states + 1)
    lane(_targets(n, sources, targets, words[remap:offsets], words[offsets:turns], words[turns:cells]), arcs)
    lane(_deltas(words[cells:grid]), grid - cells)
    lane(_deltas(words[grid:]), refs)
    if checking:
        if position != len(packed):
            raise ValueError("Trailing graph bytes")
        return True
    if source.resolve() == destination.resolve():
        raise ValueError("Refusing to replace the input graph")
    if len(output) >= len(data):
        raise ValueError("Packed graph larger than source")
    destination.write_bytes(output)


def pack(source: Path, destination: Path):
    _codec(source, destination, False)


def verify(source: Path, packed: Path) -> bool:
    """Recompute each uncompressed lane. Different zlib versions are valid."""
    return _codec(source, packed, True)
