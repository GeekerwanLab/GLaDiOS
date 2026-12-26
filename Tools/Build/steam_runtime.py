# SPDX-License-Identifier: GPL-3.0-only
"""Select the matching Steamworks VC++ set after Wine rebuilds its DLL links."""


def install(app, runtime):
    swift = app / 'VCRuntimeDownload.swift'
    bridge = app / 'WineProcessBridge.m'
    if swift.is_symlink() or bridge.is_symlink():
        raise ValueError("Unexpected runtime source link")
    code = swift.read_text()
    source = bridge.read_text()

    def change(old, new):
        nonlocal source
        if source.count(old) != 1:
            raise ValueError("Unrecognized Wine runtime setup: " + old[:60])
        source = source.replace(old, new)

    opt_in = '                const char *optList = getenv("MADEIRA_OPTIN_DLLS");'
    if source.index('[madeira-env] game') >= source.index(opt_in):
        raise ValueError("Game-side DLL settings must have been read before linking")
    change(opt_in, '''                extern int ideck_finalize_game_libraries(void);
                if (ideck_finalize_game_libraries())
                    dprintf(STDERR_FILENO, "[game-libraries] merged launch requirements with game profile\\n");
''' + opt_in)
    anchor = '// MARK: - Download'
    if code.count(anchor) != 1 or 'ideck_steam_runtime' in code:
        raise ValueError("Unrecognized Visual C++ installer")
    change('static void madeira_vcrt_arm64_version(NSString *bundle, NSString *support)',
           '''extern char *ideck_steam_runtime(const char *, const char *, const char *);
static void madeira_vcrt_arm64_version(NSString *bundle, NSString *support, NSString *selected)''')
    change('[madeira_vcruntime_dir(bundle, support) stringByAppendingPathComponent:@"vcruntime140.dll"]',
           '[(selected ?: madeira_vcruntime_dir(bundle, support)) stringByAppendingPathComponent:@"vcruntime140.dll"]')
    change('''            madeira_vcrt_arm64_version(bundlePath,
                             NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject);''',
           '''            NSString *deckRuntime = nil;
            const char *appID = getenv("MADEIRA_STEAM_HOST_APPID");
            if (!use_arm64ec && appID && !strcmp(appID, "4115450")) {
                NSString *cache = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
                if (cache.length && prefix.length && bundlePath.length) {
                    char *path = ideck_steam_runtime(prefix.fileSystemRepresentation, bundlePath.fileSystemRepresentation,
                                                     cache.fileSystemRepresentation);
                    if (path) {
                        deckRuntime = [NSString stringWithUTF8String:path];
                        free(path);
                        dprintf(STDERR_FILENO, "[ideck-vc] Steamworks VC++ x64 selected for this game\\n");
                    }
                }
            }
            madeira_vcrt_arm64_version(bundlePath,
                             NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject,
                             deckRuntime);''')
    swift.write_text(code.replace(anchor, (runtime / 'DeckSteamRuntime.swift').read_text() + '\n' + anchor))
    bridge.write_text(source)
