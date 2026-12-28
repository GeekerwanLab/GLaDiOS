#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Run the generated GOG driver's saved-plan logic against an offline queue."""
from pathlib import Path
import subprocess
import sys
import tempfile

app = Path(sys.argv[1]) / "app/Madeira"
driver = (app / "BCDGOG/BCDGOG.swift").read_text()


def method(signature):
    start = driver.index("    " + signature)
    end = driver.index("\n", start)
    if not driver[start:end].endswith("}"):
        end = driver.index("\n    }", end) + len("\n    }")
    return driver[start:end] + "\n"


# Keep the actual selection, persistence and generation-specific reuse rules together.
methods = "".join(method(prefix) for prefix in (
    "func kind(_ id:", "func plan(for key:", "private func pendingURL(",
    "private func pending(", "private func savePending(",
))
content = ["BCDContent" + part for part in ("Plan", "Codec", "Journal", "Fetch", "Engine", "Queue", "Secrets")]
gog = ["BCDGOGAuth", "BCDGOGCatalog", "BCDGOGContent", "BCDGOGContentV1", "BCDGOGInstall",
       "GOGInstallScript", "GOGSetup", "BCDGOGUpdate"]
with tempfile.TemporaryDirectory(prefix="gog-resume-") as tmp:
    tests, exe = Path(tmp) / "Driver.swift", Path(tmp) / "resume"
    fixture = Path(__file__).with_name("GOGResume.swift").read_text()
    tests.write_text(driver[:driver.index("\nimport ") + 1] + fixture + "\nextension Driver {\n" + methods + "}\n")
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", "-whole-module-optimization",
                    "-j1", "-num-threads", "1",
                    *(app / "BCDContent" / (name + ".swift") for name in content),
                    *(app / "BCDGOG" / (name + ".swift") for name in gog), tests, "-o", exe], check=True)
    subprocess.run([exe, tmp], check=True, timeout=30)
