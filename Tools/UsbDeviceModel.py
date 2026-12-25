#!/usr/bin/env python3
"""A low-speed USB device and the bus between it and the FPGA's UsbHost program, as Python models.

UsbDevice is the reference for the behaviour of every device in this project: the simulation testbench's C++ device
(Fpga/Sim/UsbDeviceModel.h) and the Pico's emulation (Pico/src/UsbDeviceCore.rs) must answer the same packets the
same way, and the testbench checks that by comparing the RX words the engine returns with the ones this model gives.

The device is a vendor-specific one with an 8-byte control endpoint and one interrupt IN endpoint (1):
  * control requests: GET_DESCRIPTOR (device, configuration), SET_ADDRESS, SET_CONFIGURATION, GET_CONFIGURATION;
    anything else is answered with STALL in the data and status stage;
  * endpoint 1 (after SET_CONFIGURATION 1): every IN is answered with an 8-byte report, counter, its complement,
    55 AA and four zeros, and the counter and the data toggle advance when the host acknowledges it.
It does not time out between a token and the packet that follows, and takes the host's ACK whenever it comes: the
host is a laptop behind a 115200-baud link (see PioUsb.py).
"""

from PioUsb import (
    PID_ACK, PID_DATA0, PID_DATA1, PID_IN, PID_NAK, PID_OUT, PID_SETUP, PID_SOF, PID_STALL, TIMEOUT_WORD,
    UsbError, J, K, SE0, dataBytes, dataPacket, decode, encode, handshake, symbolsToWords,
    tokenFields, wordsToSymbols,
)

DEVICE_DESCRIPTOR = bytes([18, 1, 0x10, 0x01, 0xFF, 0, 0, 8, 0x09, 0x12, 0x01, 0x00, 0x00, 0x01, 0, 0, 0, 1])
CONFIG_DESCRIPTOR = bytes([9, 2, 25, 0, 1, 1, 0, 0x80, 50,          # configuration, 25 bytes in all, 100 mA
                           9, 4, 0, 0, 1, 0xFF, 0, 0, 0,            # interface 0, one endpoint, vendor specific
                           7, 5, 0x81, 3, 8, 0, 10])                # endpoint 1 IN, interrupt, 8 bytes, every 10 ms
CHUNK = 8                                                           # the control endpoint's packet size


def report(counter):
    return bytes([counter & 0xFF, ~counter & 0xFF, 0x55, 0xAA, 0, 0, 0, 0])


