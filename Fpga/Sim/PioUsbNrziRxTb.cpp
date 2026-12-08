// UsbHostNrziRx (USB low-speed host in ONE engine: NRZI coding, bit stuffing and the EOP in the program, and the receiver; 42 words, so it is
// loaded with relative jumps) through PioLoadCore at real timing (27 MHz clock, 115200 baud serial link, 1.5 Mbps bus). The program and the frames
// come from Tools/PioLoad.py and Tools/PioUsbNrzi.py (Build/Frames/UsbHostNrziRxLoad.hex and the script UsbNrziRx_<n>.hex, UsbNrziRx_rx.txt,
// UsbNrziRx_exp.txt): the host sends the bits of every packet as they are, one byte to a TX word, and the engine returns what it receives as raw
// symbols. D+ is pad 1 and D- pad 2, on a bus (PioLoadCoreDut, UsbBench.h) with the host's pull-downs, the device's pull-up and a C++ device (UsbDeviceModel.h)
// that decodes the host's packets and answers them.
// The script is a whole enumeration (PioUsbNrzi.py NrziUsbHost.enumerate, the host of PioUsb.py on this program): GET_DESCRIPTOR for the first
// 8 bytes of the device descriptor at address 0, SET_ADDRESS 5, the device descriptor and the configuration descriptor at address 5,
// SET_CONFIGURATION 1 and three polls of the interrupt endpoint. There is no bus reset in this program: the device starts in its reset state.
// The testbench checks (runEnumeration, UsbEnumeration.h):
//   * every RX word the engine returns is the word the Python model predicted (UsbNrziRx_exp.txt): the device's answers, SYNC to EOP and the
//     idle J behind it, so the packets the program made (NRZI, stuffing, EOP) were understood by the C++ device, which checks SYNC, the bit
//     stuffing, the PID, CRC5 and CRC16, and the host's samples and the device's symbols agree bit for bit;
//   * the device ended up as the script says: address 5, configuration 1, three reports acknowledged, no packet it could not decode, and the
//     host and the device never drove the bus at the same time;
//   * the bus is idle J before the load and after the last transaction, and nothing stray came back.
//
// C++ testbench for Verilator (top level PioLoadCoreDut).
#include "UsbEnumeration.h"
#include "VPioLoadCoreDut.h"

int main(int argc, char **argv) {
    UsbEnumerationBench<VPioLoadCoreDut> t(argc, argv);
    runEnumeration(t, "UsbNrziRx", {{"UsbHostNrziRxLoad", "load"}}, 0);
    return t.finish("PASS: PioUsbNrziRx testbench");
}
