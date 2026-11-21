from pio.sm import StateMachine, SMConfig

UART_TX = [0x9FA0, 0xF727, 0x6001, 0x0642]
cfg = SMConfig(wrap_bottom=0, wrap_top=3)          # .wrap_target 0, .wrap 3
sm = StateMachine(UART_TX, cfg)

trace = [sm.pins & 1]                              # TX before any tick
for t in range(20):  sm.step(); trace.append(sm.pins & 1)    # idle a bit
sm.push_tx(ord("A")); sm.push_tx(ord("Z"))         # 0x41, 0x5A back-to-back
for t in range(200): sm.step(); trace.append(sm.pins & 1)

print("".join("‾" if b else "_" for b in trace))

# minimal UART checker: find falling edge, sample mid-bit every 8 ticks
def uart_decode(tr, cpb=8):
    out, i = [], 1
    while i < len(tr) - 10 * cpb:
        if tr[i - 1] == 1 and tr[i] == 0:          # start bit edge
            mid = i + cpb // 2
            bits = [tr[mid + cpb * (k + 1)] for k in range(8)]
            stop = tr[mid + cpb * 9]
            out.append((sum(b << k for k, b in enumerate(bits)), stop))
            i = mid + cpb * 9
        i += 1
    return out
print([(chr(b), "stop ok" if s else "FRAMING ERR") for b, s in uart_decode(trace)])