class UsbDevice:
    def __init__(self):
        self.counter = 0
        self.reset()

    def reset(self):
        self.address, self.config = 0, 0
        self.pending, self.ctrl, self.awaitAck, self.toggle = None, None, None, 0

    def handle(self, packet):
        """The answer to a packet from the host: a Packet, or None when the device stays silent."""
        pid = packet.pid
        if pid in (PID_SETUP, PID_OUT, PID_IN, PID_SOF):
            try:
                address, endpoint = tokenFields(packet)
            except UsbError:
                self.pending = None
                return None
            if pid == PID_SOF:
                return None
            if address != self.address:
                self.pending = None
                return None
            if pid == PID_IN:
                self.pending = None
                return self.onIn(endpoint)
            self.pending = (pid, endpoint)
            return None
        if pid in (PID_DATA0, PID_DATA1):
            pending, self.pending = self.pending, None
            try:
                data = dataBytes(packet)
            except UsbError:
                return None
            if pending is None:
                return None
            return self.onSetup(data) if pending[0] == PID_SETUP else self.onOut(pending[1], data)
        if pid == PID_ACK:
            self.onAck()
        return None

    def onSetup(self, data):
        if len(data) != 8:
            return None
        requestType, request = data[0], data[1]
        value, length = int.from_bytes(data[2:4], "little"), int.from_bytes(data[6:8], "little")
        ctrl = {"stage": "stall", "data": b"", "offset": 0, "toggle": 1}
        if (requestType, request) == (0x80, 6):
            kind, index = value >> 8, value & 0xFF
            source = {1: DEVICE_DESCRIPTOR, 2: CONFIG_DESCRIPTOR}.get(kind) if index == 0 else None
            if source is not None:
                ctrl.update(stage="dataIn", data=source[:length])
        elif (requestType, request) == (0x80, 8):
            ctrl.update(stage="dataIn", data=bytes([self.config])[:length])
        elif (requestType, request) == (0x00, 5):
            ctrl.update(stage="statusIn", newAddress=value & 0x7F)
        elif (requestType, request) == (0x00, 9):
            ctrl.update(stage="statusIn", newConfig=value & 0xFF)
        self.ctrl = ctrl
        return handshake(PID_ACK)

    def onIn(self, endpoint):
        if endpoint == 0:
            ctrl = self.ctrl
            if ctrl is None:
                return handshake(PID_NAK)
            if ctrl["stage"] == "dataIn":
                chunk = ctrl["data"][ctrl["offset"]:ctrl["offset"] + CHUNK]
                self.awaitAck = ("ctrl", len(chunk))
                return dataPacket(PID_DATA1 if ctrl["toggle"] else PID_DATA0, chunk)
            if ctrl["stage"] == "statusIn":
                self.awaitAck = ("status",)
                return dataPacket(PID_DATA1, b"")
            if ctrl["stage"] == "stall":
                return handshake(PID_STALL)
            return handshake(PID_NAK)
        if endpoint == 1 and self.config == 1:
            self.awaitAck = ("report",)
            return dataPacket(PID_DATA1 if self.toggle else PID_DATA0, report(self.counter))
        return handshake(PID_STALL)

    def onOut(self, endpoint, data):
        ctrl = self.ctrl
        if endpoint == 0 and ctrl is not None and ctrl["stage"] in ("statusOut", "dataIn") and not data:
            self.ctrl = None
            return handshake(PID_ACK)
        return handshake(PID_STALL if endpoint == 0 and ctrl is not None and ctrl["stage"] == "stall" else PID_NAK)

    def onAck(self):
        awaited, self.awaitAck = self.awaitAck, None
        if awaited is None:
            return
        if awaited[0] == "ctrl":
            ctrl = self.ctrl
            ctrl["offset"] += awaited[1]
            ctrl["toggle"] ^= 1
            if awaited[1] < CHUNK or ctrl["offset"] >= len(ctrl["data"]):
                ctrl["stage"] = "statusOut"
        elif awaited[0] == "status":
            ctrl = self.ctrl
            if "newAddress" in ctrl:
                self.address = ctrl["newAddress"]
            if "newConfig" in ctrl:
                self.config = ctrl["newConfig"]
                self.toggle = 0                      # the endpoint starts again at DATA0
            self.ctrl = None
        else:
            self.toggle ^= 1
            self.counter += 1


def answerWords(answer, rxWords):
    """The RX words a receiver pushes for the device's answer: its symbols in rxWords words, idle J after the packet, or the one
    all-ones word of the time-out when the device stayed silent (answer None)."""
    if answer is None:
        return [TIMEOUT_WORD]
    received = symbolsToWords(encode(answer))[:rxWords]
    return received + [0xAAAAAAAA] * (rxWords - len(received))


class BusModel:
    """The FPGA's UsbHost program and the wire to a UsbDevice, as far as the words go: it takes the TX words the host sends
    (command words and their data words) and returns the RX words the program would push."""

    def __init__(self, device):
        self.device = device
        self.command, self.txWords = None, []

    def feed(self, words):
        produced = []
        for word in words:
            if self.command is None:
                self.command = (word & 15, (word >> 4) & 15)
                self.txWords = []
                if self.command[0] == 0:
                    produced += self.execute()
                continue
            self.txWords.append(word)
            if len(self.txWords) == self.command[0]:
                produced += self.execute()
        return produced

    def execute(self):
        (nTx, nRx), words = self.command, self.txWords
        self.command, self.txWords = None, []
        answer = None
        if nTx:
            symbols = wordsToSymbols(words)
            if symbols[:16].count(SE0) == 16 or symbols.count(SE0) > 16:      # a long SE0: the bus reset
                self.device.reset()
            else:
                position = 0
                while K in symbols[position:]:                                  # one packet after another (a token and its data)
                    first = symbols.index(K, position)                          # the idle J in front of SYNC is not part of it
                    end = next((i + 3 for i in range(first, len(symbols) - 2) if symbols[i:i + 3] == [SE0, SE0, J]), len(symbols))
                    try:
                        answer = self.device.handle(decode(symbols[first:end]))
                    except UsbError:
                        answer = None
                    position = end
        if not nRx:
            return []
        return answerWords(answer, nRx)
