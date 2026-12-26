"""Generate an executable-only build project. Resources and extensions remain the verified release's."""
from pathlib import Path
import json,subprocess,plistlib
import os, uuid, shutil
ROOT=Path(__file__).resolve().parents[2]
D=Path(os.getenv("IDECK_WORK",ROOT.parent/"work/bcd/r18")).resolve()
stock=Path(os.getenv("IDECK_STOCK", D.parent/'r14/bcd-0.1.1023')).resolve()
native=Path(os.getenv("IDECK_NATIVE",D/'native')).resolve()
assert native!=stock
path=Path('app/Madeira.xcodeproj/project.pbxproj')
project=json.loads(subprocess.check_output(['plutil','-convert','json','-o','-',str(stock/path)]))
obj=project['objects']
# This generator is also invoked through runpy from the local build driver.
import runpy
runpy.run_path(str(ROOT/'Tools/Build/stores.py'))['prune_project'](obj)
for config in obj.values():
  b=config.get('buildSettings',{})
  if b.get('DEVELOPMENT_TEAM'): b['DEVELOPMENT_TEAM']=''
  for attr in config.get('attributes',{}).get('TargetAttributes',{}).values():
    if isinstance(attr,dict) and attr.get('DevelopmentTeam'): attr['DevelopmentTeam']=''
  key='SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphoneos27.*]'
  if key in b:b['SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphoneos27.1*]']=b.pop(key)
app=next(o for o in obj.values() if o['isa']=='PBXNativeTarget' and o['name']=='Madeira')
helper=next(o for o in obj.values() if o['isa']=='PBXNativeTarget' and o['name']=='MadeiraJITHelper')
for k in obj[helper['buildConfigurationList']]['buildConfigurations']:
  settings=obj[k]['buildSettings']
  settings['GCC_GENERATE_DEBUGGING_SYMBOLS']='NO'
  settings['SWIFT_COMPILATION_MODE']='wholemodule'
  settings['OTHER_SWIFT_FLAGS']=['$(inherited)','-file-prefix-map',str(native)+'=/build']
app['buildPhases']=[k for k in app['buildPhases'] if obj[k]['isa'] in ('PBXSourcesBuildPhase','PBXFrameworksBuildPhase')]
app['dependencies']=[]
for k in obj[app['buildConfigurationList']]['buildConfigurations']:
  settings=obj[k]['buildSettings']
  privacy_map=str(Path(os.getenv("IDECK_BUILD_ROOT",ROOT.parent)).resolve())+"=/build"
  settings['OTHER_SWIFT_FLAGS']=['$(inherited)','-file-prefix-map',privacy_map,'-debug-prefix-map',privacy_map]
  settings['OTHER_CFLAGS']=['$(inherited)','-ffile-prefix-map='+privacy_map,'-fdebug-prefix-map='+privacy_map]
  settings['OTHER_LDFLAGS']=['$(inherited)','-Wl,-headerpad,0x800','-larchive','-llzma']
  settings['SWIFT_INCLUDE_PATHS']=['$(inherited)','$(PROJECT_DIR)/GLaDiOS/Runtime/Files/DeckCompression']
  settings['LD_GENERATE_MAP_FILE']='YES'
  settings['DEBUG_INFORMATION_FORMAT']='dwarf'
  # The layout of an opaque shared SwiftUI modifier can change without
  # invalidating its callers in an incremental build. Compile the release
  # as a unit so stale view layouts never enter a device archive.
  settings['SWIFT_COMPILATION_MODE']='wholemodule'
  settings['GCC_GENERATE_DEBUGGING_SYMBOLS']='NO'
  settings['SWIFT_OPTIMIZATION_LEVEL']='-O'
  settings['GCC_OPTIMIZATION_LEVEL']='2'
  settings['COMPILER_INDEX_STORE_ENABLE']='NO'
  settings['STRIP_INSTALLED_PRODUCT']='NO'
# Explicit source list. Nothing in Tests or the developer's work tree
# (including preview fixtures, private logs and tools) is part of the target.
def guid(kind, path):
    guid=uuid.uuid5(uuid.NAMESPACE_URL,"ideck/"+kind+"/"+str(path)).hex[:24].upper()
    assert guid not in obj
    return guid
phase=next(obj[k] for k in app["buildPhases"] if obj[k]["isa"]=="PBXSourcesBuildPhase")
group=obj[obj[project["rootObject"]]["mainGroup"]]["children"]
folder=guid("group","GLaDiOS")
group.append(folder)
refs=[]
obj[folder]={"isa":"PBXGroup","children":refs,"path":"GLaDiOS","sourceTree":"<group>"}
for name in ('DeckCompression.h', 'module.modulemap'):
    part=Path('Runtime/Files/DeckCompression')/name
    dest=native/'app/GLaDiOS'/part
    dest.parent.mkdir(parents=True,exist_ok=True)
    shutil.copyfile(ROOT/part,dest)
sources = sorted(f for name in ("App","Core") for f in (ROOT/name).rglob("*.swift"))
sources += [ROOT / "Runtime/MacLab" / name for name in ("DeckSession.swift", "DeckTouch.swift")]
assert len(sources)>8 and len({f.name for f in sources})==len(sources)
for f in sources:
    part=f.relative_to(ROOT)
    dest=native/"app/GLaDiOS"/part
    dest.parent.mkdir(parents=True,exist_ok=True)
    if not dest.is_file() or dest.read_bytes()!=f.read_bytes(): shutil.copyfile(f,dest)
    ref,bid=guid("ref",part),guid("build",part)
    obj[ref]={"isa":"PBXFileReference","path":str(part),"lastKnownFileType":"sourcecode.swift","sourceTree":"<group>"}
    obj[bid]={"isa":"PBXBuildFile","fileRef":ref}
    refs.append(ref)
    phase["files"].append(bid)
print("GLaDiOS",len(sources),"app and core files")
target=native/path
out=plistlib.dumps(project,fmt=plistlib.FMT_XML)
if target.read_bytes()!=out:target.write_bytes(out)
