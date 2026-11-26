"""Compares a sent and a received byte stream and describes how they differ.

Used by SerialTest.py. One dropped byte shifts everything after it, so the
comparison realigns instead of reporting the rest of the stream as wrong.
"""

LOOKAHEAD = 8     # bytes that must agree again for a repair to be accepted
MAX_SKIP = 16     # longest run of lost or extra bytes treated as one event


def alignStreams(sent, received):
    """Walks both streams and returns (events, lost, extra, corrupted).

    One dropped byte shifts everything after it, so a plain position-by-position
    compare would call the rest of the stream wrong. On a mismatch this tries, in
    order of size, a corrupted byte, then lost bytes, then extra bytes, and keeps
    the first repair after which the next LOOKAHEAD bytes agree again.
    """
    def agrees(i, j):
        n = min(LOOKAHEAD, len(sent) - i, len(received) - j)
        return n <= 0 or sent[i:i + n] == received[j:j + n]

    i = j = 0
    lost = extra = corrupted = 0
    events = []
    while i < len(sent) and j < len(received):
        if sent[i] == received[j]:
            i += 1
            j += 1
            continue
        repairs = [("corrupted", 1, 1)]
        for k in range(1, MAX_SKIP + 1):
            repairs += [("lost", k, 0), ("extra", 0, k)]
        for kind, di, dj in repairs:
            if agrees(i + di, j + dj):
                break
        else:  # nothing resynchronises: count one corrupted byte and move on
            kind, di, dj = "corrupted", 1, 1
        if kind == "corrupted":
            corrupted += 1
            events.append(f"  index {i}: sent {sent[i]:02x}, got {received[j]:02x}")
        elif kind == "lost":
            lost += di
            events.append(f"  index {i}: lost {di} byte(s) {sent[i:i + di].hex()}")
        else:
            extra += dj
            events.append(f"  index {i}: {dj} extra byte(s) {received[j:j + dj].hex()}")
        i += di
        j += dj
    if i < len(sent):
        lost += len(sent) - i
        events.append(f"  index {i}: lost the last {len(sent) - i} byte(s)")
    if j < len(received):
        extra += len(received) - j
        events.append(f"  after index {len(sent)}: {len(received) - j} extra byte(s)")
    return events, lost, extra, corrupted


def describeMismatch(sent, received):
    """Human-readable summary of how `received` differs from `sent`."""
    events, lost, extra, corrupted = alignStreams(sent, received)
    lines = [f"sent {len(sent)} byte(s), received {len(received)}",
             f"{lost} lost, {extra} extra, {corrupted} corrupted"]
    lines.extend(events[:8])
    if len(events) > 8:
        lines.append(f"  ... and {len(events) - 8} more difference(s)")
    return lines
