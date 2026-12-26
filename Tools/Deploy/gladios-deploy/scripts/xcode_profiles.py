"""Mac only. Xcode signs temporary empty targets, never installs them.

Team lookup is read-only. Registration requires auto --provision. Only use
Xcode's normal account UI and automatic development signing.
"""
import hashlib
import plistlib
import re
import shutil
import ssl
import subprocess
import sys

from device_check import Problem, require

LIMIT = "com.apple.developer.kernel.increased-memory-limit"
ADDRESS = "com.apple.developer.kernel.extended-virtual-addressing"
DEBUG = "com.apple.developer.kernel.increased-debugging-memory-limit"
NETWORK = "com.apple.developer.networking.networkextension"
TUNNEL = ["packet-tunnel-provider"]
FEATURES = {LIMIT: "IncreasedMemoryLimit", ADDRESS: "ExtendedVirtualAddressing",
            DEBUG: "IncreasedDebuggingMemoryLimit", NETWORK: "NetworkExtensions"}


def output(args, data=None):
    result = subprocess.run(args, input=data, capture_output=True, check=False)
    require(result.returncode == 0, "无法读取本机开发身份，请先在 Xcode 的 Accounts 中登录。")
    return result.stdout


def team_hints():
    """Xcode's optional cache helps select a team, never proves an entitlement."""
    personal, developer = set(), set()
    for domain in ("com.apple.dt.Xcode", "com.apple.dt.xcodebuild"):
        try:
            raw = output(["/usr/bin/defaults", "read", domain, "IDEProvisioningTeamByIdentifier"])
            groups = plistlib.loads(output(["/usr/bin/plutil", "-convert", "xml1", "-o", "-", "--", "-"], raw))
        except (Problem, OSError, ValueError, plistlib.InvalidFileException):
            continue
        for group in groups.values() if isinstance(groups, dict) else ():
            for item in group if isinstance(group, list) else ():
                if not isinstance(item, dict):
                    continue
                team, flag = item.get("teamID"), item.get("isFreeProvisioningTeam")
                if not isinstance(team, str) or not re.fullmatch(r"[A-Z0-9]{10}", team):
                    continue
                if flag is True or flag == "1":
                    personal.add(team)
                elif flag is False or flag == "0":
                    developer.add(team)
    return personal - developer, developer


def identity_teams():
    # The text in parentheses in an identity's common name can be a
    # developer ID. Use the team OU of the matching public certificate.
    identities = output(["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"])
    valid = set(re.findall(rb'\b([A-F0-9]{40}) "Apple Development:', identities))
    if not valid:
        return set()
    public = output(["/usr/bin/security", "find-certificate", "-a", "-p", "-c", "Apple Development:"])
    teams = set()
    for pem in re.findall(rb"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", public, re.S):
        der = ssl.PEM_cert_to_DER_cert(pem.decode("ascii"))
        if hashlib.sha1(der).hexdigest().upper().encode("ascii") not in valid:
            continue
        subject = output(["/usr/bin/openssl", "x509", "-noout", "-subject", "-nameopt", "RFC2253"], pem + b"\n")
        teams.update(re.findall(r"(?:^|,)OU=([A-Z0-9]{10})(?:,|$)", subject.decode()))
    return teams


def unique_team():
    teams = identity_teams()
    if not teams:
        personal, developer = team_hints()
        teams = personal | developer
    require(len(teams) == 1, "请在 Xcode 的 Apple Accounts 中登录。多个团队时请在本机指定 --team。")
    return teams.pop()


def managed_bundle(team):
    return "org.ideck.player.t" + team.lower()


