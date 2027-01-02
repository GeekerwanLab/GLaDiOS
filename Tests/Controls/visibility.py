# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run the floating bar action against the restored inactivity timer on macOS."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]) / "app/Madeira"
bar = (Path(__file__).resolve().parents[2] / "App/Integration/DeckPlayLive.swift").read_text()
feel = (app / "BCDTouchFeelModel.swift").read_text()
options = (app / "BCDSessionFeel.swift").read_text()


def section(text, start, end):
    i = text.index(start)
    return text[i:text.index(end, i)]


# Include the actual choice validation, timer and hit-test flag. Fire timers
# directly so the test does not wait for a wall-clock deadline.
swift = section(options, "struct BCDFeelChoice:", "/// The colour the touch controls")
swift += feel[:feel.index("extension BCDTouchFeelModel {")].replace("import UIKit", "")
swift += """
@MainActor enum BCDTouchFeel { static var controlsHidden = false }
extension BCDTouchFeelModel {
    func expire() { timer?.fire() }
}
@MainActor final class Pad {
    var enabled = false
    var visible = true
    var changes = [Bool]()
    func setVisible(_ on: Bool) { visible = on; changes.append(on) }
}
@main enum Check {
    @MainActor static func main() {
        let feel = BCDTouchFeelModel.shared, model = Pad()
        let live = model, race = Pad()
        func drawn() -> Bool {
""" + section(bar, "        let visible = ", "        let obstacles = ") + """
            return visible
        }
        func tap() {
            feel.controlsTouched(fingers: 1)
            let action = {
""" + section(bar, "        }, toggleVisible: {", "        }, layouts: {").partition("\n")[2] + """
            }
            action()
            feel.controlsTouched(fingers: 0)
        }
        feel.configure(seconds: 3)
        feel.expire()
        precondition(!drawn() && BCDTouchFeel.controlsHidden && model.visible)
        tap()
        precondition(drawn() && !BCDTouchFeel.controlsHidden && model.changes.isEmpty)
        // A real hide is still possible. The timer can also expire while off.
        tap()
        precondition(!drawn() && model.changes == [false])
        feel.expire()
        precondition(BCDTouchFeel.controlsHidden)
        tap()
        precondition(drawn() && !BCDTouchFeel.controlsHidden && model.changes == [false, true])
        feel.expire()
        precondition(!drawn())
        feel.gameTouched()
        precondition(drawn())
        feel.setSuspended(true)
        feel.expire()
        precondition(drawn())
        feel.setSuspended(false)
        feel.configure(seconds: 0)
        tap()
        tap()
        feel.expire()
        precondition(drawn() && model.changes == [false, true, false, true])
        // Easy mode can run for minutes without a finger touching the screen.
        // Its first tap on the bar must still stop the pedals immediately.
        race.enabled = true
        feel.configure(seconds: 3)
        feel.expire()
        precondition(BCDTouchFeel.controlsHidden && drawn())
        tap()
        precondition(!model.visible && !drawn())
        tap()
        precondition(model.visible && drawn())
        race.enabled = false
        precondition(!drawn())
        tap()
        precondition(drawn() && model.visible)
        print("PASS one-tap pad wake, hit testing, manual switch, suspended and disabled timers")
    }
}
"""
with tempfile.TemporaryDirectory() as temp:
    path = Path(temp) / "Visibility.swift"
    path.write_text(swift)
    binary = Path(temp) / "check"
    subprocess.run(["xcrun", "swiftc", "-O", "-parse-as-library", path, "-o", binary], check=True)
    subprocess.run([binary], check=True, timeout=15)
