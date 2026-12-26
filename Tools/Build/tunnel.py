#!/usr/bin/env python3
"""Provision the existing game host and its optional, separately signed packet tunnel.
Run only for the team that owns the installed GLaDiOS. No device registration or install."""
from pathlib import Path
import argparse,datetime,hashlib,json,os,plistlib,re,shutil,subprocess,sys

ROOT=Path(__file__).resolve().parents[2]
EXT=ROOT/'Extensions/JITTunnel'
CAP='com.apple.developer.networking.networkextension'
MEM=('com.apple.developer.kernel.increased-memory-limit',
     'com.apple.developer.kernel.extended-virtual-addressing')
GRANT={CAP:['packet-tunnel-provider']}
SUFFIX='.IDeckJIT'
NAME='IDeckJITTunnel'
XNAME='IDeckProvision'
def capture(*args):
    return subprocess.check_output(args, stderr=subprocess.DEVNULL)
def command(*args,**options):
    return subprocess.run(args,check=True,**options)
def read(p):return plistlib.loads(p.read_bytes())
def write(p,d):p.write_bytes(plistlib.dumps(d))
def ent(app):return plistlib.loads(capture('codesign','-d','--entitlements',':-',app))
def profile(app):return plistlib.loads(capture('security','cms','-D','-i',app/'embedded.mobileprovision'))
def validate(app,base,extension=False,device=None):
    command('codesign','--verify','--strict',app)
    d=read(app/'Info.plist'); p=profile(app); granted=p['Entitlements']; actual=ent(app)
    expected=base['application-identifier']+(SUFFIX if extension else '')
    assert d['CFBundleIdentifier']==expected.split('.',1)[1]
    assert actual['application-identifier']==expected==granted['application-identifier']
    assert actual['com.apple.developer.team-identifier']==base['com.apple.developer.team-identifier']
    assert actual[CAP]==GRANT[CAP] and set(actual[CAP])<=set(granted[CAP])
    assert 'com.apple.developer.networking.vpn.api' not in actual
    assert actual['get-task-allow'] is True and granted['get-task-allow'] is True
    assert p['ExpirationDate']>datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)+datetime.timedelta(days=1)
    if device: assert device in p['ProvisionedDevices']
    if not extension:
        assert all(actual[k] and granted[k] for k in MEM)
        assert any(g==expected or g==expected.split('.')[0]+'.*' for g in granted['keychain-access-groups'])
    else:
        assert d['NSExtension']['NSExtensionPointIdentifier']=='com.apple.networkextension.packet-tunnel'
    return p

