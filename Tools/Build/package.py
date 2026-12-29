#!/usr/bin/env python3
"""Local signed application. Keep the installed app identifier, extensions, provisioning and old builds intact."""
from pathlib import Path
import sys,os,json,re,shutil,subprocess,hashlib,plistlib,zipfile,datetime,tempfile
sys.path[:0]=['r14/merge','r14/project/LocalChinese','.']
try:
 import assemble as a
except ModuleNotFoundError as error:
 if error.name != "assemble": raise
 raise SystemExit("此入口仅用于旧签名工作区。请在仓库根目录运行 python3 -B Tools/Build/device.py --build dev01 --windows-kit") from None
from gladios_views import link
from compact import from_build
from tunnel import sign_package,NAME
from locale_resources import compile_locale
from media_bridge import stage_media
import app_version
import branding, fetch_inputs, kosmickrisp
P=Path('r17')
R=Path('r18')
ROOT=Path(__file__).resolve().parents[2]
base=Path('preflight-bk/Build')
old=base/'Payload/Madeira.app'
run=a.run;get=a.get;sha=a.sha
def signed(t):run('codesign','--verify','--deep','--strict',t)
def names(p):return set(get('nm','-gjU',p).decode().splitlines())
def build(tag,graphics,mode='probe',edition='standard'):
 assert edition in ('standard','native')
 embedded=edition=='native'
 assert __debug__ and re.fullmatch('[a-z][a-z0-9]{1,11}',tag) and re.fullmatch('[a-z][a-z0-9]{1,11}',graphics)
 assert mode in ('network','probe','daily')
 assert sha(base/'lab.ipa')=='f8deaf522821acbf21316aa04228ecb01e245dcdf97261f0fac85479b63e6125'
 signed(old)
 assert a.plist(old/'Info.plist')['CFBundleIdentifier']==os.environ['BUNDLE']
 profile=old/'embedded.mobileprovision'
 prov=plistlib.loads(get('security','cms','-D','-i',profile,stderr=subprocess.DEVNULL))
 assert prov['ExpirationDate']>datetime.datetime.utcnow()
 ids=get('security','find-identity','-v','-p','codesigning').decode()
 a.key=next(h for c in prov['DeveloperCertificates'] if (h:=hashlib.sha1(c).hexdigest().upper()) in ids)
 out=P/'pack'/tag
 out.mkdir(mode=0o700,parents=True,exist_ok=False)
 run('cp','-cR',base/'Payload',out/'Payload')
 app=out/'Payload/Madeira.app'
 exe=app/'Madeira'
 newHost=R/'private/Build/Release-iphoneos/Madeira.app/Madeira'
 assert names(newHost)==names(exe)
 with newHost.open('rb')as source:
  binary=source.read()
  assert all(k in binary for k in [b'IDeckEngineStartup',b'ideck.collections.v1',b'Includes work from BCD by thebcd69'])
  # Require the rebuilt native audio driver and WineMetal, not stale archives.
  assert b'[iDeck] Spatial Mixer unavailable' in binary
  assert b'HDR10MetadataWithDisplayInfo:contentInfo:opticalOutputScale:' in binary
  assert all(k not in binary for k in [b'DeckFixtures',b'DeckOpenID',b'deck.preview.',b'DeckFXCustom'])
 del binary
 if mode=='daily':
  assert all(x not in newHost.read_bytes() for x in [b'BCD_LOCAL_TITLE_TEST',b'BCD_LOCAL_BENCH',b'BCDProbeSearch',b'PadFocusProof19',b'IDECK_PAD_FOCUS_PROOF19',b'IDeckWalk.json'])
  assert b'[steam-zh]' in newHost.read_bytes()
 conv=(P/'private/converter-id.txt').read_text().strip()
 assert re.fullmatch('[0-9a-f]{16}',conv)
 assert all(s in newHost.read_bytes() for s in (conv.encode(),b'[steam-net]',b'ContentServerDirectory.GetServersForSteamPipe#1',b'[steam-net] chunks='))
 test=out/'LocalTest'
 shutil.copy2(newHost,test)
 link(test)
 os.replace(test,exe)
 assert names(exe)==names(old/'Madeira')
 info=a.plist(app/'Info.plist')
 info['ChineseEdition']=f'Local Simplified Chinese 1023-local-{tag} {mode} / Steam CM + adaptive CDN / graphics {graphics}'
 info['CFBundleDisplayName']=info['CFBundleName']='GLaDiOS'
 app_version.stamp(info)
 info['IDeckBuild']=tag
 info['IDeckManagedJIT']=embedded
 info['IDeckAutoJITDefault']=True
 info['IDeckJITDiagnostics']=mode=='probe' or os.environ.get('IDECK_JIT_DIAGNOSTICS')=='1'
 assert 'localdevvpn' in info['LSApplicationQueriesSchemes']
 info.setdefault('CFBundleURLTypes',[]).append(dict(CFBundleTypeRole='Viewer',CFBundleURLName='GLaDiOS JIT return',CFBundleURLSchemes=['ideckjitreturn']))
 branding.stage_icons(app,info,R/'private/icons')
 a.save(app/'Info.plist',info)
 for lproj in app.glob('*.lproj'):
  f=lproj/'InfoPlist.strings'
  if not f.exists():continue
  strings=plistlib.loads(get('plutil','-convert','xml1','-o','-',f))
  strings['CFBundleDisplayName']='GLaDiOS'
  if 'CFBundleName' in strings:strings['CFBundleName']='GLaDiOS'
  f.write_bytes(plistlib.dumps(strings,fmt=plistlib.FMT_BINARY))
 for name in ('Assets.car',*branding.ICON_FILES):
  assert sha(app/name)!=sha(old/name)
 from options import compile_options
 compile_options(app,R/'native/app/Madeira/ConfigCatalog.generated.swift')
 counts=compile_locale(app)
 print('GLaDiOS display strings',counts)
 # Local signing must not reintroduce the template's helper or desktop tools.
 from device import stage_jit_helper
 import brand_windows
 native=(R/'native').resolve()
 mingw=Path(os.getenv('MINGW',native/'toolchains'/fetch_inputs.MINGW_DIR/'bin')).resolve()
 with tempfile.TemporaryDirectory(dir=out.resolve()) as tmp:
  stage_jit_helper(Path(tmp),app,native)
  desktop=brand_windows.stage(native,mingw,Path(tmp),app)
 for plugin,label in branding.HELPERS.items():
  bundle=app/'PlugIns'/(plugin+'.appex')
  original=old/'PlugIns'/bundle.name
  data=a.plist(bundle/'Info.plist');data['CFBundleDisplayName']=data['CFBundleName']=label
  data[app_version.SHORT]=info[app_version.SHORT]
  a.save(bundle/'Info.plist',data)
  a.sign(bundle,original)
 vendor=app/'arm64ec-windows'
 pe=P/'graphics'/graphics/'madeira_d3d12.dll'
 media=stage_media(pe.parent/'media',app)
 media.update(desktop)
 # A legacy signed build must not silently reintroduce the preflight driver.
 kosmickrisp.stage(app,fetch_inputs.CACHE/'KosmicKrisp')
 for name in (kosmickrisp.SHIM,kosmickrisp.DRIVER):a.sign(app/name)
 media.update(kosmickrisp.digests(app))  # Verify the signed copies in the IPA.
 assert ('madeira_d3d12 bc1 converter '+conv+'\x00').encode() in pe.read_bytes()
 for f in ('d3d12.dll','madeira_d3d12.dll'):
  assert sha(vendor/f)=='6cecd77c466e4877597eedb7a25cd6a5ffdecf06218ea83075927ea2349e0917'
  shutil.copy2(pe,vendor/f)
 if graphics!='na':
  assert b'[fx-metal]' in newHost.read_bytes() and b'MadeiraD3D12MetalFXV1' in pe.read_bytes()
  ngx=pe.parent/'nvngx.dll'
  assert b'NVSDK_NGX_D3D12_EvaluateFeature' in ngx.read_bytes()
  (app/'BCDMetalFX').mkdir()
  shutil.copy2(ngx,app/'BCDMetalFX/nvngx.dll')
  if mode=='daily':assert b'[fx-ngx]' not in ngx.read_bytes()
 from device_framework import compile_chinese
 fw=compile_chinese(app,out,tag,mode)
 a.sign(fw)
 (app/'ChineseEdition.txt').write_text((old/'ChineseEdition.txt').read_text()+f'\nLocal revision {tag} / SwiftSteam CM discovery, adaptive transfers / {mode} / shader cache {conv}.\n')
 sign_package(a,app,old,R/'private/tunnel/Derived/Build/Products/Release-iphoneos',embedded)
 signed(app)
 media.update(kosmickrisp.digests(app))
 for arch in ('arm64ec-windows','aarch64-windows','i386-windows'):
  for p in (old/arch).rglob('*'):
   if not p.is_file():continue
   if arch=='arm64ec-windows' and p.name in ('d3d12.dll','madeira_d3d12.dll'):continue
   relative=p.relative_to(old)
   if str(relative) in media:
    assert sha(app/relative)==media[str(relative)]
   else:
    assert sha(p)==sha(app/relative),p.name
 pkg=out/'lab.ipa'
 if mode=='daily':from_build(out,pkg)
 else:run('/usr/bin/zip','-qry1',pkg.name,'Payload',cwd=out)
 with zipfile.ZipFile(pkg)as z:
  prefix='Payload/Madeira.app/'
  metadata=plistlib.loads(z.read(prefix+'Info.plist'))
  assert metadata['CFBundleDisplayName']=='GLaDiOS'
  files=[n[len(prefix):] for n in z.namelist() if n.startswith(prefix)]
  if not branding.check_assets(metadata,files,lambda name:z.read(prefix+name)):
   raise ValueError('Missing or stale system icon in signed IPA')
  assert not any('xess' in k.lower() for k in z.namelist())
  assert z.testzip() is None and z.read('Payload/Madeira.app/Madeira')==exe.read_bytes()
  for module,expected in media.items():
   assert hashlib.sha256(z.read('Payload/Madeira.app/'+module)).hexdigest()==expected
  if graphics!='na':assert z.read('Payload/Madeira.app/BCDMetalFX/nvngx.dll')==ngx.read_bytes()
  assert any(n.endswith('/'+NAME+'.appex/'+NAME)for n in z.namelist())==embedded
 meta=dict(name='GLaDiOS',vpn=edition,build=tag,mode=mode,graphics=graphics,version='1023',sha256=sha(pkg),host=sha(exe),pe=sha(pe),converter=conv,size=pkg.stat().st_size,bench=mode=='probe')
 (out/'verified.json').write_text(json.dumps(meta,indent=2)+'\n')
 print('Verified local package',meta)
if __name__=='__main__':build(*sys.argv[1:])
