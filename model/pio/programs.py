from .sm import StateMachine, SMConfig

UART_TX = [0x9FA0, 0xF727, 0x6001, 0x0642]   # pico-examples uart_tx, hand-assembled
CYCLES_PER_BIT = 8

def uart_tx_sm(tx_pin=0):
    """uart_tx with OUT and side-set on the same pin, wrap 0..3."""
    cfg = SMConfig(sideset_base=tx_pin, out_base=tx_pin, wrap_bottom=0, wrap_top=3)
    return StateMachine(UART_TX, cfg)
