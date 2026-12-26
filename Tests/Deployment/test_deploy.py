"""Offline fixture-only tests. No Apple account, profile directory or hardware."""
import hashlib,plistlib,sys,tempfile,unittest,zipfile
from pathlib import Path
from datetime import datetime,timedelta,timezone
sys.path.insert(0,str(Path(__file__).resolve().parents[2]/'Tools/Deploy/gladios-deploy/scripts'))
import deploy as d

HOST='org.example.player'
KEY="dev"
def profile(suffix='',*,network=False,memory=False,team='one',prefix='t',bundle=None,cert=KEY,chain=True):
    caps={}
    if chain:caps['keychain-access-groups']=[prefix+'.*']
    if network:caps[d.VPN]=[d.PACKET]
    if memory:caps.update({k:True for k in d.MEMORY})
    return d.Profile(Path('fixture'),team,prefix,bundle or HOST+suffix,
                     datetime.now(timezone.utc)+timedelta(days=7),frozenset([cert]),caps)
def ready(**options):
    return [profile(network=True,memory=True,**options)]+[profile(s,network=f==d.TUNNEL,**options)
             for f,s in d.EXTENSIONS.items()]

class DeploymentTests(unittest.TestCase):
    def test_embedded(self):
        plan=d.choose(ready(),HOST)
        self.assertTrue(plan.native)
        self.assertEqual(len(plan.profiles),4)
        self.assertTrue(plan.report()['memoryLimit'] and plan.report()['extendedVA'])
        self.assertNotIn('keychain-access-groups',plan.profiles['.IDeckJIT'].grants(HOST+'.IDeckJIT',provider=True))
        self.assertEqual(plan.profiles[''].grants(HOST,main=True,provider=True)[d.VPN],[d.PACKET])

    def test_personal_team(self):
        p=d.choose([profile(bundle="org.example.*")],HOST)
        self.assertFalse(p.native)
        self.assertEqual(len(p.profiles),3)
        self.assertFalse(p.report()['memoryLimit'] or p.report()['extendedVA'])
        self.assertNotIn(d.VPN,p.profiles[''].grants(HOST,main=True))

    def test_missing_host_permission_or_extension(self):
        for profiles in (ready()[:-1],[profile(),*ready()[1:]],ready()[:-1]+[profile('.IDeckJIT')]):
            self.assertFalse(d.choose(profiles,HOST).native)
            with self.assertRaises(d.Problem):d.choose(profiles,HOST,'embedded')

    def test_same_identity_and_prefix_required(self):
        for options in ({'team':'two'},{'cert':'two'},{'prefix':'other'}):
            x=ready()
            x[1]=profile('.JITHelper',**options)
            with self.assertRaises(d.Problem):d.choose(x,HOST)
            self.assertFalse(d.choose(ready()[:-1]+[profile('.IDeckJIT',network=True,**options)],HOST).native)
        with self.assertRaises(d.Problem):d.choose([profile(chain=False),*ready()[1:]],HOST)

    def test_no_permission_regression(self):
        p=d.choose([profile(network=True),profile(memory=True),*ready()[1:]],HOST)
        self.assertFalse(p.native)
        self.assertTrue(p.report()['memoryLimit'] and p.report()['extendedVA'])
        self.assertFalse(d.choose(ready(),HOST,'companion').native)

    def test_team_ambiguity_and_wrong_device(self):
        options=ready()+ready(team='two')
        with self.assertRaises(d.Problem):d.choose(options,HOST)
        self.assertTrue(d.choose(options,HOST,team='two').native)
        now=datetime.now(timezone.utc)
        cert=b'no real identity'
        identities={hashlib.sha1(cert).hexdigest().upper()}
        doc=dict(TeamIdentifier=['ABC'],ApplicationIdentifierPrefix=['ABC'],DeveloperCertificates=[cert],
                 ProvisionedDevices=['DEMO'],ExpirationDate=now+timedelta(hours=1),
                 Entitlements={'application-identifier':'ABC.'+HOST,'com.apple.developer.team-identifier':'ABC',
                               'get-task-allow':True})
        read=lambda record,device='demo':d.Profile.from_payload(Path('fixture'),record,device,identities)
        self.assertIsNotNone(read(doc))
        self.assertIsNone(read(doc,'missing'))
        self.assertIsNone(read(dict(doc,ExpirationDate=now-timedelta(hours=1))))
        self.assertIsNone(read(dict(doc,Entitlements={**doc['Entitlements'],'get-task-allow':False})))

    def test_renames(self):
        data={'CFBundleIdentifier':HOST,'BGTaskSchedulerPermittedIdentifiers':[HOST+'.pair','vendor.other'],
              'CFBundleURLTypes':[{'CFBundleURLName':HOST,'CFBundleURLSchemes':['ideckjitreturn']}]}
        new=d.rename(data,HOST,d.BASE)
        self.assertEqual(new['BGTaskSchedulerPermittedIdentifiers'],[d.BASE+'.pair','vendor.other'])
        self.assertEqual(new['CFBundleURLTypes'][0]['CFBundleURLName'],d.BASE)
        self.assertEqual(new['CFBundleURLTypes'][0]['CFBundleURLSchemes'],['ideckjitreturn'])

    def test_both_layouts(self):
        with tempfile.TemporaryDirectory()as folder:
            base=Path(folder)
            file=base/'example.ipa'
            with zipfile.ZipFile(file,'w')as z:
                root='Payload/Madeira.app/'
                z.writestr(root+'Info.plist',plistlib.dumps({'CFBundleIdentifier':d.BASE}))
                for name,suffix in d.EXTENSIONS.items():
                    prefix=(d.KIT+'/Optional/' if name==d.TUNNEL else root+'PlugIns/')+name+'/'
                    z.writestr(prefix+name[:-6],b'fixture')
                    z.writestr(prefix+'Info.plist',plistlib.dumps({'CFBundleIdentifier':d.BASE+suffix}))
                z.writestr(d.KIT+'/gladios-deploy/scripts/deploy.py',b'not used')
            for native in [True,False]:
                path=base/str(native)
                app=d.extract(file,path,native)
                self.assertEqual((app/'PlugIns'/d.TUNNEL).exists(),native)
                self.assertFalse((path/d.KIT/'gladios-deploy').exists())

if __name__=='__main__':unittest.main()

