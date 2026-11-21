def run(sm, ticks, pin=0):
    """Step `ticks` times; return (pin trace, state trace)."""
    pins, states = [], []
    for _ in range(ticks):
        states.append(sm.step())
        pins.append((sm.pins >> pin) & 1)
    return pins, states

def uart_decode(tr, cpb=8, nbits=8):
    """Decode 8N1 frames. Strict: every bit must be constant for its full cpb ticks."""
    frames, i = [], 1
    while i <= len(tr) - (nbits + 2) * cpb:
        if tr[i - 1] == 1 and tr[i] == 0:                 # start-bit falling edge
            cells = [tr[i + k * cpb: i + (k + 1) * cpb] for k in range(nbits + 2)]
            if any(len(set(c)) != 1 for c in cells):
                raise AssertionError(f"bit not held for {cpb} ticks at t={i}")
            bits = [c[0] for c in cells]
            assert bits[0] == 0 and bits[-1] == 1, f"framing error at t={i}"
            frames.append((i, sum(b << k for k, b in enumerate(bits[1:-1]))))
            i += (nbits + 2) * cpb - 1                       # end of stop bit
        i += 1
    return frames
