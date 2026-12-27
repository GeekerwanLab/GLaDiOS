"""Generate an executable-only build project. Resources and extensions remain the verified release's."""
from pathlib import Path
from contextlib import suppress
import json,subprocess,plistlib
import io, os, stat, uuid, shutil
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


def prefix_map(root):
    # Xcode tokenizes each list element again before invoking Swift and Clang.
    escaped = ''.join('\\' + c if c.isspace() or c in ('\\', '"', "'") else c for c in str(root))
    return escaped + '=/build'


for config in obj.values():
  b=config.get('buildSettings',{})
  if b.get('DEVELOPMENT_TEAM'): b['DEVELOPMENT_TEAM']=''
  for attr in config.get('attributes',{}).get('TargetAttributes',{}).values():
    if isinstance(attr,dict) and attr.get('DevelopmentTeam'): attr['DevelopmentTeam']=''
  key='SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphoneos27.*]'
  if key in b:b['SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphoneos27.1*]']=b.pop(key)
app=next(o for o in obj.values() if o['isa']=='PBXNativeTarget' and o['name']=='Madeira')
helper=next(o for o in obj.values() if o['isa']=='PBXNativeTarget' and o['name']=='MadeiraJITHelper')
# restore.py stages files in native, then moves them to the final source directory.
helper_map=prefix_map(os.getenv('_IDECK_FINAL_NATIVE') or native)
for k in obj[helper['buildConfigurationList']]['buildConfigurations']:
  settings=obj[k]['buildSettings']
  settings['GCC_GENERATE_DEBUGGING_SYMBOLS']='NO'
  settings['SWIFT_COMPILATION_MODE']='wholemodule'
  settings['OTHER_SWIFT_FLAGS']=['$(inherited)','-file-prefix-map',helper_map]
app['buildPhases']=[k for k in app['buildPhases'] if obj[k]['isa'] in ('PBXSourcesBuildPhase','PBXFrameworksBuildPhase')]
app['dependencies']=[]
privacy_map=prefix_map(Path(os.getenv("IDECK_BUILD_ROOT",ROOT.parent)).resolve())
for k in obj[app['buildConfigurationList']]['buildConfigurations']:
  settings=obj[k]['buildSettings']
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
headers = [ROOT / 'Runtime/Files/DeckCompression' / name
           for name in ('DeckCompression.h', 'module.modulemap')]
sources = []
for name in ("App", "Core"):
    files = list((ROOT / name).rglob("*.swift"))
    if not files:
        raise FileNotFoundError(f'No Swift sources in {ROOT / name}')
    sources.extend(files)
sources.sort()
sources += [ROOT / "Runtime/MacLab" / name for name in ("DeckSession.swift", "DeckTouch.swift")]
assert len(sources)>8 and len({f.name for f in sources})==len(sources)
inputs = headers + sources
for f in inputs:
    if not f.is_file():
        raise FileNotFoundError(f'Missing project input: {f}')
    if not os.access(f, os.R_OK):
        raise PermissionError(f'Cannot read project input: {f}')
for f in sources:
    part=f.relative_to(ROOT)
    ref,bid=guid("ref",part),guid("build",part)
    obj[ref]={"isa":"PBXFileReference","path":str(part),"lastKnownFileType":"sourcecode.swift","sourceTree":"<group>"}
    obj[bid]={"isa":"PBXBuildFile","fileRef":ref}
    refs.append(ref)
    phase["files"].append(bid)


CHUNK_SIZE = 128 * 1024


def same_contents(src, current):
    while True:
        chunk = src.read(CHUNK_SIZE)
        if chunk != current.read(CHUNK_SIZE):
            return False
        if not chunk:
            return True


def write_if_changed(src, dest):
    try:
        current = dest.open('rb')
    except FileNotFoundError:
        mode = None
        dest.parent.mkdir(parents=True, exist_ok=True)
    else:
        with current:
            if same_contents(src, current):
                return
            mode = stat.S_IMODE(os.fstat(current.fileno()).st_mode)
        if not os.access(dest, os.W_OK):
            raise PermissionError(f'Cannot update project output: {dest}')
        src.seek(0)

    # Exclusive creation honors the umask for new files. Replace only after close.
    temp = dest.with_name(f'.{uuid.uuid4().hex}.tmp')
    output = temp.open('xb')
    try:
        with output:
            if mode is not None:
                temp.chmod(mode)
            shutil.copyfileobj(src, output, CHUNK_SIZE)
        os.replace(temp, dest)
    except BaseException:
        with suppress(OSError):
            temp.unlink()
        raise


def stage_catalog():
    # Only the main executable compiles the derived input. The canonical table
    # remains the source for localization, storefront checks and previews.
    name = 'ConfigCatalog.generated.swift'
    entries = [key for key in phase['files'] if obj[obj[key]['fileRef']].get('path') == name]
    if not entries:
        return
    entry, = entries
    ref = obj[entry]['fileRef']
    parent, = [k for k, v in obj.items() if v['isa'] == 'PBXGroup' and ref in v['children']]
    if (parent not in group or obj[parent].get('path') != 'Madeira'
            or any(obj[k].get('sourceTree') != '<group>' for k in (parent, ref))
            or sum(v.get('fileRef') == ref for v in obj.values()) != 1
            or sum(entry in v.get('files', ()) for v in obj.values()) != 1):
        raise ValueError('Unexpected configuration catalog reference')

    original = native / 'app/Madeira' / name
    if original.resolve() != original:
        raise ValueError('Unexpected configuration catalog path')
    text = original.read_bytes().decode('utf-8')
    batch = runpy.run_path(str(ROOT / 'Tools/Build/option_catalog.py'))['batched_catalog']
    staged = batch(text)
    if staged == text:
        return
    relative = Path('GLaDiOSGenerated') / name
    dest = original.parent / relative
    if dest.resolve() != dest:
        raise ValueError('Unexpected generated catalog path')
    write_if_changed(io.BytesIO(staged.encode('utf-8')), dest)
    obj[ref]['path'] = relative.as_posix()


stage_catalog()
target=native/path
out=plistlib.dumps(project,fmt=plistlib.FMT_XML)
for f in inputs:
    with f.open('rb') as src:
        write_if_changed(src, native / 'app/GLaDiOS' / f.relative_to(ROOT))
write_if_changed(io.BytesIO(out), target)
print("GLaDiOS",len(sources),"app and core files")
