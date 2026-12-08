// UsbHostNrzi (engine 0, the transmitter: NRZI coding, bit stuffing and the EOP in the program) and UsbHostRx (engine 1, the receiver) on the two engines of
// PioLoadCore, at real timing (27 MHz clock, 115200 baud serial link, 1.5 Mbps bus). The two engines share the IRQ flags: the transmitter sets flag 0 when it has
// sent a packet that wants an answer and released the bus, and the receiver, waiting for it, listens and captures 8 words of raw symbols, with fixed settings (no
// command word, a fixed time-out). The programs and the frames come from Tools/PioLoad.py and Tools/PioUsbNrzi.py (Build/Frames/UsbHostRxLoad.hex and
// UsbHostNrziLoad.hex, the script UsbTwo_<n>.hex, UsbTwo_rx.txt, UsbTwo_exp.txt). D+ is pad 1 and D- pad 2, on a bus (PioLoadCoreDut, UsbBench.h) with the host's pull-downs, the
// device's pull-up and a C++ device (UsbDeviceModel.h) that decodes the host's packets and answers them.
// The script is a whole enumeration (PioUsbNrzi.py TwoEngineUsbHost.enumerate, the host of PioUsb.py on this pair): the bus reset, GET_DESCRIPTOR for the first 8 bytes of the
// device descriptor at address 0, SET_ADDRESS 5, the device descriptor and the configuration descriptor at address 5, SET_CONFIGURATION 1 and three polls of the
// interrupt endpoint, with the bus reset (a command word of its own, 12 ms of SE0) in front.
// The testbench checks (runEnumeration, UsbEnumeration.h):
//   * every RX word the receiver returns is the word the Python model predicted (UsbTwo_exp.txt): the device's answers, SYNC to EOP and the idle J behind
//     it, or the all-ones word of a time-out, so the packets the transmitter made (NRZI, stuffing, EOP) were understood by the C++ device, which checks SYNC, the bit
//     stuffing, the PID, CRC5 and CRC16, and the receiver woke up at the right moment every time;
//   * the device ended up as the script says: reset once, address 5, configuration 1, three reports acknowledged, no packet it could not decode, and the host and the device
//     never drove the bus at the same time;
//   * the bus is idle J before the load and after the last transaction, and nothing stray came back.
//
// C++ testbench for Verilator (top level PioLoadCoreDut).
#include "UsbEnumeration.h"
#include "VPioLoadCoreDut.h"

int main(int argc, char **argv) {
    UsbEnumerationBench<VPioLoadCoreDut> t(argc, argv);
    runEnumeration(t, "UsbTwo", {{"UsbHostRxLoad", "receiver load (engine 1)"}, {"UsbHostNrziLoad", "transmitter load (engine 0)"}}, 1);
    return t.finish("PASS: PioUsbTwo testbench");
}