def project(folder, bundle, team, rights):
    """A disposable app target requests a profile for just this identifier."""
    name = "IDeckProfile"
    x = folder / (name + ".xcodeproj")
    x.mkdir(parents=True)
    (folder / "main.m").write_text("int main(void) { return 0; }\n", encoding="ascii")
    (folder / "request.entitlements").write_bytes(plistlib.dumps(rights))
    settings = dict(PRODUCT_NAME=name, PRODUCT_BUNDLE_IDENTIFIER=bundle,
                    DEVELOPMENT_TEAM=team, CODE_SIGN_STYLE="Automatic", CODE_SIGN_IDENTITY="Apple Development",
                    CODE_SIGN_ENTITLEMENTS="request.entitlements", GENERATE_INFOPLIST_FILE="YES",
                    TARGETED_DEVICE_FAMILY="1,2", MARKETING_VERSION="1.0", CURRENT_PROJECT_VERSION="1",
                    ALWAYS_SEARCH_USER_PATHS="NO", INFOPLIST_KEY_UILaunchScreen_Generation="YES",
                    INFOPLIST_KEY_UISupportedInterfaceOrientations="UIInterfaceOrientationPortrait UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight UIInterfaceOrientationPortraitUpsideDown")
    objects = {}

    def add(kind, **values):
        ident = "%024X" % (len(objects) + 1)
        objects[ident] = dict(isa=kind, **values)
        return ident

    def config(values):
        build = add("XCBuildConfiguration", name="Debug", buildSettings=values)
        return add("XCConfigurationList", buildConfigurations=[build], defaultConfigurationIsVisible="0",
                   defaultConfigurationName="Debug")

    src = add("PBXFileReference", lastKnownFileType="sourcecode.c.objc", path="main.m", sourceTree="<group>")
    source = add("PBXSourcesBuildPhase", buildActionMask="2147483647",
                 files=[add("PBXBuildFile", fileRef=src)], runOnlyForDeploymentPostprocessing="0")
    app = add("PBXFileReference", explicitFileType="wrapper.application", path=name + ".app",
              sourceTree="BUILT_PRODUCTS_DIR")
    products = add("PBXGroup", children=[app], sourceTree="<group>", name="Products")
    group = add("PBXGroup", children=[src, products], sourceTree="<group>")
    target = add("PBXNativeTarget", name=name, productName=name, productReference=app,
                 productType="com.apple.product-type.application", buildConfigurationList=config(settings),
                 buildPhases=[source], buildRules=[], dependencies=[])
    attributes = dict(DevelopmentTeam=team, ProvisioningStyle="Automatic",
                      SystemCapabilities={"com.apple." + FEATURES[k]: {"enabled": "1"} for k in rights})
    root = add("PBXProject", attributes={"TargetAttributes": {target: attributes}},
               buildConfigurationList=config(dict(SDKROOT="iphoneos", IPHONEOS_DEPLOYMENT_TARGET="18.0",
                                                  COMPILER_INDEX_STORE_ENABLE="NO")),
               compatibilityVersion="Xcode 14.0", developmentRegion="en", hasScannedForEncodings="0",
               knownRegions=["en", "Base"], mainGroup=group, productRefGroup=products,
               targets=[target], projectDirPath="", projectRoot="")
    (x / "project.pbxproj").write_bytes(plistlib.dumps(
        dict(archiveVersion="1", objectVersion="56", objects=objects, classes={}, rootObject=root)))
    return x


def request_error(detail):
    """Keep Xcode's raw account, device and certificate diagnostics on the Mac."""
    text = detail.lower()
    if b"no accounts" in text or b"no account for team" in text or b"session has expired" in text:
        return "请在 Xcode › Settings › Apple Accounts 中登录并选定目标团队，再用 auto 检查已签发的文件。"
    if b"app id" in text and (b"maximum" in text or b"limit has been reached" in text):
        return "Apple 提示 App ID 额度已用完。请保留已有标识，等额度恢复后再继续，不要重复注册。"
    if b"user interaction is not allowed" in text or b"errsecinternalcomponent" in text:
        return "本机签名未完成。请检查钥匙串是否已解锁，并留意 codesign 的系统确认，然后先用 auto 复查。"
    if (b"increased memory limit" in text or LIMIT.encode() in text) and any(
            msg in text for msg in (b"doesn't support", b"doesn't include", b"not supported")):
        return "Xcode 报告提高内存上限能力不受支持或未获批，已停止申请。请核对目标团队和主程序授权。"
    return "Xcode 未能签发所需描述文件。请核对本机登录、设备信任、账号额度和能力授权。不会撤销证书。"


def request(folder, bundle, team, rights, udid):
    x = project(folder, bundle, team, rights)
    derived = folder / "Derived"
    cmd = ["/usr/bin/xcrun", "xcodebuild", "-quiet", "-project", x, "-scheme", x.stem,
           "-configuration", "Debug", "-destination", "id=" + udid, "-destination-timeout", "30",
           "-derivedDataPath", derived, "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration", "build"]
    try:
        result = subprocess.run(cmd, cwd=folder, capture_output=True, timeout=600, check=False)
    except subprocess.TimeoutExpired:
        raise Problem("Xcode 申请超时。先用 auto 检查是否已签发，不要重复注册。") from None
    profile = derived / "Build/Products/Debug-iphoneos" / (x.stem + ".app") / "embedded.mobileprovision"
    if result.returncode or not profile.is_file():
        raise Problem(request_error(result.stderr + result.stdout))
    return profile


