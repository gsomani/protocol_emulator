#!/usr/bin/env python3
"""Writes `source_files` of info.yaml: the ASIC design's SystemVerilog, as paths under src/, in the order given.

  AsicSources.py <srcDir> <info.yaml> <.sv file>...

The Tiny Tapeout flow reads only the files that `source_files` lists, relative to src/, so every file must be under srcDir.
The order matters to the tools that read them: the top level first (tt-support-tools reads the ports from the first file
alone) and a package before the files that import it (LibreLane's linter, Verilator); yosys-slang does not mind the order.
"""

import re
import sys
from pathlib import Path


def main(argv):
    srcDir, infoYaml, sources = Path(argv[1]).resolve(), Path(argv[2]), [Path(p) for p in argv[3:]]
    names = []
    for source in sources:
        try:
            names.append(source.resolve().relative_to(srcDir).as_posix())
        except ValueError:
            sys.exit(f"{source}: not under {argv[1]}/ (the Tiny Tapeout flow reads only src/)")
    block = "  source_files:\n" + "".join(f'    - "{n}"\n' for n in names)
    info = infoYaml.read_text()
    info, count = re.subn(r"  source_files:\n(?:    - .*\n)+", block, info)
    if count != 1:
        sys.exit("info.yaml: no source_files block found")
    infoYaml.write_text(info)
    print(f"info.yaml: {len(names)} source files, {names[0]} first")


if __name__ == "__main__":
    main(sys.argv)
