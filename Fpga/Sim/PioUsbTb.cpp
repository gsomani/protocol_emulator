// USB low-speed host through PioLoadCore at real timing (27 MHz clock, 115200 baud serial link, 1.5 Mbps bus): the UsbHost
// program and the frames of Tools/PioUsb.py (Build/Frames/UsbHostLoad.hex and the script Usb_<n>.hex, Usb_rx.txt, Usb_exp.txt)
// go in bit by bit on uartRx; the RX words come out of uartTx. D+ is pad 1 and D- pad 2, on a bus (PioLoadCoreDut, UsbBench.h) with the host's
// pull-downs, the device's pull-up and a C++ device (UsbDeviceModel.h) that decodes the host's packets and answers them.
// The script is a whole enumeration (PioUsb.py UsbHost.enumerate): a bus reset (12 ms of SE0 by starving the sender),
// GET_DESCRIPTOR for the first 8 bytes of the device descriptor at address 0, SET_ADDRESS 5, the device descriptor and the
// configuration descriptor at address 5, SET_CONFIGURATION 1 and three polls of the interrupt endpoint, every packet with its
// SYNC, NRZI, bit stuffing, CRC5 or CRC16 and EOP.
// The testbench checks (runEnumeration, UsbEnumeration.h):
//   * every RX word the engine returns is the word the Python model predicted (Usb_exp.txt): the device's answers, SYNC to
//     EOP and the idle J behind it, so the host's samples, the device's symbols and both codecs agree bit for bit;
//   * the device ended up as the script says: reset once, address 5, configuration 1, three reports acknowledged, no packet
//     it could not decode, and the host and the device never drove the bus at the same time;
//   * the bus is idle J before the load and after the last transaction, and nothing stray came back.
//
// C++ testbench for Verilator (top level PioLoadCoreDut).
#include "UsbEnumeration.h"
#include "VPioLoadCoreDut.h"

int main(int argc, char **argv) {
    UsbEnumerationBench<VPioLoadCoreDut> t(argc, argv);
    runEnumeration(t, "Usb", {{"UsbHostLoad", "load"}}, 1);
    return t.finish("PASS: PioUsb testbench");
}
