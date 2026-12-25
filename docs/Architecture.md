# Architecture review

A short review of the chip `tt_um_pioEmulator` (`src/PioAsicTop.sv`) for the competition write-up (`docs/Writeup.md`).
The diagrams are Mermaid: GitHub draws them from this file. Module names are the ones in `src/`.

> **Updated 2026-12-21 (the design is frozen).** The submission is `cmos5l` with the 10BASE-T PHY and the 60 MHz clock in (merged 2026-12-18).
> The tag `cmos5lFallback` is the chip before them: one 30 MHz clock and no Ethernet.

## 1. The chip from outside

```mermaid
flowchart LR
    host["Host<br/>(laptop, USB-serial)"] -- "UART 3 Mbaud 8N1<br/>programs + data" --> rx["ui[0] RX"]
    tx["uo[0] TX"] -- "acks + data" --> host
    subgraph chip["tt_um_pioEmulator"]
        core["Two PIO engines<br/>+ host link"]
    end
    rx --> core
    core --> tx
    core <-- "uio[7:0]<br/>PIO pins 0-7" --> dev["Device under test<br/>(UART, SPI, I2C, PS/2,<br/>SWD, JTAG, USB LS)"]
    core -- "uo[1..4]<br/>running, rejected,<br/>framing error, activity" --> led["LEDs"]
    phy["TD+/TD- uo[6:5]<br/>RD+/RD- ui[2:1]<br/>enable ui[7]"] -- "MII (internal)" --- core
    phy --- mag["magnetics, line driver,<br/>receive bias (off chip)"]
```

The chip has one control path (the UART) and eight general pins. Nothing about a protocol is fixed in the silicon:
the host sends a program and its settings, then data, and reads the answers back on the same wire.

## 2. Top level: clocks and the blocks around the core

```mermaid
flowchart TB
    subgraph clk60["chip clock clk (60 MHz)"]
        rsync["reset synchroniser<br/>(2 flops)"]
        ch["ClockHalf<br/>toggle flop + reset delay"]
        eth["PioAsicEthernet<br/>EthernetTX, EthernetRX,<br/>PairInput, NLPGen, TXDriver"]
    end
    subgraph clk30["clkHalf (30 MHz)"]
        core["PioLoadCore<br/>(sections 3 and 4)"]
        pads["PioAsicPads<br/>pads released while no program runs"]
        led["status flops + PulseStretch<br/>(LEDs)"]
    end
    rsync --> ch
    ch -- "clkHalf, rstHalfN" --> core
    core <-- "pins 0-31<br/>(8-20: MII)" --> pads
    pads -- "pins 0-7" --> uio["uio[7:0]"]
    pads -- "pins 8-31" --> eth
    eth -- "MII: TXD, TX_EN (core domain flops)<br/>TX_CLK, RXD, RX_DV, RX_CLK, CRS" --> pads
    core --> led
```

- **Two clock domains, one crossing.** The PHY needs six clocks a bit, so it runs on the full clock. The core's longest
  path is about 30 ns, so it runs on half of it. The only crossing is the MII on engine pins 8 to 20; the engines read
  the PHY's signals through their own two-flop input synchronisers, and TXD and TX_EN leave from flops in the core domain.
- **Reset.** `rst_n` is synchronised, then the core's reset is released six chip clocks later so it sees clock edges
  while still in reset. `ui[7]` holds the PHY in reset when low, which also keeps unloaded memory's X out of the core in
  the gate-level run.

## 3. The core: the host link and two engine slices

```mermaid
flowchart LR
    rxPin["ui[0]"] --> urx["HostUartRx"]
    urx -- "bytes" --> fp["FrameParser<br/>checksum, 10 ms timeout"]
    fp -- "frames" --> s0["PioSlice 0"]
    fp -- "frames" --> s1["PioSlice 1"]
    s0 -- "ack, data" --> resp["HostResponder"]
    s1 -- "ack, data" --> resp
    fp -- "status" --> resp
    resp --> utx["HostUartTx"] --> txPin["uo[0]"]
    s0 <-- "shared IRQ flags (8)" --> s1
    fp -- "host IRQ set (type-03 frame)" --> s0
    fp -- "host IRQ set (type-03 frame)" --> s1
    s0 --> p0["pins, engine 0"]
    s1 --> p1["pins, engine 1"]
```

- **The link is plain RTL, not a PIO program.** It must work before any program exists, because it loads the first one.
- **Frames are accepted whole or refused whole,** and every frame is acknowledged, so the host never has to guess how
  much was taken. A load frame stops its engine, and the engine restarts only on a good checksum.
- **Two slices, shared IRQ flags.** As in a real PIO block, one engine can signal the other: USB host uses both, and
  Ethernet uses one as the transmit MAC and one as the receive MAC.

## 4. One slice: what a protocol is made of

