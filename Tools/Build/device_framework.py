"""Rebuild the GLaDiOS localization and launch framework for an arm64 device."""
from pathlib import Path
import subprocess
from locale_resources import make_interface

ROOT=Path(__file__).resolve().parents[2]


def compile_chinese(app,out,tag,mode='daily'):
 local=ROOT/'Runtime/Base/LocalChinese'
 units=[local/(k+'.swift') for k in ['LocalizedViews','ChineseInterface','LaunchCore','LaunchFiles','WukongCheck','EarlySpace','WukongMode']]
 units.extend((ROOT/'Core/DeckPoolLayout.swift', ROOT/'Runtime/Launch/DeckSpaceLease.swift'))
 # The local component is loaded before the main SwiftUI scene. Its startup
 # gate also runs on the first translated string, whichever comes first.
 units[1]=make_interface(out)
 units.append(ROOT/'Core/DeckLanguage.swift')
 source=(local/'Launcher.swift').read_text()
 # Preserve the existing game code-page support regardless of UI language.
 source=source.replace('Bundle.main.preferredLocalizations.first?.hasPrefix("zh-Hans") == true','DeckLanguage.isChinese')
 source=source.replace('chinese && available','available')
 source=source.replace('{ chinese ? zh : en }','{ DeckLanguage.isChinese ? zh : en }')
 # Only GLaDiOS has a matching pre-census handoff in StikJITHelper. The stock
 # framework's timer remains the compatibility path for standalone BCD builds.
 assert source.count(' + WukongCheck.current.summary')==1
 source=source.replace(' + WukongCheck.current.summary','')
 i=source.index('        // Probe before our temporary reservation.')
 j=source.index('        return hold.requested != 0 && amount == 0',i)
 source=source[:i]+r'''        let stellar = DeckSpaceLease.stellarBladeSummary(documents: docs)
        let phantom = DeckSpaceLease.phantomState(documents: docs, support: support)
        let hold = DeckSpaceLease.prepare(documents: docs, support: support, state: WukongCheck.current)
        hold.includePhantom(phantom)
        hold.includeHotPursuit(documents: docs, support: support)
        hold.includeDave(documents: docs)
        let amount = hold.amount
        let stateURL = cache.appendingPathComponent("BCDLauncher.state")
        let initial = summary + stellar + hold.summary
        hold.arm()
        try? Data((initial + "state=starting\n").utf8).write(to: stateURL, options: .atomic)
        DispatchQueue.main.async {
            hold.recheckPhantom()
            hold.includeHotPursuit(documents: docs, support: support)
            hold.includeDave(documents: docs)
            LaunchObserver.shared.install(files, cache: stateURL, summary: summary + stellar + hold.summary,
                                          chinese: chinese, expansion: hold.requested > 0)
        }
'''+source[j:]
 source += '''
#if os(iOS)
@objc(IDeckEngineStartup) final class IDeckEngineStartup: NSObject {
    override init() {
        super.init()
        _ = Launcher.start
    }
}
#endif
'''
 assert all(x not in source for x in ('重开 BCD','关闭 BCD','Reopen BCD','Swipe BCD','BCD 下次'))
 assert source.count('edition=1023-local-bk')==1
 source=source.replace('edition=1023-local-bk','edition=1023-local-'+tag)
 if mode=='probe':
  from r15.proof.minilaunch import lab
  source=lab(source,units,out)
  pivot='        if let receipt = ProcessInfo.processInfo.environment["BCD_LOCAL_TEST_REPORT"]'
  assert source.count(pivot)==1
  source=source.replace(pivot,Path('r17/tests/FXLog.swift').read_text()+'\n'+pivot)
  source=source.replace('["bcd15-x86",','["bcd17-fx","bcd15-x86",')
  assert '"bcd17-fx"'in source
 (out/'Launcher.swift').write_text(source)
 fw=app/'Frameworks/BCDChinese.framework'
 sdk=subprocess.check_output(['xcrun','--sdk','iphoneos','--show-sdk-path']).decode().strip()
 subprocess.run(['xcrun','--sdk','iphoneos','swiftc','-sdk',sdk,'-target','arm64-apple-ios18.0','-swift-version','5','-O','-emit-library',
     '-module-name','BCDChinese','-Xlinker','-install_name','-Xlinker','@rpath/BCDChinese.framework/BCDChinese',*units,out/'Launcher.swift','-o',fw/'BCDChinese'],check=True)
 if mode!='probe': assert all(k not in (fw/'BCDChinese').read_bytes() for k in [b'BCD_LOCAL_BENCH',b'BCD_LOCAL_FX_LOG',b'BCD_LOCAL_TEST_REPORT'])
 assert '_OBJC_CLASS_$_IDeckEngineStartup' in subprocess.check_output(['nm',fw/'BCDChinese']).decode()
 return fw