def project(folder,app,team,extension,version,build):
    """One target per build. The main target contains no product code, is
    never installed and only obtains the matching development profile."""
    name=NAME if extension else XNAME
    ext='appex' if extension else 'app'
    x=folder/(name+'.xcodeproj'); x.mkdir(exist_ok=True)
    attrs=dict(CreatedOnToolsVersion='27.0',DevelopmentTeam=team,ProvisioningStyle='Automatic')
    caps=['com.apple.NetworkExtensions']
    if not extension: caps+=['com.apple.IncreasedMemoryLimit','com.apple.ExtendedVirtualAddressing']
    attrs['SystemCapabilities']={k:{'enabled':1}for k in caps}
    write(folder/(name+'.entitlements'),GRANT if extension else {**GRANT,**{k:True for k in MEM}})
    d=dict(PRODUCT_NAME=name,PRODUCT_BUNDLE_IDENTIFIER=app+(SUFFIX if extension else ''),
           MARKETING_VERSION=version,CURRENT_PROJECT_VERSION=build,GENERATE_INFOPLIST_FILE='YES',
           DEVELOPMENT_TEAM=team,CODE_SIGN_STYLE='Automatic',CODE_SIGN_ENTITLEMENTS=name+'.entitlements',
           TARGETED_DEVICE_FAMILY='1,2',IPHONEOS_DEPLOYMENT_TARGET='18.0',SWIFT_VERSION='5.0',
           SWIFT_OPTIMIZATION_LEVEL='-Osize',DEBUG_INFORMATION_FORMAT='dwarf',
           LD_RUNPATH_SEARCH_PATHS='$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks')
    if extension:
        files=[EXT/'PacketTunnelProvider.swift',EXT/'LocalLoopbackReflector.swift',ROOT/'Core/DeckLoopbackEndpoint.swift']
        privacy_map=str(ROOT.parent.resolve())+"=/build"
        d.update(OTHER_SWIFT_FLAGS=['$(inherited)','-file-prefix-map',privacy_map,'-debug-prefix-map',privacy_map])
        # The generator otherwise overrides CFBundleName with the legacy
        # executable name even when the source plist supplies the new name.
        d.update(APPLICATION_EXTENSION_API_ONLY='YES',GENERATE_INFOPLIST_FILE='NO',
                 INFOPLIST_FILE=str(EXT/'Info.plist'))
    else:
        (folder/'Stub.m').write_text('int main(void) { return 0; }\n')
        files=[folder/'Stub.m']
        d.update(INFOPLIST_KEY_UILaunchScreen_Generation='YES',INFOPLIST_KEY_UIApplicationSceneManifest_Generation='YES',
            INFOPLIST_KEY_UISupportedInterfaceOrientations='UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight UIInterfaceOrientationPortraitUpsideDown')
    obj={}
    def add(kind,**keys):
        ident='%024X'%(len(obj)+1)
        obj[ident]=dict(isa=kind,**keys)
        return ident
    def config(settings):
        conf=add('XCBuildConfiguration',name='Release',buildSettings=settings)
        return add('XCConfigurationList',buildConfigurations=[conf],
                   defaultConfigurationIsVisible=0,defaultConfigurationName='Release')
    refs=[add('PBXFileReference',lastKnownFileType=('sourcecode.swift' if extension else 'sourcecode.c.objc'),
              path=str(f),sourceTree='<absolute>')for f in files]
    builds=[add('PBXBuildFile',fileRef=k)for k in refs]
    product=add('PBXFileReference',explicitFileType='wrapper.app-extension'if extension else'wrapper.application',
                path=name+'.'+ext,sourceTree='BUILT_PRODUCTS_DIR',includeInIndex=0)
    products=add('PBXGroup',children=[product],sourceTree='<group>',name='Products')
    main=add('PBXGroup',children=refs+[products],sourceTree='<group>')
    phases=[add('PBX'+kind+'BuildPhase',buildActionMask=2147483647,files=items,runOnlyForDeploymentPostprocessing=0)
            for kind,items in [('Sources',builds),('Frameworks',[]),('Resources',[])]]
    t=add('PBXNativeTarget',buildConfigurationList=config(d),buildPhases=phases,buildRules=[],
          dependencies=[],name=name,productName=name,productReference=product,
          productType='com.apple.product-type.'+('app-extension' if extension else 'application'))
    root=add('PBXProject',attributes=dict(LastUpgradeCheck='2700',TargetAttributes={t:attrs}),
             buildConfigurationList=config(dict(CLANG_ENABLE_MODULES='YES',SDKROOT='iphoneos',
                    IPHONEOS_DEPLOYMENT_TARGET='18.0',COMPILER_INDEX_STORE_ENABLE='NO')),
             compatibilityVersion='Xcode 14.0',developmentRegion='en',hasScannedForEncodings=0,
             knownRegions=['en','Base'],mainGroup=main,productRefGroup=products,
             projectDirPath='',projectRoot='',targets=[t])
    def strings(item):
        if isinstance(item,list):return [strings(j) for j in item]
        if isinstance(item,dict):return {k:strings(v) for k,v in item.items()}
        return str(item)
    write(x/'project.pbxproj',strings(dict(archiveVersion=1,classes={},objectVersion=56,objects=obj,rootObject=root)))
    return x,name,ext