def obtain(work, mode, device, bid, team, profiles, old, discover, *, personal_only=False, repair_memory=False):
    """Resume an interrupted personal install. Never switch IDs during renewal."""
    require(not personal_only or (team and mode != "embedded"),
            "仅普通账号模式需先选定 Personal Team，不能使用内置 VPN。")
    require(not repair_memory or (team and bid and old and old.get(LIMIT) is not True),
            "修复前须核实原安装确实缺少主程序内存授权。")
    team = team or unique_team()
    require(re.fullmatch(r"[A-Z0-9]{10}", team), "请检查本机 Xcode 团队。")
    generated = managed_bundle(team)
    bid = bid or generated
    require(bid == generated, "Xcode 自动管理仅适用于本工具的专用标识。其他标识请使用原有工具或现有描述文件。")
    if old:
        require(old.get("application-identifier") == team + "." + bid
                and old.get("com.apple.developer.team-identifier") == team
                and old.get("keychain-access-groups") == [team + "." + bid], "原安装身份与本机团队不一致。")
    dest = work / "profiles"
    dest.mkdir()
    print("Xcode 正在申请签名。若 Mac 弹出钥匙串确认，请本人核对 codesign 和开发证书后在本机操作。",
          file=sys.stderr, flush=True)
    # A cancelled keychain prompt can leave only the host or one helper
    # registered. Reuse exact, device-checked grants on this first install.
    reusable = {}
    if personal_only and not old:
        for suffix in ("", ".JITHelper", ".MemoryHost"):
            matches = [p for p in profiles if p.team == team and p.bundle == bid + suffix
                       and p.account == "personal" and (suffix or p.memory()[0] and p.keychain(bid))]
            if matches:
                reusable[suffix] = max(matches, key=lambda p: p.expiry)
        if len(reusable) == 3:
            reusable.clear()  # An explicit refresh of an already complete set.

    def issue(label, suffix, rights):
        cached = reusable.get(suffix)
        path = cached.path if cached else request(work / label, bid + suffix, team, rights, device.udid)
        copy = dest / (label + ".mobileprovision")
        shutil.copyfile(path, copy)
        items = [p for p in discover([dest], bid, device.udid)
                 if p.path == copy and p.bundle == bid + suffix and p.team == team]
        require(len(items) == 1, "Xcode 描述文件未通过本机证书、设备和团队检查。")
        require(not personal_only or items[0].account == "personal",
                "Apple 签发的描述文件没有通过个人团队核验，已停止申请，不会安装。")
        return items[0]

    # Preserve previous capabilities on renewal, even before fresh profiles are available.
    known = [p for p in profiles if p.team == team and p.bundle == bid]
    keep_vpn = TUNNEL[0] in (old.get(NETWORK) or ())
    advanced = any(old.get(k) is True for k in (ADDRESS, DEBUG)) or keep_vpn or any(
        p.account == "developer" for p in known)
    require(not personal_only or not advanced, "检测到开发者团队能力，已停止申请。")
    if repair_memory:
        # Request only the missing limit and previously held capabilities.
        # A repair must never register a new VPN extension or change accounts.
        require(mode == ("embedded" if keep_vpn else "companion"), "请保留原 VPN 通道。")
        rights = {LIMIT: True}
        rights.update({key: True for key in (ADDRESS, DEBUG) if old.get(key) is True})
        if keep_vpn:
            rights[NETWORK] = TUNNEL

        def matches(host):
            return (host.keychain(bid) and host.memory()[0] and
                    (ADDRESS not in rights or host.memory()[1]) and
                    (DEBUG not in rights or host.memory()[2]) and (not keep_vpn or host.network(bid)))

        valid = [p for p in profiles if p.team == team and p.prefix == team
                 and (not personal_only or p.account == "personal")]
        hosts = [p for p in valid if p.bundle == bid and matches(p)]
        if hosts:
            reusable[""] = max(hosts, key=lambda p: p.expiry)
        host = issue("memory", "", rights)
        require(host.prefix == team and matches(host),
                "主程序仍缺少提高内存上限或原有授权。已停止，不会覆盖现有安装。")
        common = host.identities
        helpers = [("jit", ".JITHelper", {}), ("memoryhost", ".MemoryHost", {})]
        if keep_vpn:
            helpers.append(("tunnel", ".IDeckJIT", {NETWORK: TUNNEL}))
        for label, suffix, grants in helpers:
            suitable = [p for p in valid if p.bundle == bid + suffix and p.identities & common
                        and (not grants or p.network(bid + suffix))]
            if suitable:
                reusable[suffix] = max(suitable, key=lambda p: p.expiry)
            helper = issue(label, suffix, grants)
            common = common & helper.identities
            require(common and helper.prefix == team and (not grants or helper.network(bid + suffix)),
                    "原助手缺少匹配的开发证书或授权，未继续修复。")
        return bid, team, discover([dest], bid, device.udid)
    if not advanced:
        initial = issue("memory", "", {LIMIT: True})
        require(initial.memory()[0], "Apple 未批准提高内存上限。请检查主程序授权，未继续注册助手。")
        advanced = initial.account == "developer"
    require(advanced or mode != "embedded", "普通账号无法使用内置网络扩展，请使用自动模式。")
    if advanced:
        rights = {LIMIT: True, ADDRESS: True, DEBUG: True}
        if mode != "companion":
            rights[NETWORK] = TUNNEL
        host = issue("developer", "", rights)
        # Some teams have only a subset of the capabilities. Keep whatever
        # was granted, but never discard an existing grant or a required VPN.
        require(host.memory()[0] and (not old.get(ADDRESS) or host.memory()[1])
                and (not old.get(DEBUG) or host.memory()[2]),
                "主程序未获内存增额或原有授权，已停止。请检查 Xcode 签发的描述文件。")
        provider = None
        if NETWORK in rights and host.network(bid):
            provider = issue("tunnel", ".IDeckJIT", {NETWORK: TUNNEL})
        if keep_vpn or mode == "embedded":
            require(provider and provider.network(bid + ".IDeckJIT"), "内置通道授权不完整，已停止。")
    issue("jit", ".JITHelper", {})
    issue("memoryhost", ".MemoryHost", {})
    return bid, team, discover([dest], bid, device.udid)
