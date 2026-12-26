#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Test presentation and unchanged storage values on fixtures. No simulator required."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app",type=Path,help="Assembled app/Madeira directory")
    b=parser.parse_args().app.resolve()
    with tempfile.TemporaryDirectory() as folder:
        root=Path(folder)
        # The production type continues into the download model. Only include
        # the pure Foundation routines up to the first dependency on that model.
        source=(b/"BCDStore.swift").read_text()
        start=source.index("enum BCDFormat {")
        end=source.index("    static func eta(",start)
        part=root/"Format.swift"
        part.write_text("import Foundation\n"+source[start:end]+"\n}\n")
        hub=(b/"BCDControllerHub.swift").read_text()
        start=hub.index("enum BCDPadControl: ")
        end=hub.index("// MARK: - Input from GameController",start)
        controls=root/"Controls.swift"
        controls.write_text("import Foundation\n"+hub[start:end])
        binary=root/"Check"
        subprocess.run(["xcrun","swiftc","-swift-version","5","-parse-as-library",
            *(b/("BCD"+file+".swift") for file in ("ReadinessCore","GraphicsScan","ThemeCore","BackgroundCPU","PadAuto")),
            part,controls,ROOT/"Tests/Runtime/DisplayChecks.swift","-o",binary],check=True)
        for zone in ("Asia/Shanghai","America/Los_Angeles","Pacific/Auckland"):
            subprocess.run([binary,b/"BCDThemes.json"],env=dict(os.environ,TZ=zone),check=True)

if __name__=="__main__":main()