def provision():
    ap=argparse.ArgumentParser()
    ap.add_argument('base',type=Path)
    ap.add_argument('work',type=Path)
    ap.add_argument('--part',choices=('host','tunnel','both'),default='both')
    ap.add_argument('--provision',action='store_true',help='Allow Xcode to update this App ID and/or its packet tunnel')
    a=ap.parse_args()
    assert __debug__
    os.umask(0o077)
    old=a.base.resolve()
    command('codesign','--verify','--deep','--strict',old)
    base=ent(old)
    assert all(base[m] for m in MEM) and base['get-task-allow']
    bid=read(old/'Info.plist')['CFBundleIdentifier']
    assert os.environ['BUNDLE']==bid
    team=base['com.apple.developer.team-identifier']
    assert team+'.'+bid==base['application-identifier']
    device=os.environ.get('IDECK_DEVICE','')
    if a.provision:assert device and device in profile(old)['ProvisionedDevices']
    work=a.work.resolve();work.mkdir(mode=0o700,parents=True,exist_ok=True)
    for extension in (True,False):
        if a.part not in ('both','tunnel' if extension else 'host'):continue
        i=read(old/'Info.plist')
        x,name,ext=project(work,bid,team,extension,i['CFBundleShortVersionString'],i['CFBundleVersion'])
        dst='id='+device if device else 'generic/platform=iOS'
        argv=['xcodebuild','-quiet','-project',x,'-scheme',name,'-configuration','Release',
              '-destination',dst,'-destination-timeout','30','-derivedDataPath',work/'Derived',
              '-allowProvisioningUpdates' if a.provision else 'CODE_SIGNING_ALLOWED=NO','build']
        log=work/(name+'.log')
        with log.open('w')as out:
            r=subprocess.run(argv,cwd=work,stdout=out,stderr=subprocess.STDOUT)
        if r.returncode:
            print(name,'failed',r.returncode,'see private build log',log.name)
            sys.exit(1)
        prod=work/'Derived/Build/Products/Release-iphoneos'/(name+'.'+ext)
        assert (prod/name).is_file()
        if a.provision:
            p=validate(prod,base,extension,device)
            print(name,'signed for device. Valid to',p['ExpirationDate'].date(),flush=True)
        else:
            print(name,'compiled without signing',flush=True)
if __name__=='__main__':provision()

def sign_package(assembler,app,original,products,embedded):
    """Carry the existing host ID, memory allowances and keychain namespace exactly.
    Neither this app nor its extension receives the Personal VPN entitlement."""
    base=ent(original)
    source=products/(XNAME+'.app')
    tunnel=products/(NAME+'.appex')
    if not source.exists() and not embedded:
        assembler.sign(app,original)
        assert ent(app)==base
        return
    def sign(dest,owner,grants,is_extension):
        p=validate(owner,base,is_extension)
        assert assembler.key in {hashlib.sha1(c).hexdigest().upper() for c in p['DeveloperCertificates']}
        assert all(k in p['Entitlements'] for k in grants)
        path=app.parents[1]/(dest.stem+'.entitlements')
        write(path,grants)
        shutil.copyfile(owner/'embedded.mobileprovision',dest/'embedded.mobileprovision')
        command('codesign','-f','-s',assembler.key,'--timestamp=none','--generate-entitlement-der',
                '--entitlements',path,dest)
        command('codesign','--verify','--strict',dest)
        assert ent(dest)==grants
    if embedded:
        dest=app/'PlugIns'/tunnel.name
        shutil.copytree(tunnel,dest)
        assert read(app/'Info.plist')['CFBundleVersion']==read(dest/'Info.plist')['CFBundleVersion']
        shutil.copyfile(EXT/'LocalDevVPN-LICENSE.txt',dest/'LocalDevVPN-LICENSE.txt')
        sign(dest,tunnel,ent(tunnel),True)
        validate(dest,base,True)
    sign(app,source,{**base,**(GRANT if embedded else {})},False)
    assert ent(app)==({**base,**GRANT} if embedded else base)
    assert (app/'PlugIns'/tunnel.name).is_dir()==embedded
    if embedded:validate(app,base)
    command('codesign','--verify','--deep','--strict',app)