```mermaid
flowchart TB
    frame["frames from FrameParser"] --> ld["ProgramLoader"]
    frame --> dp["DataPush<br/>(whole frame or none)"]
    ld -- "program words" --> pm[("program memory<br/>64 x 16, SRAM macro")]
    ld -- "43 configuration bytes" --> cfg["PioConfigRegs<br/>pins, shift, divider, wrap, side-set"]
    dp -- "words" --> txf[("TX FIFO<br/>64 words, dual-port SRAM macro")]
    subgraph eng["PioEngine (one instruction per tick)"]
        div["PioClockDivider<br/>16.8 fractional"]
        ex["PioExecute<br/>9 instructions,<br/>side-set, delay, wrap"]
        sh["shift registers<br/>OSR, ISR, autopush, autopull"]
        pu["PioPinUpdate"]
        isync["PioInputSync<br/>2 flops"]
        rxf[("RX FIFO<br/>16 words, flops")]
    end
    pm -- "instr" --> ex
    cfg --> ex
    div --> ex
    txf --> sh
    ex <--> sh
    sh --> rxf
    ex --> pu
    pu -- "pin levels + directions" --> pins["pads"]
    pins2["pads"] --> isync --> ex
    rxf --> out["to HostResponder"]
```

One instruction completes per tick with no pipeline, although the chip's memories are read on a clock edge: the engine
asks the program memory for the next instruction a clock early, and each FIFO reads ahead, so that its oldest word is
there when the engine takes it. A
stalled instruction changes nothing and is retried, as on silicon. The same engine runs an unmodified Pico program, so
the Pico is the reference for every protocol.

## 5. The 10BASE-T path

```mermaid
flowchart LR
    subgraph core["core, 30 MHz"]
        m0["engine 0<br/>EthMacTX.pio"]
        m1["engine 1<br/>EthMacRXFcs.pio<br/>FIFOs joined"]
    end
    subgraph phy["PHY, 60 MHz"]
        etx["EthernetTX<br/>Manchester, link pulses"]
        drv["TXDriver"]
        pin["PairInput<br/>squelch, sync"]
        erx["EthernetRX<br/>clock recovery, MII align"]
    end
    m0 -- "TXD[3:0], TX_EN<br/>(flops, core domain)" --> etx
    etx -- "TX_CLK" --> m0
    etx --> drv --> td["TD+ / TD-"]
    rd["RD+ / RD-"] --> pin --> erx
    erx -- "RXD[3:0], RX_DV, RX_CLK, CRS" --> m1
```

The MACs are PIO programs on the MII, as on a real MAC/PHY pair, and run at `clkDiv 1` following TX_CLK and RX_CLK, so
the engine clock speed does not matter to them. The PHY is eight small modules measured against recordings of a real
PHY's line. Only the line driver, magnetics and receive bias are outside the chip.

## 6. Where the memory is (physical view)

```
       ┌──────────────────────────────────────────────────────────────┐
       │ pins (top edge)                       [ program memory 1 ]   │
       │            standard cells: engines, host link, RX FIFOs      │
       │ [ TX FIFO 0 ]  [ program memory 0 ]  [ TX FIFO 1 ]           │
       └──────────────────────────────────────────────────────────────┘
```

Four SRAM macros: two program memories and two dual-port TX FIFOs. The RX FIFOs are flops. The macros sit in one row
along the bottom and one at the top so every full-height power stripe crosses macros of one type only (details and the
flow additions that make this work: `Asic/README.md`).

## 7. Review

**What the architecture gets right**
- *Flexibility is the architecture, not a feature.* A new protocol is a `.pio` file, not hardware. USB host, JTAG, SWD,
  PS/2 and the CRC offload all arrived after the loader was frozen.
- *An independent reference.* The same machine code runs on a Pico 2, so a disagreement is a bug in our engine.
- *One source for the FPGA and the chip,* so what was tested on the board is what is synthesised.
- *A small trusted core.* Whole-frame accept, checksums, and a timeout mean a bad load cannot leave a half-written
  program running.

**Trade-offs, stated plainly**

| Choice | Price |
|---|---|
| One instruction per tick, no pipeline | Decoding, executing and asking for the next instruction share one clock: the longest path is about 30 ns at the slow corner, which caps the core at about 33 MHz (`33b45cb`) |
| Host link in RTL, not PIO | A second UART implementation sits next to the PIO one |
| RX FIFOs in flops, 16 words | An engine that receives much joins its FIFOs (`joinRx`, the RP2040's FJOIN_RX): the TX FIFO's 64-word macro becomes its RX FIFO and it can take no data from the host. The Ethernet receiver does, so it keeps the first 252 bytes of a frame; the multiplexers cost about 1,360 µm² (0.4 %) |
| Two clock domains for Ethernet | A 60 MHz clock input; hold repair on the crossing; the core's margin at the slow corner is 11.7 % (`clkHalf` 33.5 MHz against 30, `33b45cb`) |
| Bit-level protocols in PIO | High-rate ones (10 Mb/s Manchester) need a hardware PHY next to the engines |
| No analog cells in a digital flow | Line driver, magnetics and receive bias stay off chip |

**Open items:** the 60 MHz clock source and
its tolerance on the demo board (802.3 allows ±100 ppm); what a floating `ui[7]` reads on the board; the pads' input
threshold, which sets the receive bias. Done since the first draft: timing in the three corners after routing (no setup or
hold violations), a gate-level run of a protocol (a 10BASE-T frame through the PHY and back, one of the four
gate-level tests), and the received frame size: 252 bytes kept and the FCS checked on chip, with engine 1's FIFOs joined
(2026-12-20, T19 on the FPGA: 100 of 100 frames of 26 to 244 bytes, bad FCS detected).
