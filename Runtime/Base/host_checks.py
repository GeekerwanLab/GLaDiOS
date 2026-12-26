# SPDX-License-Identifier: GPL-3.0-only
"""Run the source-only arm64 checks against the applied patch on an Apple silicon Mac."""
import platform,shutil,subprocess as sp,sys,tempfile,json,re
from pathlib import Path
def main():
 if not __debug__:raise SystemExit("Run Python with assertions enabled.")
 if platform.system()!="Darwin"or platform.machine()!="arm64":raise SystemExit("Requires an Apple silicon Mac and xcrun.")
 base=Path(__file__).resolve().parent
 target=Path(sys.argv[1]).resolve()
 sp.run([sys.executable,base/'apply_source.py',target,'--check-patched'],check=True)
 if len(sys.argv)>2:
  wow=Path(sys.argv[2]).resolve()
  sp.run([sys.executable,base/'apply_source.py',wow,'--wow','--check-patched'],check=True)
  sp.run([sys.executable,base/'testwow.py',wow,base/'wow-release.json'],check=True)
  if (base/'testcredit.py').exists():
   sp.run([sys.executable,base/'testcredit.py',target,wow],check=True)
 info=base/'fex-release.json'
 features=json.loads(info.read_text())
 which=features['name']
 assert re.fullmatch('dailywait[0-9]+all[0-9a-z]+',which)
 tests=['testgates','testmembership','testfold','testseen','testband','testoutline','testconstant']
 with tempfile.TemporaryDirectory(prefix='fex-source-')as folder:
  root=Path(folder)
  for k in ['r13','r14']:shutil.copytree(base/'checks'/k,root/k)
  work=root/'r14/variants'/which
  work.mkdir(parents=True)
  (work/'FEX').symlink_to(target/'FEX',target_is_directory=True)
  shutil.copyfile(info,work/'release.json')
  for t in tests:
   print('running',t,flush=True)
   sp.run([sys.executable,root/'r14/fex'/(t+'.py'),which],cwd=root,check=True)
 print(len(tests),'source test groups passed. This does not build the IPA or execute Windows binaries.')
 if (base/'graphics_checks.py').is_file():
  sp.run([sys.executable,base/'graphics_checks.py',target],check=True)
def temporary_check(upstream):
 base=Path(__file__).resolve().parent
 with tempfile.TemporaryDirectory(prefix='bcd-verify-')as directory:
  arm,wow=(Path(directory)/k for k in ('arm','wow'))
  cmd=[sys.executable,'-B',base/'apply_source.py',upstream]
  sp.run([*cmd,'--copy-to',arm],check=True)
  sp.run([*cmd,'--wow','--copy-to',wow],check=True)
  sp.run([sys.executable,'-B',base/'host_checks.py',arm,wow],check=True)

if __name__=='__main__':
 if sys.argv[1:2]==['--stock'] and len(sys.argv)==3:temporary_check(sys.argv[2])
 elif len(sys.argv) in (2,3)and not sys.argv[1].startswith('-'):main()
 else:raise SystemExit('Usage: host_checks.py --stock ORIGINAL | ARM64EC [WOW64]')
