#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Test presentation and unchanged storage values on fixtures. No simulator required."""
import argparse
import os
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/"Tools/Build"))
from locale_resources import compile_locale, make_interface

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app",type=Path,help="Assembled app/Madeira directory")
    b=parser.parse_args().app.resolve()
    # The preview drops this desktop row separately. Check the assembled
    # live source too, in case a later overlay removes the guard.
    live = (b / "BCDGamePageLive.swift").read_text()
    start = live.index('BCDGameSetting(id: "orientation"')
    end = live.index('return BCDGameSettingGroup(id: "display"', start)
    if 'if entry.desktop != true { settings.removeAll { $0.id == "orientation" } }' not in live[start:end]:
        raise AssertionError("The desktop orientation control must not appear in Game Options")
    with tempfile.TemporaryDirectory() as folder:
        root=Path(folder)
        # The production type continues into the download model. Only include
        # the pure Foundation routines up to the first dependency on that model.
        source=(b/"BCDStore.swift").read_text()
        start=source.index("enum BCDFormat {")
        end=source.index("    static func eta(",start)
        part=root/"Format.swift"
        part.write_text("import Foundation\n"+source[start:end]+"\n}\n")
        page=(b/"BCDGamePage.swift").read_text()
        start=page.index("struct BCDGameQuestion: ")
        question=root/"Question.swift"
        question.write_text("import Foundation\n"+page[start:page.index("\n}",start)+2])
        hub=(b/"BCDControllerHub.swift").read_text()
        start=hub.index("enum BCDPadControl: ")
        end=hub.index("// MARK: - Input from GameController",start)
        controls=root/"Controls.swift"
        controls.write_text("import Foundation\n"+hub[start:end])
        # Run the assembled exit messages through the same table as the app.
        library=(b/"Library.swift").read_text()
        start=library.index("enum ExitWords {")
        words=root/"ExitWords.swift"
        words.write_text("import Foundation\n"+library[start:library.index("\n}",start)+2])
        (root/"Info.plist").write_bytes(plistlib.dumps({}))
        compile_locale(root,preview=True)
        dock=(b/"BCDDock.swift").read_text()
        start=dock.index("struct BCDDockComponents: Equatable {")
        clients=root/"Clients.swift"
        clients.write_text("import Foundation\n"+dock[start:dock.index("\n}",start)+2])
        session=(b/"BCDSessionCore.swift").read_text()
        start=session.index("struct BCDCrashOffer: Equatable {")
        end=session.index("    static let shortStart =", start)
        prefix=(b/"BCDGameSetup/BCDPrefixToolsLive.swift").read_text()
        i=prefix.index("static func plural(_ n: Int, _ word: String)")
        formats=root/"Counts.swift"
        formats.write_text("import Foundation\n"+session[start:session.index("\n",end)]+"\n}\n"
                           +"enum PrefixCounts {\n"+prefix[i:prefix.index("\n    }",i)+6]+"\n}\n")
        binary=root/"Check"
        subprocess.run(["xcrun","swiftc","-swift-version","5","-parse-as-library",ROOT/"Core/DeckLanguage.swift",
            ROOT/"Core/DeckPalette.swift",
            *(b/("BCD"+file+".swift") for file in ("ReadinessCore","GraphicsScan","ThemeCore","Theme","BackgroundCPU","PadAuto","Orientation","HUDCore")),
            b/"BCDWorkshop.swift",question,part,controls,words,clients,formats,make_interface(root),
            ROOT/"Tests/Runtime/DisplayChecks.swift","-o",binary],check=True)
        for zone in ("Asia/Shanghai","America/Los_Angeles","Pacific/Auckland"):
            for lang in ("en", "zh-Hans"):
                subprocess.run([binary,b/"BCDThemes.json","-GLaDiOS.interfaceLanguage",lang],env=dict(os.environ,TZ=zone),check=True)

if __name__=="__main__":main()
