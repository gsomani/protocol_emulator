import random
import pytest
from pio.decode import decode
from pio.programs import uart_tx_sm, CYCLES_PER_BIT as CPB
from pio.uart import run, uart_decode

FRAME = 10 * CPB

@pytest.mark.parametrize("word, expect", [
    (0x9FA0, ("PUSHPULL", 1, 7, 0b101, 0)),
    (0xF727, ("SET", 0, 7, 0b001, 7)),
    (0x6001, ("OUT", None, 0, 0b000, 1)),
    (0x0642, ("JMP", None, 6, 0b010, 2)),
])
def test_decode_uart_tx(word, expect):
    i = decode(word)
    assert (i.op, i.side, i.delay, i.f3, i.f5) == expect

def test_idle_stalls_high():
    sm = uart_tx_sm()
    pins, states = run(sm, 50)
    assert all(pins) and sm.pc == 0
    assert set(states) == {"STALL"}

@pytest.mark.parametrize("byte", range(256))
def test_every_byte(byte):
    sm = uart_tx_sm()
    sm.push_tx(byte)
    pins, _ = run(sm, 2 * FRAME)
    assert [b for _, b in uart_decode([1] + pins)] == [byte]

def test_back_to_back_no_gap():
    rng = random.Random(1)
    data = [rng.randrange(256) for _ in range(4)]
    sm = uart_tx_sm()
    for b in data:
        assert sm.push_tx(b)
    pins, _ = run(sm, 6 * FRAME)
    frames = uart_decode([1] + pins)
    assert [b for _, b in frames] == data
    starts = [t for t, _ in frames]
    assert all(b - a == FRAME for a, b in zip(starts, starts[1:]))   # 80 ticks/byte

def test_fifo_full():
    sm = uart_tx_sm()
    assert all(sm.push_tx(i) for i in range(4))
    assert not sm.push_tx(4)

def test_tx_pin_mapping():
    sm = uart_tx_sm(tx_pin=5)
    sm.push_tx(0xA5)
    pins, _ = run(sm, 2 * FRAME, pin=5)
    assert [b for _, b in uart_decode([1] + pins)] == [0xA5]
    assert sm.pins & ~(1 << 5) == 0                                 # no other pin touched
