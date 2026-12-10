# Build and flash the PicoPio example binaries.
#
#   make build                    build the default binary (release)
#   make flash                    build if needed, reboot a running binary into BOOTSEL, flash with picotool
#   make build BIN=UartCompare    pick another binary
#   make build-all                build every binary
#   make clean
#
# Binaries: PicoUart, UartCompare, PioUartCustom, PioUartVsHwUart, PioUartPartner, UsbDevicePio, I2cSlaveRegisters, SpiSlaveCounter, Ps2Device, SwdCapture, JtagTapPio, SwdTargetPio

BIN     ?= PioUartCustom
TARGET  := thumbv8m.main-none-eabihf
ELF     := target/$(TARGET)/release/$(BIN)
PICOTOOL ?= picotool

.PHONY: build build-all flash clean help

help:
	@sed -n '2,9p' Makefile

build:
	cargo build --release --bin $(BIN)

build-all:
	cargo build --release --bins

# Depends on build, so a missing or stale ELF is rebuilt first (cargo does
# nothing if it is up to date). A Pico running one of these binaries is put into
# BOOTSEL from here: its USB serial port (vendor ID c0de, src/UsbLog.rs) is set to
# 1200 baud, which reboots it, and the load waits for the BOOTSEL device (2e8a:000f).
# Otherwise (a first flash, or a binary that hung) hold BOOTSEL while plugging in USB.
flash: build
	@for t in /sys/class/tty/ttyACM*; do \
	    if [ "$$(cat $$t/device/../idVendor 2>/dev/null)" = c0de ]; then \
	        echo "rebooting the Pico on /dev/$${t##*/} into BOOTSEL"; stty -F /dev/$${t##*/} 1200 2>/dev/null || true; \
	    fi; \
	done; \
	for i in $$(seq 1 50); do lsusb -d 2e8a:000f > /dev/null 2>&1 && break; sleep 0.1; done
	$(PICOTOOL) load -u -v -x -t elf $(ELF)

clean:
	cargo clean
