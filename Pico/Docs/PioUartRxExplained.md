# The PIO UART receiver explained

This document walks through `src/PioPrograms/UartRx.pio` and
`src/CustomPioUartRx.rs`. The same program also runs on the FPGA
(`Fpga/Pio/PioEngine.sv`); see the documentation pages in `docs/Site/` at the repository root (`Engine.md`).

## The PIO program

```
start:
    wait 0 pin 0        ; line idles high; stall until the start bit pulls it low
    set x, 7 [10]       ; 8 data bits to read; 11 cycles puts us mid-bit 0
bitLoop:
    in pins, 1          ; sample one data bit into the ISR (shift right)
    jmp x-- bitLoop [6] ; 8 cycles per bit; loops 8 times (x = 7..0)
    jmp pin goodStop    ; stop bit must be high
    irq 4 rel           ; framing error or break: set a sticky flag...
    wait 1 pin 0        ; ...wait for the line to go idle...
    jmp start           ; ...and do not push the bad byte
goodStop:
    push                ; no delay: leaves slack in case the sender's clock is fast
```

Every bit lasts 8 PIO cycles, so the state machine clock is
`sysclk / (8 * baud)`.

## Timing

Let `t0` be the falling edge of the start bit (bit time = 8 cycles).

| Cycle after `t0` | Event |
|---|---|
| ~0 | `wait 0 pin 0` sees the line low |
| 1 to 11 | `set x, 7 [10]`: 1 cycle + 10 delay |
| 12 | first `in pins, 1`: **1.5 bit times** after the edge, the middle of data bit 0 |
| 12 + 8k | `in` for bit k (`in` 1 cycle + `jmp x-- ... [6]` 7 cycles = 8) |
| 76 | `jmp pin goodStop`: **9.5 bit times**, the middle of the stop bit |
| 77 | `push` (good stop) or the error path |

Sampling in the middle of each bit tolerates clock mismatch of several percent
between sender and receiver. There is no delay after `push`, so the next
`wait 0 pin 0` is already armed when the next start bit arrives even if the
sender is slightly fast.

## Shift direction and the FIFO word

UART sends the least significant bit first. The ISR shifts **right**, so each
new bit enters at bit 31 and earlier bits move down. After 8 bits the first bit
received (d0) is at bit 24 and the last (d7) at bit 31: the byte is in bits
**31:24** of the word pushed to the RX FIFO. `CustomPioUartRx::read()` returns
`word >> 24`.

`push` is explicit (autopush off), so the ISR is cleared on every push.

## Framing errors

If the stop bit is low, `jmp pin` falls through to `irq 4 rel`: PIO flag
`4 + state machine number` is set, the program waits for the line to return to
idle (`wait 1 pin 0`) and restarts without pushing. A break condition (line held
low) is handled the same way and does not produce a stream of zero bytes.

## The Rust side (`CustomPioUartRx.rs`)

* `pio_file!` assembles `UartRx.pio` at compile time; `load_program` places it in
  instruction memory.
* The RX pin gets a **pull-up**, so an unconnected line reads as idle.
* `set_in_pins` makes pin 0 of the `in`/`wait` instructions the RX pin, and
  `set_jmp_pin` makes it the pin tested by `jmp pin`.
* `shift_in.direction = Right`, `auto_fill = false`, `threshold = 32`.
* `fifo_join = RxOnly` gives an 8-deep RX FIFO.
* `clock_divider_x256 = sysclk * 256 / (8 * baud)` (16.8 fixed point).
* `read()` awaits the RX FIFO and returns the top byte.

## Testing

`src/bin/PioUartVsHwUart.rs` feeds `CustomPioUartTx` (GP2) into
the Pico's UART0 and checks the echo on `CustomPioUartRx` (GP3); two jumpers. The Verilog engine is tested against
this same program by `make sim` at the repository root.
