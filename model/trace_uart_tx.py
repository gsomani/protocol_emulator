"""Tick-by-tick trace of uart_tx: FSM state, instruction, X, OSR count, delay, TX.

Examples:
  python trace_uart_tx.py                      # 100 ticks, sends 'A' at t=3
  python trace_uart_tx.py -n 300 -b 0x41 0x5A  # two bytes, back-to-back
  python trace_uart_tx.py -n 100 | grep out    # just the data-bit rows
  python trace_uart_tx.py -b Z                 # a character instead of a number
  python trace_uart_tx.py -n 300 -s "Hi"       # a string (up to 4 chars fit the FIFO)
"""
import argparse
from pio.programs import uart_tx_sm, UART_TX_SRC

ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
ap.add_argument("-n", "--ticks", type=int, default=100, help="number of ticks to simulate (default 100)")
ap.add_argument("-b", "--bytes", nargs="+", default=["0x41"],
                help="bytes to send: numbers (0x41, 65) or single characters (A) (default 0x41)")
ap.add_argument("-s", "--string", help="send a string instead, e.g. -s Hi (overrides -b)")
ap.add_argument("-t", "--at", type=int, default=3, help="tick at which the bytes are pushed (default 3)")
args = ap.parse_args()
def to_byte(tok):
    if len(tok) == 1 and not tok.isdigit():
        return ord(tok)                            # 'A' -> 0x41
    return int(tok, 0)                             # 0x41, 65, 0b1000001

data = [ord(c) for c in args.string] if args.string else [to_byte(b) for b in args.bytes]
print("# sending " + " ".join(f"0x{b:02X}({chr(b) if 32 <= b < 127 else '?'})" for b in data))

sm = uart_tx_sm()
print(f"{'t':>3} {'state':6} {'pc':>2} {'instruction':22} {'x':>2} {'osr#':>4} {'dly':>3} tx")
for t in range(args.ticks):
    if t == args.at:
        for b in data:
            if not sm.push_tx(b):
                print(f"# FIFO full, dropped 0x{b:02X}")
    pc = sm.pc                                     # instruction this tick works on
    state = sm.step()
    instr = UART_TX_SRC[pc] if state != "DELAY" else "  (holding)"
    print(f"{t:>3} {state:6} {pc:>2} {instr:22} {sm.x:>2} {sm.osr_count:>4} {sm.delay:>3}  {sm.pins & 1}")