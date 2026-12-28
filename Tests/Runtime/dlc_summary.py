# SPDX-License-Identifier: GPL-3.0-only
# Copyright (c) 2026 GeekerwanLab
# Additional permission under GPL-3.0 section 7: see legal/LICENSE-EXCEPTION.md.
"""Exercise the complete DLC footer through the same translation table as Text."""
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(root / 'Tools/Build'))
from locale_resources import compile_locale, make_interface

app = Path(sys.argv[1])
store = (app / 'BCDStore.swift').read_text()
dlc = (app / 'BCDGameDLC.swift').read_text()
source = 'import Foundation\n'
source += store[store.index('enum BCDInstallPlace:'):store.index('enum BCDGameState:')]
source += store[store.index('enum BCDFormat {'):store.index('    static func ago(')] + '}\n'
source += dlc[dlc.index('struct BCDDLCOfferItem:'):dlc.index('/// Where the lookup')]
source += r'''
func size(_ bytes: Int64) -> String {
    BCDFormat.bytes(bytes).replacingOccurrences(of: " ", with: "\u{00A0}")
}

let items = [BCDDLCOfferItem(id: 1, name: "A", bytes: 1 << 28),
             BCDDLCOfferItem(id: 2, name: "B", bytes: 0)]
for game: Int64 in [1 << 30, 0] {
    for count in (0...items.count).reversed() {
        let rows = Array(items.prefix(count))
        for mask in 0..<(1 << count) {
            var chooser = BCDDLCChooser(place: .device, offer: .init(items: rows), gameBytes: game)
            for (i, row) in rows.enumerated() where mask & (1 << i) == 0 { chooser.toggle(row.id) }
            let bytes: Int64 = mask & 1 == 0 ? 0 : 1 << 28
            let selected = "已选 \(mask.nonzeroBitCount)/\(count) 个 DLC" + (bytes > 0 ? " \(size(bytes))" : "")
            let expected: String
            if !DeckLanguage.isChinese {
                let countLabel = "\(mask.nonzeroBitCount) of \(count) DLC" + (bytes > 0 ? " \(size(bytes))" : "")
                if game == 0 { expected = "Download: " + countLabel }
                else if mask == 0 { expected = "Download: the game \(size(game)), no DLC" }
                else { expected = "Download: the game \(size(game)) + \(countLabel) =\u{00A0}\(size(game + bytes))" }
            } else if game == 0 { expected = "下载：" + selected }
            else if mask == 0 { expected = "下载游戏本体 \(size(game))，不含 DLC" }
            else { expected = "下载量为游戏本体 \(size(game)) + \(selected) =\u{00A0}\(size(game + bytes))" }
            let shown = ChineseInterface.display(chooser.summary)
            if shown != expected {
                print("DLC summary: expected \(expected), got \(shown)")
                exit(1)
            }
        }
    }
}
'''

with tempfile.TemporaryDirectory() as folder:
    main = Path(folder) / 'main.swift'
    main.write_text(source)
    bundle = Path(folder) / 'Summary.app'
    bundle.mkdir()
    (bundle / 'Info.plist').write_bytes(plistlib.dumps({
        'CFBundleExecutable': 'summary', 'CFBundleIdentifier': 'local.gladios.dlc-summary',
        'CFBundlePackageType': 'APPL', 'CFBundleDevelopmentRegion': 'zh-Hans'}))
    compile_locale(bundle, preview=True)
    binary = bundle / 'summary'
    interface = make_interface(Path(folder))
    subprocess.run(['xcrun', 'swiftc', '-j', '1', '-num-threads', '1', main, interface, root/'Core/DeckLanguage.swift', '-o', binary], check=True)
    for language in ('zh-Hans', 'en'):
        subprocess.run([binary, '-GLaDiOS.interfaceLanguage', language], check=True)
