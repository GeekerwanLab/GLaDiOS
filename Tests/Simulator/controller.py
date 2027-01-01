#!/usr/bin/env python3
"""Exercise GLaDiOS controller navigation on a booted simulator. No real account or device."""
import argparse
import json
import os
import plistlib
import subprocess
import time
from pathlib import Path

APP_ID = "local.ideck.preview"
PAGES = ("accounts dock jit memory graphics appearance controls storage dotnet "
         "vcruntime gecko logs feedback recommended all developer updates about").split()
GAME = "steam.2358720"
PANEL = "game.panel.row."

def menus(add, language):
    """Walk actual entry points, including the return from each nested screen."""
    game = "-DeckOpenID "+GAME
    tab = {"quick": "", "settings": "rb wait ", "manage": "lb wait "}
    def options(name, page, steps, keys, end, portrait=False):
        add("options-"+name,"game.main","x wait "+tab[page]+"down "*steps+keys,flags=game,
            end=PANEL+end,portrait=portrait)

    add("card","home.recent."+GAME,"x wait",end="menu.item.play")
    add("hero-details","home.recent."+GAME,"right wait up right a wait x wait rb wait",
        flags="-DeckFactSample menus",end=PANEL+"group.display")
    add("card-return","home.recent."+GAME,"x wait down down a wait b wait",end="home.recent."+GAME)
    add("organize","game.organize","a wait down",flags=game,end="ideck.collection.name")
    uninstall = "up right right"
    add("uninstall-page","game.main",uninstall,flags=game,end="game.uninstall",portrait=True)
    add("uninstall-ask","game.main",uninstall+" a wait",flags="-DeckOpenID epic.lantern",end="game.ask.no")
    add("uninstall-cancel","game.main",uninstall+" a wait b wait",flags=game,end="game.uninstall",portrait=True)
    add("uninstall-default","game.main",uninstall+" a wait a wait",flags=game,end="game.uninstall")
    # Confirm only in the offline preview. Its actions record the game ID and never touch files.
    add("uninstall-confirm","home.details","a wait "+uninstall+" a wait right a wait",end="home.details")
    for sample in ("download", "unmanaged", "updating"):
        add("uninstall-hidden-"+sample,"game.main","noop",flags=game+" -DeckFactSample "+sample)
    add("uninstall-hidden-import","game.main","noop",flags="-DeckOpenID wc3",portrait=True)
    for scenario in ("checking", "download", "upload", "epic", "empty", "synced", "failed", "conflict", "off", "unsupported"):
        target = "-DeckOpenID epic.lantern" if scenario == "epic" else game
        add("saves-"+scenario,"game.main","wait",flags=target+" -DeckFactSample cloud-"+scenario,end="game.main",
            portrait=scenario in {"checking","download","empty","failed","off"})
    add("saves-play","game.main","a wait wait",flags=game+" -DeckFactSample cloud-download")
    add("saves-play-ready","game.main","a wait wait",flags=game+" -DeckFactSample cloud-synced",portrait=True)
    add("saves-play-off","game.main","a wait wait",flags=game+" -DeckFactSample cloud-off")
    add("saves-play-epic","game.main","a wait wait",flags="-DeckOpenID epic.lantern -DeckFactSample cloud-epic")
    add("saves-open","game.main","down a wait",flags=game+" -DeckFactSample cloud-download",end="game.panel.close")
    add("saves-close","game.cloud","a wait a wait",flags=game+" -DeckFactSample cloud-download",end="game.cloud")
    add("saves-back","game.cloud","a wait b wait",flags=game+" -DeckFactSample cloud-synced",end="game.cloud",portrait=True)
    add("saves-retry","game.cloud","a wait",flags=game+" -DeckFactSample cloud-failed",end=PANEL+"sync")
    add("saves-choose","game.cloud","a wait",flags=game+" -DeckFactSample cloud-conflict",end=PANEL+"sync")
    add("files","game.main","down down",flags=game,end="game.files")
    add("files-portrait","game.files","noop",flags=game,end="game.files",portrait=True)
    add("organize-return","game.organize","a wait b wait",flags=game,end="game.organize")
    options("quick","quick",0,"noop","quick.resolution",portrait=True)
    options("fps","quick",1,"a wait down a wait","quick.fps",portrait=True)
    options("fps-sync","quick",1,"a wait down a wait rb wait a wait down a wait b wait","fps",portrait=True)
    options("fps-back","quick",1,"a wait b wait","quick.fps")
    options("toggle","quick",5,"a wait a wait","quick.touch")
    options("upscaling","quick",3,"a wait","bcd-fx-mode",portrait=True)
    options("upscaling-wide","quick",3,"a wait","bcd-fx-mode")
    options("upscaling-back","quick",3,"a wait down a wait b wait b wait","quick.upscaling")
    options("upscaling-staged","quick",3,"a wait a wait "+"down "*4+"a wait down a wait","metalfx-upscale",portrait=True)
    options("upscaling-source","quick",3,"a wait a wait "+"down "*4+"a wait down down a wait b wait b wait","quick.upscaling")
    options("upscaling-sync","quick",3,"a wait down a wait down a wait b wait rb wait a wait "
            "down down down a wait down a wait b wait b wait","deck.options.upscaling",portrait=True)
    options("upscaling-resume","quick",3,"a wait down a wait down a wait up a wait "+"down "*3+"a wait "
            "a wait "+"up "*3+"a wait down a wait b wait","metalfx-upscale")
    options("upscaling-custom","quick",3,"a wait a wait "+"down "*7+"a wait "+"down "*3+"a wait b wait "
            "b wait","quick.upscaling",portrait=True)
    options("upscaling-temporal","quick",3,"a wait a wait "+"down "*6+"a wait b wait","quick.upscaling",portrait=True)
    options("upscaling-saved","quick",3,"a wait down a wait down a wait up a wait "+"down "*3+"a wait",
            "bcd-fx-mode",portrait=True)
    add("options-upscaling-choices","game.main","x wait down down down a wait a wait",
        flags=game,end="game.panel.choice.0",portrait=True)
    add("options-upscaling-global","game.main","x wait down down down a wait down a wait",
        flags=game+" -DeckFactSample global-fit",end="game.panel.choice.0",portrait=True)
    add("options-upscaling-global-off","game.main","x wait down down down a wait down a wait down a wait a wait",
        flags=game+" -DeckFactSample global-fit",end="game.panel.choice.1",portrait=True)
    add("options-upscaling-only","game.main","x wait down down down a wait b wait",
        flags=game+" -DeckFactSample custom",end=PANEL+"quick.upscaling",portrait=True)
    add("options-upscaling-auto","game.main","x wait down down down a wait",
        flags=game+" -DeckFactSample automatic",end=PANEL+"bcd-fx-mode")
    add("options-upscaling-unavailable","game.main","x wait down down down a wait",
        flags=game+" -DeckFactSample stale-xess",end=PANEL+"bcd-fx-mode",portrait=True)
    add("options-upscaling-reselect","game.main","x wait down down down a wait down down a wait down a wait",
        flags=game+" -DeckFactSample stale-xess",end=PANEL+"bcd-fx-source",portrait=True)
    add("options-cloud-off","game.main","x wait "+"down "*7+"a wait",
        flags=game+" -DeckFactSample cloud-off",end=PANEL+"cloudon",portrait=True)
    cloudStatus = "x wait lb wait a wait "+"down "*5+"a wait"
    add("options-cloud-unsupported","game.main",cloudStatus,
        flags=game+" -DeckFactSample cloud-unsupported",end="game.panel.back",portrait=True)
    add("options-cloud-return","game.main",cloudStatus+" b wait",
        flags=game+" -DeckFactSample cloud-unsupported",end=PANEL+"cloud",portrait=True)
    add("options-limited","game.main","x wait down a wait",flags=game+" -DeckFactSample limited-options",
        end=PANEL+"quick.touch",portrait=True)
    def game_search(name, query, keys, end, portrait=False, sample=None):
        flags = game + " -DeckGameQuery " + query
        if sample:
            flags += " -DeckFactSample " + sample
        add("options-find-"+name,"game.main","x wait y wait "+keys,flags=flags,
            end=end,portrait=portrait)
    game_search("fps","ＦＰＳ","down a wait b wait",PANEL+"find.fps",portrait=True)
    game_search("repair","修复","down a wait",PANEL+"repair")
    game_search("remove","卸载","down a wait",PANEL+"remove",portrait=True)
    game_search("remove-back","Uninstall","down a wait b wait",PANEL+"find.remove")
    add("options-find-same-tab","game.main","x wait lb wait y wait down a wait b wait b wait b wait",
        flags=game+" -DeckGameQuery Uninstall", end="game.main", portrait=True)
    game_search("mac-spatial-zh","空域超分","down a wait",PANEL+"deckMacSpatial",sample="mac-spatial")
    game_search("mac-spatial-en","upscaling","down a wait",PANEL+"deckMacSpatial",portrait=True,sample="mac-spatial")
    game_search("upscaling","upscaling" if language=="zh-Hans" else "超分","down a wait a wait b wait b wait",
                PANEL+"find.deck.options.upscaling",portrait=True)
    game_search("staged","two-stage" if language=="zh-Hans" else "分级超分","down a wait","game.panel.choice.0")
    game_search("staged-name","MetalFX分级超分","down a wait","game.panel.choice.0",portrait=True)
    game_search("temporal-api","DLSS" if language=="zh-Hans" else "XeSS","down a wait","game.panel.choice.0")
    game_search("legacy-upscaling","MetalFX进阶调节","down a wait",PANEL+"bcd-fx-mode")
    game_search("spatial","spatial" if language=="zh-Hans" else "纯空域超分","down a wait","game.panel.choice.0",portrait=True)
    game_search("spatial-name","MetalFX空域超分","down a wait","game.panel.choice.0")
    game_search("spatial-saved","纯空域超分","down a wait a wait b wait",PANEL+"find.metalfx-upscale",
                sample="automatic",portrait=True)
    game_search("staged-absent","DLSS","noop","game.panel.lookup",sample="custom")
    game_search("no-upscaling","超分","noop","game.panel.lookup",sample="limited-options")
    add("options-mac-quick","game.main","x wait a wait a wait",flags=game+" -DeckFactSample mac-spatial",
        end=PANEL+"quick.upscaling",portrait=True)
    add("options-mac-spatial","game.main","x wait rb wait a wait",flags=game+" -DeckFactSample mac-spatial",
        end=PANEL+"deckMacSpatial")
    game_search("folder","存档与文件","down a wait",PANEL+"group.saveplace",portrait=True)
    game_search("arrow","存档与文件","down a wait left wait a wait",PANEL+"find.folder.files",portrait=True)
    game_search("rename","改名","down a wait","game.panel.save",portrait=True)
    game_search("presets","预设","down a wait",PANEL+"latest",portrait=True)
    game_search("overlay","悬浮窗","down a wait b wait",PANEL+"find.deckBar",sample="detail-options")
    game_search("early-pad","预留玩家","down a wait","game.panel.choice.0",sample="detail-options")
    game_search("xbox","Xbox","down a wait","game.panel.choice.0",sample="xbox-options")
    game_search("full-pad","完整手柄" if language=="zh-Hans" else "Full","down a wait",
                "game.panel.choice.0",sample="xbox-options",portrait=True)
    game_search("native-pad","外接手柄" if language=="zh-Hans" else "Native","down a wait down down wait",
                "game.panel.choice.2",sample="native-pad-options",portrait=True)
    game_search("native-xbox","Xbox","down a wait","game.panel.choice.0",sample="native-pad-options")
    game_search("native-keys","外接手柄映射为键鼠" if language=="zh-Hans" else "gamepad",
                "down a wait down wait","game.panel.choice.1",sample="native-pad-options",portrait=True)
    game_search("pick-native","Xbox","down a wait down down a wait a wait","game.panel.choice.2",
                sample="native-pad-options",portrait=True)
    game_search("pick-keys","Xbox","down a wait down a wait a wait","game.panel.choice.1",sample="xbox-options")
    game_search("pick-xbox","Xbox","down a wait down down a wait a wait up up a wait a wait",
                "game.panel.choice.0",sample="native-pad-options")
    game_search("nested","滤镜与实时调节","down a wait",PANEL+"presentfx",sample="detail-options")
    game_search("performance","性能探索","down a wait",PANEL+"performance.enable",sample="tuning")
    game_search("performance-back","性能探索","down a wait b wait",PANEL+"find.tuning.performance",sample="tuning")
    game_search("performance-absent","性能探索","noop","game.panel.lookup")
    game_search("locked","resolution","down a wait a wait",PANEL+"resolution",sample="limited-options")
    game_search("unavailable","FPS","noop","game.panel.lookup",sample="limited-options")
    game_search("no-lut","LUT","noop","game.panel.lookup")
    game_search("back","FPS","down a wait b wait b wait",PANEL+"quick.resolution")
    game_search("empty","missingoption","noop","game.panel.lookup",portrait=True)
    add("options-find-return","game.main","x wait rb wait down y wait b wait",
        flags=game+" -DeckGameQuery 手柄",end=PANEL+"group.controls")
    for group, child in (("display","effects"),("controls","controller")):
        start = "x wait rb wait " + ("down " if group=="controls" else "") + "a wait "
        add("options-deep-"+group,"game.main",start+"down "*10+"a wait a wait b wait b wait",
            flags=game+" -DeckFactSample detail-options",end=PANEL+"deck.options."+child,portrait=group=="display")
    options("cycle","quick",7,"rb wait rb wait rb wait","quick.resolution")
    options("settings","settings",0,"noop","group.display",portrait=True)
    options("manage","manage",0,"noop","folder.files",portrait=True)
    options("display","settings",0,"a wait a wait b wait b wait","group.display")
    options("input","settings",4,"a wait a wait b wait b wait","folder.input")
    options("input-arrow","settings",4,"a wait a wait left wait a wait","group.aim",portrait=True)
    options("compatibility","settings",5,"a wait a wait b wait b wait","folder.compatibility",portrait=True)
    add("options-tuning-reopen","current","b a wait a",tab="game-wc3-tuning",gap=80)
    options("config-check","settings",5,"a wait "+"down "*5+"a wait down wait a wait wait wait a wait up wait b wait","config")
    options("config","settings",5,"a wait "+"down "*5+"a wait b wait","config")
    options("files","manage",0,"a wait","group.saveplace")
    options("management","manage",1,"a wait","group.library")
    options("support","manage",2,"a wait","group.help")
    options("recommended","settings",6,"a wait","latest")
    options("preset-cancel","settings",6,"a wait down a wait b wait","reset",portrait=True)
    tune_flags = game + " -DeckFactSample "
    panel = "a wait down a wait "
    tune = PANEL + "performance."
    add("tune-detail","game.tune","a wait",flags=tune_flags+"tuning",end=PANEL+"tuning",portrait=True)
    add("tune-panel","game.tune",panel,flags=tune_flags+"tuning",end=tune+"enable",portrait=True)
    add("tune-return","game.tune",panel+"b wait b wait",flags=tune_flags+"tuning",end="game.tune")
    add("tune-options","game.main","x wait rb wait "+"down "*5+"a wait "+"down "*5+panel+"b wait b wait",
        flags=tune_flags+"tuning",end=PANEL+"tuning")
    add("tune-enable","game.tune",panel+"a wait down right a down right a wait",
        flags=tune_flags+"tuningEmpty",end=tune+"source.scene",portrait=True)
    add("tune-ask","game.tune",panel+"down "*8+"a wait",flags=tune_flags+"tuningAsk",end=tune+"approve")
    add("tune-replaced","game.tune",panel,flags=tune_flags+"tuningReplaced",end=tune+"enable",portrait=True)
    add("tune-pause","game.tune",panel+"down "*7+"a wait a wait",flags=tune_flags+"tuning",end=tune+"hold")
    add("tune-undo","game.tune",panel+"down "*6+"a wait",flags=tune_flags+"tuning",end=tune+"hold")
    add("tune-confirm","game.tune",panel+"down down right a wait down a wait",
        flags=tune_flags+"tuning",end=tune+"goal.speed",portrait=True)
    add("tune-history","game.tune",panel+"down "*14+"a wait down down a wait down wait",
        flags=tune_flags+"tuning",end=tune+"compared",portrait=True)
    # One accepted ordinary option, four more queued. Selecting a FEX
    # experiment pauses that queue and must not approve an enabled launch.
    fex = panel + "down "*11 + "a wait "
    add("tune-fex-list","game.tune",fex,flags=tune_flags+"tuningFEX",end=tune+"options")
    add("tune-fex32-list","game.tune",fex,flags=tune_flags+"tuningFEX32",end=tune+"options")
    add("tune-fex-select","game.tune",fex+"down "*5+"a wait",
        flags=tune_flags+"tuningFEX",end=tune+"enable")
    add("tune-fex-cancel","game.tune",fex+"down "*6+"a wait down down a wait",
        flags=tune_flags+"tuningFEX32",end=tune+"enable")
    add("tune-search","current","noop",flags="-DeckSettings YES -DeckDirectoryQuery 自动优化",end="settings.list.logs")
    add("tune-search-en","current","noop",flags="-DeckSettings YES -DeckDirectoryQuery Auto-Tune",end="settings.list.logs")
    confirm="x wait lb wait "+"down "*3+"a wait"
    add("options-confirm","game.main",confirm,flags=game,end="game.ask.no",portrait=True)
    # Keep values readable on paper and the title visible on the dark confirmation card.
    paper=game+" -bcd.interface.edition YES -bcd.interface.arcade.dark NO -bcd.appearance.useEditionPalette YES"
    add("options-paper","game.main","x wait "+"down "*7+"wait",flags=paper,end=PANEL+"cloud",portrait=True)
    add("options-confirm-paper","game.main",confirm,flags=paper,end="game.ask.no")
    options("remove","manage",3,"a wait b wait","remove")
    add("folder-close","game.main","x wait rb wait "+"down "*4+"a wait b wait b wait",flags=game,end="game.main")
    def extended(name,steps,keys,end,page="settings"):
        add("extended-"+name,"game.main","x wait "+tab[page]+"down "*steps+keys,
            flags=game+" -DeckFactSample menus",end=PANEL+end)
    extended("common",0,"noop","group.display")
    extended("launch",3,"a wait","group.launch")
    extended("return",3,"a wait down a wait b wait b wait","folder.launch")
    extended("compatibility",5,"a wait","group.direct3d")
    components="a wait down down a wait down a wait b wait"
    extended("components",5,components,"setup.components")
    extended("windows-return",5,components+" b wait b wait","folder.compatibility")
    extended("saves",0,"a wait","group.saveplace","manage")
    extended("management",1,"a wait","group.library","manage")

    add("quick-pair","current","a wait wait",flags="-DeckQuick YES -DeckJITOff YES -DeckUnpaired YES",end="settings.list.jit")
    add("quick-return","home.continue."+GAME,"up "+"right "*5+"a wait b wait",end="deck.header.quick")
    add("library-row","library.game."+GAME,"up up right right a wait b wait","library",end="library.tools")
    add("collection-new","library.tools","a wait "+"down "*4+"a wait wait b wait","library",end="library.tools")
    launcher="a wait "+"down "*6+"a wait wait"
    add("launcher","library.tools",launcher,"library",end="library.launcher.install",portrait=True)
    add("launcher-return","library.tools",launcher+" b wait","library",end="library.tools")
    add("library-scope","library.scope.type.installed","a wait down up","library",end="library.scope.type.installed")
    add("library-mac","library.scope.type.pinned","right a wait down a wait b wait up","library",
        end="library.scope.type.nativeMac",portrait=True)
    add("library-mac-list","library.scope.type.nativeMac","a wait down down down down wait","library",
        "-DeckMacStores YES -ideck.library.list YES")
    add("library-mac-search","library.scope.type.nativeMac","a wait down","library",
        "-DeckMacStores YES -DeckSearch 星际探险","library.game.gog.901",portrait=True)
    add("library-mac-empty","library.scope.type.nativeMac","a wait","library",
        "-BCDEmpty YES","library.scope.type.nativeMac",portrait=True)
    add("library-sort","library.filter","a wait down a "+"down "*4+"a "+"down "*12+"a wait",
        "library",end="deck.filter.sort.title")
    add("library-search-empty","library.scope.type.pinned","a wait","library",
        "-DeckSearch nomatch12345","library.scope.type.pinned",portrait=True)
    add("library-installed-only","library.scope.type.pinned",
        "a wait up a wait "+"down "*5+"a wait "+"down "*10+"wait b wait down down a wait up up a wait",
        "library","-DeckSearch nomatch12345","deck.filter.sort.recent",portrait=True)
    add("library-no-history","library.scope.type.installed",
        "a wait up right a wait "+"down "*4+"a down a wait b wait down down wait",
        "library","-DeckHistorySample YES","library.game.local.night",portrait=True)
    add("library-no-history-recover","library.scope.type.installed",
        "a wait up a wait "+"down "*5+"a wait b wait down down wait a wait",
        "library","-DeckSearch 2358720","library.game."+GAME,portrait=True)
    add("library-search","library.game."+GAME,"y wait b wait","library",end="library.scope.type.all")
    add("library-search-portrait","library.scope.type.installed","a y wait b wait down up","library",
        end="library.scope.type.installed",portrait=True)
    add("library-last","library.scope.type.all","right "*6+"wait","library",
        end="library.scope.type.needsAttention",portrait=True)
    add("library-repeat","library.scope.type.all","right "*6+"wait","library",
        end="library.scope.type.needsAttention",portrait=True,gap=95)
    add("library-return-first","library.scope.type.all","right "*6+"wait "+"left "*6+"wait","library",
        end="library.scope.type.all",portrait=True,gap=95)
    add("library-reverse","library.scope.type.all","right "*6+"left "*6+"wait","library",
        end="library.scope.type.all",portrait=True,gap=95)
    add("library-repeat-empty","library.scope.type.all","right "*5+"wait","library",
        "-BCDEmpty YES","library.scope.type.downloading",portrait=True,gap=95)
    # Supply data in the launch argument domain only. A held direction
    # reaches the middle folder, hits the end twice and immediately reverses.
    names = (("合作游戏","稍后再玩","特别喜欢的本地多人游戏和周末联机准备一起打通的合作游戏合集")
             if language=="zh-Hans" else ("Co-op","Games for Later","Weekend Multiplayer With Friends"))
    folders = [{"id": key, "name": title, "games": []}
               for key,title in zip(("coop","later","weekend"),names)]
    sample = json.dumps({"favorites": [], "folders": folders}).encode().hex()
    add("library-repeat-folders","library.scope.type.all","right "*8+"wait right right left left wait right right wait",
        "library","-ideck.collections.v1 <"+sample+">","library.scope.folder.weekend",portrait=True,gap=120)
    add("library-empty","library.search","down down a wait",flags="-DeckSearch nomatch12345",
        end="library.game."+GAME,portrait=True)
    add("library-portrait","library.game."+GAME,"up up right a wait b wait","library",end="library.filter",portrait=True)
    add("shop-return","store.search","b wait","store","-DeckShopSynthetic YES -DeckShopTerm test","store.search")
    add("shop-categories","store.category.top_sellers","right right right wait","store","-DeckShopSynthetic YES",
        "store.category.coming_soon",portrait=True)
    for portrait, suffix in ((False,"wide"),(True,"portrait")):
        add("download-jump-"+suffix,"downloads.storage","left a wait left a wait","downloads",
            "-DeckInterruptedDownloads YES","downloads.steam.8",portrait=portrait,gap=350)
    for choice, moves, end in (("failed", 1, "steam.57"), ("paused", 2, "steam.8"), ("active", 3, "steam.1")):
        add("download-filter-"+choice,"downloads.storage","right a wait "+"down "*moves+"a wait down wait",
            "downloads","-DeckInterruptedDownloads YES","downloads."+end,portrait=choice!="paused",gap=350)
    add("download-filter-clear","downloads.storage","right a wait down a wait down left a wait left a wait",
        "downloads","-DeckInterruptedDownloads YES","downloads.steam.57",gap=350)
    add("download-filter-empty","downloads.storage","right a wait down down a wait down wait resume-sample wait",
        "downloads","-DeckInterruptedDownloads YES","downloads.clear",portrait=True,gap=350)
    add("download-cancel","downloads.storage","down right a wait b wait","downloads")
    add("directory","settings.list.memory","rb rb rb lb",section="memory",end="settings.list.logs")
    add("directory-first","current","noop",flags="-DeckSettings YES",end="settings.list.graphics",portrait=True)
    add("directory-more","current","rb wait",flags="-DeckSettings YES",end="settings.list.recommended",portrait=True)
    add("directory-support","current","lb wait",flags="-DeckSettings YES",end="settings.list.logs",portrait=True)
    add("directory-help","current","b wait",flags="-DeckSettings YES -DeckDirectoryQuery 日志与诊断",end="settings.list.logs",portrait=True)
    add("directory-runtime","current","b wait",flags="-DeckSettings YES -DeckDirectoryQuery C++",end="settings.list.vcruntime")
    add("directory-jit","current","noop",flags="-DeckSettings YES -DeckDirectoryQuery JIT",end="settings.list.jit")
    add("directory-tuning","current","a wait",flags="-DeckSettings YES -DeckDirectoryQuery Auto-Tune",
        end="settings.logs.autotune",portrait=True)
    for case, query, target in (("overlay","悬浮窗","controls.deckBar"),("menu","in-game","controls.deckBar"),
                                ("touch","触控","controls.touch"),("opacity","opacity","controls.opacity"),
                                ("controller","controller","controls.controller-screen"),("controllers","controllers","controls.controller-screen"),
                                ("gamepad","手柄","controls.controller-screen"),("virtual","虚拟手柄","controls.touch"),
                                ("edit","编辑布局","controls.edit"),("backup","存档备份","storage.backup"),
                                ("restore","restore","storage.restore"),("export","导出日志","logs.export"),
                                ("photos","screenshots","logs.shotphotos"),("live","实时日志","logs.live"),
                                ("metalfx","MetalFX","graphics.metalfx"),("running","后台","memory.background-game")):
        add("directory-"+case,"current","a wait",flags="-DeckSettings YES -DeckDirectoryQuery "+query,
            end="settings."+target, portrait=case in ("overlay","backup","photos","edit","running"))
    add("directory-overrides","current","a wait",flags="-DeckSettings YES -DeckDirectoryQuery 仅看已设置",
        end="settings.all.overrides")
    add("directory-fps","current","a wait",flags="-DeckSettings YES -DeckDirectoryQuery FPS",
        end="settings.graphics.frame-cap",portrait=True)
    add("directory-effects","current","a wait down wait",flags="-DeckSettings YES -DeckDirectoryQuery LUT",
        end="settings.graphics.postfx-preset")
    add("directory-effects-portrait","current","a wait down wait",flags="-DeckSettings YES -DeckDirectoryQuery 滤镜",
        end="settings.graphics.postfx-preset",portrait=True)
    for topic, page, first in (("rendering","graphics","d3d9"),("effects","graphics","postfx-preset"),
                               ("lossless","graphics","lossless-download"),("pointer","controls","pointer"),
                               ("controller","controls","controller-api"),("mouse","controls","mouse-speed"),
                               ("allocation","memory","pool"),("logAccess","logs","live-keep-key"),
                               ("diagnostics","logs","extended"),("layouts","controls","new-layout")):
        prefix = "settings."+page+"."
        add("expand-"+topic,prefix+"expand."+topic,"a wait down wait",section=page,
            end=prefix+first,portrait=topic in ("controller","pointer","effects"))
    add("collapse-effects","settings.graphics.expand.effects","a wait down up a wait down wait",section="graphics",
        end="settings.graphics.expand.lossless")
    add("directory-vpn","current","noop",flags="-DeckSettings YES -DeckDirectoryQuery ｖｐｎ",end="settings.list.jit")
    add("directory-zh","current","noop",flags="-DeckSettings YES -DeckDirectoryQuery 内存与性能",end="settings.list.memory")
    add("directory-en","current","noop",flags="-DeckSettings YES -DeckDirectoryQuery Performance",end="settings.list.memory")
    add("directory-bar","current","noop",flags="-DeckSettings YES -DeckDirectoryQuery 悬浮栏",end="settings.list.controls")
    add("directory-pointer","current","noop",flags="-DeckSettings YES -DeckDirectoryQuery RTS",end="settings.list.controls")
    add("directory-novel","current","noop",flags="-DeckSettings YES -DeckDirectoryQuery 视觉小说",end="settings.list.controls")
    add("directory-pointer-open","current","a wait",flags="-DeckSettings YES -DeckDirectoryQuery RTS",
        end="settings.controls.expand.pointer",portrait=True)
    add("directory-novel-open","current","a wait",flags="-DeckSettings YES -DeckDirectoryQuery 视觉小说",
        end="settings.controls.expand.pointer",portrait=True)
    add("directory-empty","settings.directory.search","down wait",flags="-DeckSettings YES -DeckDirectoryQuery developer",
        end="settings.directory.advanced")
    add("directory-advanced","settings.directory.search","down a wait",flags="-DeckSettings YES -DeckDirectoryQuery DXVK",
        end="settings.all.search")
    add("directory-search","settings.list.controls","y wait b wait",section="controls",end="settings.list.controls")
    readout="right "+"down "*5+"a wait "
    add("directory-readout","settings.list.developer",readout+"down b wait",
        section="developer",end="settings.developer.readout",portrait=True)
    add("directory-players","settings.list.developer",readout+"down down wait",
        section="developer",end="controllers.players.0.assign",portrait=True)
    add("directory-players-wide","settings.list.developer",readout+"down "*13+"wait up wait",
        section="developer",end="controllers.players.reset")
    add("directory-return","settings.list.graphics","rb a wait b wait",flags="-DeckSettings YES",
        end="settings.list.recommended",portrait=True)
    for portrait, suffix in ((False, "wide"), (True, "portrait")):
        add("directory-language-back-"+suffix,"settings.directory.search","up wait b wait",
            flags="-DeckSettings YES -DeckDirectoryQuery dxvk",end="settings.list.graphics",portrait=portrait)
    add("directory-clear","current","b wait",flags="-DeckSettings YES -DeckDirectoryQuery 帧率",
        end="settings.list.graphics")

def check_menu(name,report,ids):
    actions=set(report["actions"])
    def targets(prefix):
        return {key[len(prefix):] for key in actions if key.startswith(prefix)}

    if name.startswith("uninstall-"):
        hidden = name.startswith("uninstall-hidden-")
        confirm = name == "uninstall-confirm"
        if confirm:
            # Enter through Home so the dismissed page has a real return target.
            verify(ids[2] == "game.main" and "game.uninstall" not in actions, ids)
        else:
            verify("game.favorite" in report["initial"], name)
            verify(("game.uninstall" in report["initial"]) == (not hidden), name)
        if not hidden:
            start = 3 if confirm else 1
            verify(ids[start:start+3] == ["game.back", "game.favorite", "game.uninstall"], ids)
            verify(not any(key.startswith("game.panel.") for key in ids), ids)
            if name != "uninstall-page":
                verify(ids[start+4] == "game.ask.no" and ("game.ask.yes" in ids) == confirm, ids)
        writes = []
        for i, step in enumerate(report["steps"]):
            if confirm and i > 0 and ids[i-1] == "game.ask.yes" and step["key"] == "a":
                writes = ["uninstall=" + GAME]
            verify(step["gameWrites"] == writes, (name, step))
        verify(bool(writes) == confirm, name)
    if name.startswith("saves-"):
        verify(("game.cloud" in report["initial"]) == (name not in {"saves-off", "saves-play-off", "saves-unsupported"}), name)
        if name=="saves-open": verify(ids[1]=="game.cloud" and PANEL+"sync" in actions,ids)
        if name.startswith("saves-play"):
            expected = {"saves-play":(GAME,7/12), "saves-play-ready":(GAME,None),
                        "saves-play-epic":("epic.lantern",.75), "saves-play-off":(None,None)}
            verify((report.get("cloudGame"),report.get("cloudProgress")) == expected[name],name)
            verify("game.main" not in actions,actions)
        if name=="saves-close": verify("game.panel.close" in ids and "game.panel.back" not in ids,ids)
        if name=="saves-back": verify(PANEL+"sync" in ids and PANEL+"cloud" not in ids,ids)
        if name=="saves-choose": verify(PANEL+"cloudwins" in actions and PANEL+"devicewins" in actions,actions)
    if name.startswith(("options-", "extended-", "saves-")) or name=="game-options":
        writes = report["steps"][-1]["gameWrites"]
        expected = {"options-fps":["fps=0"], "options-fps-sync":["fps=0"],
                    "options-upscaling-staged":["bcd-fx-mode=balanced"],
                    "options-upscaling-source":["bcd-fx-mode=balanced"],
                    "options-upscaling-sync":["metalfx-upscale=fit"],
                    "options-upscaling-resume":["metalfx-upscale=fit","bcd-fx-mode=balanced","bcd-fx-mode="],
                    "options-upscaling-global-off":["metalfx-upscale=1"],
                    "options-upscaling-custom":["bcd-fx-mode=custom"],
                    "options-upscaling-temporal":["bcd-fx-mode=temporal"],
                    "options-upscaling-saved":["metalfx-upscale=fit","bcd-fx-mode=balanced"],
                    "options-upscaling-reselect":["bcd-fx-source=native"],
                    "options-mac-quick":["deckMacSpatial=1","deckMacSpatial=0"],
                    "options-toggle":["touch=1","touch=0"],
                    "options-find-pick-native":["deckMacPadKeys=native"],
                    "options-find-pick-keys":["deckMacPadKeys=1"],
                    "options-find-pick-xbox":["deckMacPadKeys=native","deckMacPadKeys=0"]}.get(name, [])
        verify(writes==expected,(name,"unexpected writes",writes))

    if name=="quick":
        rows=targets("deck.quick.")
        verify({"jit","import"} <= rows <= {"jit","import","return","desktop","cloud"},rows)
    elif name=="tools":
        rows=targets("deck.tools.")
        verify({"import","refresh","new"} <= rows and not rows & {"view","shop"},rows)
    elif name=="card":
        verify(targets("menu.item.")=={"play","page","deck.favorite","deck.arrange"},actions)
    elif name=="hero-details":
        # Only the first title gets a launch folder. The second keeps Start at the root.
        second="steam.1044620"
        verify(ids[1:5]==["home.recent."+second]*2+["home.continue."+second,"home.details"] and ids[6]=="game.main",ids)
        rows=targets(PANEL)
        verify("group.start" in rows and "folder.launch" not in rows,rows)
    elif name=="organize":
        verify("ideck.collection.favorite" not in actions,actions)
    elif name in ("game-options","options-quick","options-cycle","options-toggle","options-fps","options-fps-back"):
        rows=targets(PANEL)
        verify(rows=={"quick.resolution","quick.fps","quick.framegen","quick.upscaling","quick.hud",
                      "quick.touch","quick.sound.volume","cloud"},rows)
        if name.startswith("options-fps"):
            verify(any(key.startswith("game.panel.choice.") for key in ids),ids)
        if name=="options-cycle":
            verify(PANEL+"group.display" in ids and PANEL+"folder.files" in ids,ids)
    elif name=="options-fps-sync":
        # The choice made from Quick must also be selected in Display.
        verify("game.panel.choice.2" in ids and ids.count("game.panel.choice.3")>=2,ids)
        verify("game.panel.choice.3" in ids[ids.index(PANEL+"fps")+1:],ids)
    elif name=="options-limited":
        verify(targets(PANEL)=={"quick.resolution","quick.touch","cloud"},actions)
    elif name.startswith("options-upscaling"):
        verify(PANEL+"quick.framegen" in ids and PANEL+"quick.upscaling" in ids,ids)
        if name in ("options-upscaling","options-upscaling-wide","options-upscaling-staged",
                    "options-upscaling-auto","options-upscaling-resume","options-upscaling-saved"):
            verify({"bcd-fx-mode","metalfx-upscale"} <= targets(PANEL),actions)
            frames=report["frames"]
            verify(frames[PANEL+"bcd-fx-mode"][1] < frames[PANEL+"metalfx-upscale"][1],frames)
        if name=="options-upscaling-only":
            verify("game.panel.choice.0" in ids and PANEL+"bcd-fx-mode" not in ids,ids)
        if name=="options-upscaling-unavailable":
            verify("bcd-fx-error" in targets(PANEL) and "bcd-fx-summary" not in targets(PANEL),actions)
        if name=="options-upscaling-reselect":
            verify("bcd-fx-error" not in targets(PANEL) and "bcd-fx-summary" in targets(PANEL),actions)
        if name=="options-upscaling-source":
            verify(PANEL+"bcd-fx-source" in ids,ids)
        if name=="options-upscaling-custom":
            verify(PANEL+"bcd-fx-input" in ids and "game.panel.save" in ids,ids)
        if name.startswith("options-upscaling-global"):
            verify(targets("game.panel.choice.")==set("01234"),actions)
        if name in ("options-upscaling-sync","options-upscaling-resume"):
            picks = [step["id"] for before,step in zip(report["steps"], report["steps"][1:])
                     if before["id"]==PANEL+"metalfx-upscale" and step["key"]=="a"]
            verify(picks==["game.panel.choice.0","game.panel.choice.1"],ids)
            if name=="options-upscaling-sync":
                verify(PANEL+"group.display" in ids and not {"bcd-fx-mode","metalfx-upscale"} & targets(PANEL),actions)
    elif name=="options-mac-quick":
        verify("quick.upscaling" in targets(PANEL) and not targets("game.panel.choice."),actions)
    elif name=="options-cloud-return":
        verify("game.panel.back" in ids and {PANEL+"backup",PANEL+"cloud"} <= set(actions),ids)
    elif name.startswith("options-cloud-"):
        verify(PANEL+"cloud" in ids and PANEL+"sync" not in actions,ids)
        verify((PANEL+"cloudon" in actions) == name.endswith("-off"),actions)
    elif name=="options-input-arrow":
        verify("game.panel.back" in ids and ids.count(PANEL+"group.aim")>=2,ids)
    elif name.startswith("options-find-"):
        verify("game.panel.lookup" in ids and "game.ask.no" not in ids,ids)
        if name in ("options-find-fps","options-find-back"):
            verify("game.panel.choice.2" in ids and ids.count(PANEL+"find.fps")>=2,ids)
        if name.startswith("options-find-performance"):
            initial = report["steps"][0].get("tuning")
            verify((initial is None) == name.endswith("-absent"), ids)
            verify(initial == report["steps"][-1].get("tuning"), ids)
        if name=="options-find-performance-back": verify(PANEL+"performance.enable" in ids,ids)
        if name in ("options-find-empty","options-find-unavailable","options-find-no-lut",
                    "options-find-performance-absent","options-find-staged-absent","options-find-no-upscaling"):
            verify(not targets(PANEL),actions)
        if name in ("options-find-xbox","options-find-full-pad","options-find-native-pad",
                    "options-find-native-xbox","options-find-native-keys"):
            verify(PANEL+"find.deckMacPadKeys" in ids, ids)
            count = 3 if name.startswith("options-find-native-") else 2
            verify(targets("game.panel.choice.") == {str(i) for i in range(count)}, actions)
        if name=="options-find-folder": verify(PANEL+"find.folder.files" in ids,ids)
        if name=="options-find-nested": verify(PANEL+"find.deck.options.effects" in ids,ids)
        if name=="options-find-upscaling": verify(PANEL+"bcd-fx-mode" in ids,ids)
        if name=="options-find-legacy-upscaling": verify(PANEL+"find.deck.options.upscaling" in ids,ids)
        if name in ("options-find-staged","options-find-staged-name","options-find-temporal-api"):
            verify(PANEL+"find.bcd-fx-mode" in ids,ids)
        if name in ("options-find-spatial","options-find-spatial-name"):
            verify(PANEL+"find.metalfx-upscale" in ids,ids)
        if name=="options-find-spatial-saved":
            verify(PANEL+"metalfx-upscale" in ids and not any(k.startswith("game.panel.choice.") for k in ids),ids)
        if name=="options-find-remove-back": verify(PANEL+"remove" in ids and ids.count(PANEL+"find.remove")>=2,ids)
        if name=="options-find-same-tab":
            verify(PANEL+"remove" in ids and ids.count(PANEL+"find.remove")>=2 and ids[-1]=="game.main",ids)
        if name=="options-find-arrow":
            verify("game.panel.back" in ids and ids.count(PANEL+"find.folder.files")>=2,ids)
        if name=="options-find-rename": verify(PANEL+"find.title" in ids,ids)
        if name=="options-find-presets": verify(PANEL+"find.recommended" in ids,ids)
        if name=="options-find-early-pad": verify(PANEL+"find.deckEarlyPad" in ids,ids)
        if name=="options-find-locked": verify(not any(key.startswith("game.panel.choice.") for key in ids),ids)
        if name.startswith("options-find-mac-spatial-"): verify(PANEL+"find.deckMacSpatial" in ids,ids)
    elif name=="options-mac-spatial":
        verify(PANEL+"group.display" in ids and PANEL+"deckMacSpatial" in ids,ids)
    elif name.startswith("options-deep-"):
        display = name=="options-deep-display"
        folded = "presentfx" if display else "env.MADEIRA_PAD_MODE"
        verify(ids.count(PANEL+folded)>=2 and PANEL+folded not in actions and "game.panel.choice.0" in ids,ids)
        expected = {"resolution","fps","framegen","deck.options.upscaling"} if display else {
            "touch","controller","hud","deck.options.touchLayout"}
        verify(expected <= targets(PANEL),actions)
    elif name in ("options-settings","options-display"):
        verify(targets(PANEL)=={"group.display","group.controls","group.start","group.sound",
                                "folder.input","folder.compatibility","recommended"},actions)
        if name=="options-display":
            verify(ids.count(PANEL+"resolution")>=2 and any("choice." in key for key in ids),ids)
    elif name=="options-manage":
        verify(targets(PANEL)=={"folder.files","folder.management","folder.support","remove"},actions)
    elif name=="options-input":
        verify(PANEL+"group.aim" in ids and PANEL+"aim-zone" in ids,ids)
    elif name=="options-compatibility":
        verify(PANEL+"group.direct3d" in ids and PANEL+"anisotropy" in ids,ids)
    elif name=="options-tuning-reopen":
        # Both pages focus "tuning". Only the wc3 detail offers to write the fix.
        verify(ids==[PANEL+"tuning"]*6,ids)
        verify(all(step["active"] for step in report["steps"]),ids)
        verify({"tuning","write"} <= targets(PANEL) and PANEL+"config" not in actions,actions)
    elif name=="options-files":
        verify({"backup","restore","repair","mods"} <= targets(PANEL),actions)
    elif name=="options-management":
        verify({"shortcut","group.library"} <= targets(PANEL) and "report" not in targets(PANEL),actions)
    elif name=="options-support":
        verify({"compatibility-reports","report","group.help"} == targets(PANEL),actions)
    elif name=="extended-common":
        verify("folder.launch" in targets(PANEL) and len(targets(PANEL))==7,actions)
    elif name=="extended-launch":
        verify(targets(PANEL)=={"group.launch","group.start"},actions)
    elif name=="extended-return":
        verify(ids.count(PANEL+"group.start")>=2 and PANEL+"group.launch" in ids,ids)
    elif name=="extended-compatibility":
        verify({"group.windows","group.desktop"} <= targets(PANEL) and "group.components" not in targets(PANEL),actions)
    elif name in ("extended-components","extended-windows-return"):
        verify(PANEL+"setup.dll.d3dx" in ids and ids.count(PANEL+"setup.components")>=2,ids)
        if name=="extended-windows-return":
            verify(ids.count(PANEL+"group.windows")>=2,ids)
    elif name=="extended-saves":
        verify({"group.savebackups","backup","restore"} <= targets(PANEL),actions)
    elif name=="extended-management":
        verify({"group.dlc","group.version"} <= targets(PANEL) and "group.help" not in targets(PANEL),actions)
    elif name=="options-recommended":
        verify("reset" in targets(PANEL),actions)
    elif name=="options-preset-cancel":
        verify(PANEL+"latest" in ids and "game.ask.no" in ids and "game.ask.yes" not in ids,ids)
    elif name=="options-config":
        verify("game.panel.save" in ids,ids)
    elif name=="options-config-check":
        steps=[s for s in report["steps"] if s["id"]=="game.panel.config.check" and s["key"]=="wait"]
        verify("game.panel.save" in ids and len(steps)==5,ids)
        before,opened,closed=(steps[i] for i in (0,3,4))
        visible(report,step=opened)
        verify(opened["frame"][3]>before["frame"][3]==closed["frame"][3],steps)
        returned=[s for s in report["steps"] if s["key"]=="up"]
        verify(len(returned)==1 and returned[0]["id"]=="game.panel.save",ids)
    elif name=="tune-replaced":
        shown=targets(PANEL+"performance.")
        verify({"enable","history","hold","restart"} <= shown,shown)
        verify(not {"approve","skip","options","kept","undo"}.intersection(shown),shown)
        verify(report["steps"][-1]["tuning"][3:]==["-","search","1"],report["steps"][-1])
    elif name=="tune-panel":
        verify({"performance.source.scene","performance.history","performance.share","performance.kept",
                "performance.options","performance.enable"} <= targets(PANEL), actions)
    elif name in ("tune-fex-list", "tune-fex32-list"):
        expected={"SCALAR","SIMD","BITFIELDS"}
        if name=="tune-fex-list":
            expected.update(["LEA","BRANCH_MOVES","SETCC"])
        verify(targets(PANEL+"performance.fex.")==expected, actions)
        verify(report["steps"][-1]["tuning"][4:]==["search","1","-","-"],report["steps"][-1])
    elif name in ("tune-fex-select", "tune-fex-cancel"):
        cancel=name=="tune-fex-cancel"
        option="SIMD" if cancel else "SCALAR"
        prefix=PANEL+"performance.fex."
        states=[s["tuning"][3:] for s in report["steps"]]
        selected=["-","held","1",option,"baseline"]
        verify(prefix+option in ids and selected in states, (ids,states))
        if cancel:
            verify(prefix+"cancel" in ids and states[-1]==["-","held","1","-","-"],(ids,states))
        else:
            verify(states[-1]==selected and targets(prefix)=={"cancel"}, (states,actions))
    elif name=="tune-enable":
        verify(report["steps"][-1]["tuning"][:3]==["on","speed","scene"],report["steps"][-1])
    elif name=="tune-ask":
        verify(report["steps"][-1]["tuning"][3]=="quiet",report["steps"][-1])
    elif name=="tune-pause":
        states=[s["tuning"][4] for s in report["steps"] if s["key"]=="a"]
        verify(states[-2:]==["held","search"],states)
    elif name=="tune-undo":
        verify(report["steps"][-1]["tuning"][-2:]==["held","0"],report["steps"][-1])
    elif name=="tune-confirm":
        verify(PANEL+"performance.cancel" in ids and report["steps"][-1]["tuning"][1]=="speed",ids)
        verify(report["steps"][-1]["tuning"][-1]=="0",report["steps"][-1])
    elif name=="options-remove":
        verify("game.ask.no" in ids and "game.ask.yes" not in ids,ids)
    elif name=="library-row":
        verify(ids[1:5]==["library.scope.type.all","library.view","library.filter","library.tools"],ids)
        verify("library.order" not in actions,actions)
    elif name=="collection-new":
        verify("deck.tools.new" in ids and "ideck.collection.name" in ids,ids)
    elif name in ("launcher","launcher-return"):
        verify("deck.tools.launcher.battlenet" in ids and "library.launcher.install" in ids,ids)
    elif name=="library-sort":
        verify("deck.filter.clear" in ids and "deck.filter.clear" not in actions,ids)
    elif name in ("library-last","library-repeat","library-return-first","library-reverse",
                  "library-repeat-empty","library-repeat-folders"):
        frames = report["initial"]
        chips = sorted((key for key in frames if key.startswith("library.scope.")), key=lambda key: frames[key][0])
        inset = frames[chips[0]][0]
        width = report["shellWidth"]
        trailing = frames[chips[-1]]
        end = min(trailing[0]+trailing[2], width-inset)
        index = 0
        for step in report["steps"]:
            if step["key"]=="right":
                index = min(index+1,len(chips)-1)
            elif step["key"]=="left":
                index = max(index-1,0)
            verify(step["id"]==chips[index],ids)
            if step["key"] not in ("wait","settled"):
                continue
            visible(report,step=step)
            x,_,w,_ = step["frame"]
            if index==0:
                verify(abs(x-inset)<=1,("leading inset",step["frame"],inset))
            elif index==len(chips)-1:
                verify(abs(x+w-end)<=1,("trailing inset",step["frame"],end))
    elif name=="library-search-empty":
        # The keyboard can move the tabs well above the screen's bottom edge.
        frames=report["frames"]
        verify({"library.empty","library.filter","library.search"} <= actions,actions)
        _,top,_,height=frames["library.search"]
        _,y,w,h=frames["library.empty"]
        footer=frames["deck.header.tab.library"][1]
        if report["viewport"][2]<500 or footer>top:
            verify(top+height<=y and w>=44 and h>=44 and y+h<=footer,
                   ("recovery action",frames["library.empty"],footer))
    elif name=="library-installed-only":
        waits=[s for s in report["steps"] if s["key"]=="wait"]
        verify([s["id"] for s in waits]==["library.scope.type.pinned","deck.filter.sort.recent",
                "deck.filter.installed","deck.filter.clear","library.filter","library.empty","deck.filter.sort.recent"],ids)
        verify("deck.filter.installed" in actions and "deck.filter.clear" not in actions,actions)
        visible(report,step=waits[2])
        visible(report,step=waits[3])
        visible(report,step=waits[5])
    elif name in ("library-no-history","library-no-history-recover"):
        waits=[s for s in report["steps"] if s["key"]=="wait"]
        expected=["library.scope.type.installed","deck.filter.sort.recent","deck.filter.history","library.filter"]
        if name=="library-no-history":
            expected+=["library.game.local.night"]
            verify("deck.filter.sort.size" in ids,ids)
            verify(targets("library.game.")=={"local.night","local.port"},actions)
        else:
            expected+=["library.empty","library.game."+GAME]
            verify({"library.search","library.clear","library.filter","library.cancel"} <= actions,actions)
            field,clear,cancel=(report["frames"]["library."+key] for key in ("search","clear","cancel"))
            # Keep a usable text field when the filter and Clear share its row.
            verify(field[2]>=field[3] and field[0]+field[2]<=clear[0]+1,(field,clear))
            verify(clear[0]+clear[2]<=cancel[0]+1 or clear[1]+clear[3]<=cancel[1]+1,(clear,cancel))
            visible(report,step=waits[4])
        verify([s["id"] for s in waits]==expected,ids)
        visible(report,step=waits[2])
    elif name=="library-mac":
        verify(ids[1]=="library.scope.type.nativeMac" and "game.main" in ids,ids)
        verify(ids[4]==ids[8]=="library.game.steam.620",ids)
        verify(targets("library.game.")=={"steam.620","steam.367520"},actions)
    elif name=="library-mac-list":
        # The lazy list may not have created the fourth row until we scroll.
        games=[s["id"] for s in report["steps"] if s["key"]=="down"]
        verify(set(games)=={"library.game."+s for s in ("steam.620","steam.367520","gog.901","epic.Forest")},games)
    elif name=="library-mac-search":
        verify(targets("library.game.")=={"gog.901"},actions)
        x,y,w,h=report["initial"]["deck.header.tab.downloads"]
        sx,sy,_,sh=report["initial"]["deck.header.search"]
        verify(x+w<=sx or y>=sy+sh or y+h<=sy,report["initial"])
        footer=report["frames"]["deck.header.tab.library"][1]
        _,y,_,h=report["frames"][ids[-1]]
        verify(footer<=y or y+h<=footer,report["frames"])
    elif name=="library-mac-empty":
        verify("library.empty" in actions and not targets("library.game."),actions)
    elif name=="library-empty":
        verify("library.empty" in ids,ids)
    elif name=="shop-return":
        verify("store.clear" in report["initial"] and not actions & {"store.clear","store.library","store.refresh"},actions)
    elif name.startswith("download-jump-"):
        path = report["steps"]
        verify([s["id"] for s in path if s["key"]=="left"] == ["downloads.attention"]*2,ids)
        stops = [s for s in path if s["key"]=="wait"]
        verify([s["id"] for s in stops] == ["downloads.steam.57","downloads.steam.8"],ids)
        for step in stops:
            visible(report,step=step)
    elif name.startswith("download-filter-"):
        scope = name.removeprefix("download-filter-")
        chosen = {"empty":"paused","clear":"failed"}.get(scope,scope)
        verify("menu.item.queue."+chosen in ids and ids[1]=="downloads.filter",ids)
        rows = {key for key in actions if key.startswith("downloads.steam.") and not key.endswith(".cancel")}
        expected = {"downloads.steam."+str(i) for i in range(1,61)}
        if scope=="clear":
            verify("downloads.clear" in ids and "downloads.attention" in actions and "downloads.clear" not in actions,ids)
        else:
            verify("downloads.clear" in actions and "downloads.attention" not in actions,actions)
            if scope=="active": expected -= {"downloads.steam.8","downloads.steam.57"}
            elif scope=="empty":
                verify("downloads.steam.8" in ids and "downloads.library" not in actions,ids)
                expected = set()
            else: expected = {"downloads.steam.8" if scope=="paused" else "downloads.steam.57"}
        verify(rows==expected,rows ^ expected)
        verify({key for key in actions if key.startswith("downloads.steam.") and key.endswith(".cancel")} ==
               {row+".cancel" for row in rows}, actions)
    elif name=="download-cancel":
        verify(ids[2].endswith(".cancel") and ids[3]=="menu.ask.no" and ids[-1]==ids[2],ids)
    elif name in ("directory","directory-support","directory-help"):
        if name=="directory":
            verify(ids[1:5]==["settings.list."+k for k in ("recommended","logs","graphics","logs")],ids)
        verify(targets("settings.list.")=={"logs","feedback","about","updates"},actions)
    elif name=="directory-first":
        verify(targets("settings.list.")=={"graphics","controls","memory","jit","accounts","storage"},actions)
    elif name in ("directory-more","directory-runtime"):
        verify(targets("settings.list.")=={"recommended","appearance","dock","dotnet","vcruntime","gecko","all"},actions)
    elif name in ("directory-vpn","directory-bar"):
        verify(targets("settings.list.")=={ids[-1].split(".")[-1]},actions)
    elif name=="directory-empty":
        verify(not targets("settings.list."),actions)
    elif name.startswith("directory-language-back-"):
        verify("settings.directory.language" in ids and "settings.list.graphics" in actions and
               "settings.directory.advanced" not in actions, ids)
    elif name=="directory-clear":
        verify(ids[0]=="settings.list.graphics" and "settings.list.accounts" in actions,ids)
    elif name.startswith("expand-"):
        verify(ids[-1] not in report["initial"] and ids[-1] in actions,(ids,actions))
    elif name=="collapse-effects":
        verify("settings.graphics.postfx-preset" in ids and "settings.graphics.postfx-preset" not in actions,ids)
    elif name.startswith("directory-effects"):
        verify("settings.graphics.expand.effects" in ids and "settings.graphics.d3d9" not in actions,ids)
    elif name=="directory-search":
        verify("settings.directory.search" in ids,ids)
    elif name=="directory-readout":
        verify("controllers.done" in ids and "controllers.watch" in ids,ids)
    elif name=="directory-players-wide":
        rows=[f"controllers.players.{i}.{key}" for i in range(4) for key in ("assign","rumble")]
        start=ids.index("controllers.watch")
        verify(ids[start+1:start+9]==rows and ids[start+9:start+12]==[
            "controllers.players.touch","controllers.players.reset","controllers.mapping"],ids)

def sim(*args):
    return subprocess.check_output(["xcrun","simctl",*map(str,args)],text=True,timeout=40).strip()

def verify(test, msg):
    if not test:
        raise AssertionError(msg)

def visible(report,bottom=0,step=None):
    _,_,width,height=report["viewport"]
    last=step if step is not None else report["steps"][-1]
    verify(last["active"] and last["frame"],("missing focus",last))
    x,y,w,h=last["frame"]
    verify(min(w,h)>0 and min(x,y)>=-1 and x+w<=width+1 and y+h<=height-bottom+1,
           ("clipped",last["id"],last["frame"],report["viewport"],bottom))

def check_advanced(name,report,ids):
    # The 1023 catalog in display order. A lazy row can lack a frame during
    # a scroll, but each move must still advance by exactly one key.
    keys=("apicensus arena arena-test background-cpu background-download background-gpu-gate "
          "background-run background-sound census ctx-frame d3d12 d3d9 desktop-size "
          "drive-gentle-writes dxmt").split()
    keys+=["env.BCD_"+k for k in ("AMAZON EA EPIC EPIC_CDN EPIC_CLOUD EPIC_CLOUD_AUTO_UPLOAD "
          "EPIC_HOST EPIC_HOST_START EPIC_INSTALL EPIC_SERVICES EPIC_SERVICES_DESKTOP "
          "EPIC_SIGNIN EPIC_TREE GOG GOG_DLC").split()]
    rows=["settings.all."+k for k in ("search","guide","overrides","reset-defaults")]
    rows+=["settings.all.key."+key for key in keys]
    path=report["steps"]
    for i,row in enumerate(rows,1):
        verify(ids[i]==row,("step",i,"expected",row,"got",ids[i]))
    inactive=[s["key"] for s in path if not s["active"]]
    if name=="advanced":
        verify(not inactive and ids[-1]==rows[-1] and ids[-1] in report["actions"],ids)
        return
    stop,touch,wake=path[len(rows)+1:len(rows)+4]
    visible(report,35,step=stop)
    verify(inactive==["touch"] and stop["id"]==touch["id"]==wake["id"]==rows[-1],"controller handoff")
    verify([s["id"] for s in path if s["key"]=="up"]==list(reversed(rows[:-1])),ids)
    verify(ids[-5:]==["settings.list.all","settings.list.logs"]+["settings.logs.export"]*3,ids)

def check_recommended(name,report,ids):
    prefix="settings.recommended."
    path=report["steps"]
    if name=="recommended-empty":
        # The first result can be recycled as we move back up. Epic has no match.
        expected="search filter rule.rdr2-other filter filter filter filter filter search filter filter"
        verify(ids[1:]==[prefix+k for k in expected.split()],ids)
        verify([s["key"] for s in path if s["editing"]]==["a","right","right"],"filter edit mode")
        verify(not any(k.startswith(prefix+"rule.") for k in report["actions"]),report["actions"])
        return
    if name=="recommended-filter":
        # The query matches two rules. Select Steam, touch, then wake the ring.
        down=[s["id"] for s in path if s["key"]=="down"]
        expected=("filter","rule.rdr2-other","filter","rule.rdr2-steam","rule.rdr2-steam")
        verify(down==[prefix+k for k in expected],down)
        verify([s["key"] for s in path if s["editing"]]==["a","right"],"filter edit mode")
        verify([s["key"] for s in path if not s["active"]]==["touch"],"controller handoff")
        return

    # BCDRecommendedSample in display order, including the letter boundaries.
    rules=("standard 1000xresist sample-0 sample-1 sample-2 sample-3 sample-4 bioshock-remastered-epic "
           "sample-5 sample-6 cyberpunk-2077 dark-souls-iii sample-7 sample-8").split()
    rows=[prefix+"search",prefix+"filter"]+[prefix+"rule."+rule for rule in rules]
    if name=="page-recommended":rows=rows[:11]
    for i,row in enumerate(rows,1):
        verify(ids[i]==row,("step",i,"expected",row,"got",ids[i]))
    if name=="recommended-return":
        initial=report["initial"].get(rows[-1])
        verify(not initial or initial[1]+initial[3]>report["viewport"][3],("expected offscreen rule",initial))
        waits=[s for s in path if s["key"]=="wait"]
        stops=[s["id"] for s in waits]
        verify(stops==[rows[-1],prefix+"back",prefix+"line.0",prefix+"line.1",rows[-1]],stops)
        for step in waits:visible(report,step=step)
        up=[s["id"] for s in path if s["key"]=="up"]
        verify(up==list(reversed(rows[:-1])),up)
    target=rows[0] if name=="recommended-return" else rows[-1]
    verify(ids[-1]==target and target in report["actions"],("expected active row",target,ids[-1]))

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app",type=Path,required=True)
    parser.add_argument("--device",required=True,help="UDID of a booted simulator")
    parser.add_argument("--out",required=True,type=Path,help="New directory for JSON and optional images")
    parser.add_argument("--sections",action="store_true",help="Also walk every default settings section")
    parser.add_argument("--screens",action="store_true")
    parser.add_argument("--portrait-sections",action="store_true",help="Walk the compact vertical forms and the developer page")
    parser.add_argument("--system-language",choices=("zh-Hans","en"),default="zh-Hans",
                        help="Set only the preview process language and locale, never the device.")
    parser.add_argument("--layouts",action="store_true",help="Include the top and end of settings pages")
    parser.add_argument("--menus",action="store_true",help="Check shortcuts, grouped options, search, back and cancellation")
    parser.add_argument("--only",help="Test name or comma-separated names")
    args=parser.parse_args()
    device=args.device
    booted=json.loads(sim("list","devices","booted","-j"))["devices"]
    verify(any(item['udid']==device for group in booted.values() for item in group),"Choose a booted simulator")
    verify(plistlib.loads((args.app/"Info.plist").read_bytes())["CFBundleIdentifier"]==APP_ID,"Preview app only")
    sim("install",device,args.app)
    file=Path(sim("get_app_container",device,APP_ID,"data"))/"Library/Caches/IDeckWalk.json"
    args.out.mkdir(mode=0o700,parents=True,exist_ok=False)
    tests=[]
    def add(name,seed,keys,tab="home",flags="",end=None,section=None,portrait=False,gap=None):
        tests.append((name,tab,seed,keys,flags,end,section,portrait,gap))

    add("home","home.recent."+GAME,"down",end="home.library")
    add("header","home.continue."+GAME,"up "+"right "*6,flags="-DeckBatteryTest unplugged",end="deck.header.settings")
    add("downloads","downloads.storage","down","downloads","-DeckNoDownloads YES","downloads.library")
    add("shop","store.game.1","right down","store","-DeckShopSynthetic YES","store.game.4")
    add("shop-links","store.game.1","up up right right up","store","-DeckShopSynthetic YES","deck.header.settings")
    add("shop-timeout","store.retry","right left","store","-DeckShopFailure timeout","store.retry")
    add("library","library.game."+GAME,"down "*5,"library","-DeckLongName YES")
    add("tools","library.filter","right a wait down","library",end="deck.tools.refresh")
    add("quick","current","down "*15,flags="-DeckQuick YES -DeckJITOff YES -DeckConfigured YES",end="deck.quick.import")
    add("filter","library.filter","a wait "+"down "*5+"a "+"down "*10,"library",end="deck.filter.clear")
    add("collection","game.main","y y down down down down down",flags="-DeckOpenID "+GAME,end="game.organize")
    add("star","game.main","up right",flags="-DeckOpenID "+GAME,end="game.favorite")
    for kind in ("download","custom","automatic"):
        add("facts-"+kind,"game.main","down "*7+"wait",flags="-DeckOpenID "+GAME+" -DeckFactSample "+kind,
            end="game.store",portrait=True)
    for kind in ("low","external","unknown"):
        add("install-"+kind,"game.main","down wait up wait",
            flags="-DeckOpenID "+GAME+" -DeckFactSample download -DeckSpaceSample "+kind,
            end="game.main",portrait=True)
    add("install-drive","game.main","down wait down wait",
        flags="-DeckOpenID "+GAME+" -DeckFactSample download -DeckSpaceSample low",
        portrait=True,gap=415)
    add("game-options","game.main","x wait "+"down "*7,flags="-DeckOpenID "+GAME,end=PANEL+"cloud")
    add("cpu","settings.memory.background-sound","up up up down down left",section="memory",end="settings.list.memory")
    add("edit","settings.memory.background-cpu","a right b left",section="memory",end="settings.list.memory")
    add("storage","settings.list.storage","right down down",section="storage",end="settings.storage.external-add")
    add("sidebar","settings.list.memory","down "*18,section="memory",end="settings.list.storage")
    add("advanced","settings.list.all","right "+"down "*33,section="all")
    add("portrait","current","right "+"down "*13,section="jit",portrait=True)
    prompts={"auto":("","连接并开启 JIT"),"manual":("-DeckManual YES","连接 VPN 并开启 JIT"),
             "unpaired":("-DeckUnpaired YES","查看配对步骤"),"conflict":("-DeckConflict YES","检查 VPN 连接")}
    if args.system_language=="en":
        titles=("Connect & Enable JIT","Connect VPN & Enable JIT","View Pairing Steps","Check VPN Connection")
        prompts={key:(value[0],title) for (key,value),title in zip(prompts.items(),titles)}
    add("language","settings.directory.search","up wait right wait right wait right wait down",
        end="settings.directory.search",section="memory")
    for mode,(flag,_) in prompts.items():
        add(mode,"settings.jit.enable","noop",flags="-DeckJITOff YES -DeckConfigured YES "+flag,section="jit")
    for name, keys in [("third-party-vpn","a wait down wait"), ("third-party-off","a wait a wait")]:
        add(name,"settings.jit.thirdParty",keys,flags="-DeckJITOff YES -DeckConflict YES",
            section="jit",portrait=True)
    add("cpu-left","settings.memory.background-cpu","left",section="memory",end="settings.list.memory")
    add("cpu-confirm","settings.memory.background-cpu","a right a left",section="memory",end="settings.list.memory")
    add("cpu-touch","settings.memory.background-cpu","a touch",section="memory")
    add("memory-start","current","down down down down a wait",portrait=True,end="ideck.memory.check",
        flags="-DeckMemoryStartup YES -DeckMemoryProfile unknown -ideck.memoryGuide.shownBuild previous")
    add("memory-granted","home.recent."+GAME,"down",end="home.library",
        flags="-DeckMemoryStartup YES -DeckMemoryProfile granted")
    # Walk from the default directory row so the controller scrolls Memory into view.
    memory_rows=["settings.list."+key for key in ("graphics","controls","memory")]
    open_memory="down "*(len(memory_rows)-1)+"wait right wait a wait "
    add("memory-guide","current",open_memory+"down a wait",
        flags="-DeckSettings YES -DeckMemoryProfile missing",end="ideck.memory.mac",portrait=True)
    add("memory-game","game.fix.memory","a wait down down a wait",
        flags="-DeckOpenID "+GAME+" -DeckMemoryProfile stripped",end="ideck.memory.windows")
    add("memory-back","current",open_memory+"down down down a wait b wait",
        flags="-DeckSettings YES -DeckMemoryProfile unknown",end="settings.memory.memoryGuide",gap=255)
    add("memory-quick","deck.quick.memory","a wait wait",flags="-DeckQuick YES -DeckMemoryProfile missing",
        end="settings.list.memory")
    add("play-bar","settings.controls.deckBar","a wait a wait down up",section="controls",end="settings.controls.deckBar")
    add("theme","settings.appearance.profile","noop",section="appearance",end="settings.appearance.profile")
    add("sleeves","library.game."+GAME,"noop","library","-DeckTestSleeves YES",end="library.game."+GAME)
    if args.menus:
        menus(add, args.system_language)
    if args.sections:
        for page in PAGES:
            add("page-"+page,"settings.list."+page,"right "+"down "*10,section=page)
        # Hold at the controller's repeat rate, hand off to touch, wake and change pages.
        add("advanced-return","settings.list.all","right "+"down "*33+"wait touch down "+"up "*33+
            "b rb right wait",section="all",gap=120)
        add("advanced-overrides","settings.list.all","right down down a wait down wait up a wait down",
            section="all",end="settings.all.reset-defaults",gap=255)
        # With a saved value equal to its default, Y removes the last match.
        # Reopening the full list must keep the original search intact.
        for vertical in (False,True):
            add("overrides-reset"+("-portrait" if vertical else ""), "settings.list.all",
                "right down down a wait down wait y wait down wait a wait down",
                flags="-DeckOptionQuery env.FEX_TSOENABLED", section="all", portrait=vertical,
                end="settings.all.key.env.FEX_TSOENABLED", gap=255)
        add("recommended-return","settings.list.recommended",
            "right "+"down "*15+"wait a wait down wait down wait b wait "+"up "*15,section="recommended")
        add("recommended-filter","settings.list.recommended","right down down up a right touch down down down",
            flags="-BCDSection recommended+q=rdr2",section="recommended",end="settings.recommended.rule.rdr2-steam")
        add("recommended-empty","settings.list.recommended","right down down up a right right down up down",
            flags="-BCDSection recommended+q=rdr2",section="recommended",end="settings.recommended.filter")
    if args.portrait_sections:
        for page in PAGES:
            add("vertical-"+page,"settings.list."+page,"right "+"down "*15,section=page,portrait=True)
    if args.layouts:
        for page in PAGES:
            add("start-"+page,"settings.list."+page,"right",section=page)
            if page in {"accounts","dock","jit","graphics","memory","appearance","controls","storage","feedback","logs"}:
                add("end-"+page,"settings.list."+page,"right "+"down "*24,section=page)
    if args.only:
        wanted=set(args.only.split(","))
        tests=[t for t in tests if t[0] in wanted]
        verify(len(tests)==len(wanted),"Unrecognized test")
    errors=[]
    for name,tab,seed,keys,flags,end,section,portrait,gap in tests:
        try:
            # Drop only the previous probe's result. Never accept an old file.
            file.unlink(missing_ok=True)
            if section:
                flags+=" -DeckSection "+section
            steps=keys.split()
            sim("launch","--terminate-running-process",device,APP_ID,"-BCDTab",tab,
                "-AppleLanguages","("+args.system_language+")","-AppleLocale",
                {"en":"en_US","zh-Hans":"zh_CN"}[args.system_language],"-BCDOrientation",
                "portrait" if portrait else "landscape","-DeckWalk",",".join(steps),
                "-DeckSeed",seed,"-DeckGap",str(gap or (144 if len(steps)>14 else 255)),*flags.split())
            until=time.monotonic()+23+len(steps)*.5
            while time.monotonic()<until:
                if file.exists():
                    report=json.loads(file.read_bytes())
                    if report.get("done"):break
                time.sleep(.16)
            else:
                raise RuntimeError("no completed trace")
            (args.out/(name+".json")).write_text(json.dumps(report,ensure_ascii=False,indent=2))
            if args.screens:
                sim("io",device,"screenshot",args.out/(name+".png"))
            path=report["steps"]
            verify(path[0]["language"] == args.system_language, (name, "unexpected preview language", path[0]["language"]))
            ids=[step["id"] for step in path]
            last=ids[-1]
            if end:verify(last==end,(end,ids))
            check_menu(name,report,ids)
            if name=="language":
                changed=[(s["preference"],s["language"]) for s in path if s["key"]=="wait"]
                verify(changed==[("system",args.system_language),("zh-Hans","zh-Hans"),
                                ("en","en"),("system",args.system_language)],changed)
                verify(all(s["id"]=="settings.directory.language" for s in path if s["key"]=="wait"),ids)
            elif name=="memory-granted":
                verify(not any(k.startswith("ideck.memory.") for k in report["actions"]),ids)
            elif name=="memory-back":
                verify("ideck.memory.phone" in ids,ids)
            elif name=="header":
                frames=[report["frames"]["deck.header.tab."+tab] for tab in ("home","library","store","downloads")]
                width=report["shellWidth"]
                verify(width>0,"no shell width")
                verify(abs(frames[0][0]+frames[-1][0]+frames[-1][2]-width)<=3,("off center",frames,width))
                verify(ids[-4:-1]==["deck.header.search","deck.header.quick","deck.header.settings"],ids)
            elif name=="shop":
                verify(ids[1]=="store.game.2",ids)
                f=[report["initial"]["store.game."+str(i)] for i in (1,2,3)]
                verify(f[0][1]==f[1][1] and f[1][0]>f[0][0] and f[2][1]>f[1][1],f)
            elif name=="shop-timeout":
                verify(ids[1]=="store.browser" and ids[2]=="store.retry",ids)
                # At normal type sizes the compact error fits under the tabs.
                # Focusing Retry must not scroll the search field behind them.
                frames = report["frames"]
                if 375 <= report["viewport"][3] < 500 and frames["store.category.top_sellers"][3] <= 44:
                    header = frames["deck.header.tab.store"]
                    search = frames["store.search"]
                    verify(search[1] >= header[1] + header[3], ("covered store search", header, search))
            elif name=="collection":
                n=[p["favorites"] for p in path[:3]]
                verify(n[0]==n[2] and abs(n[0]-n[1])==1,n)
                verify(any(("收藏" in h if args.system_language=="zh-Hans" else "favorit" in h.lower()) for h in path[0]["hints"]),path[0])
                verify(report["frames"]["game.back"][1]==report["initial"]["game.back"][1],"floating back moved")
            elif name=="cpu":
                verify(ids[1:4]==["settings.memory.background-"+k for k in ("cpu","download","game")],ids)
                verify(not any(s["editing"] for s in path),ids)
                verify(all(not s["cpuWrites"] for s in path),path)
            elif name in ("edit","cpu-confirm"):
                verify([s["editing"] for s in path[:5]]==[False,True,True,False,False],path)
                verify([s["cpuWrites"] for s in path[:5]]==[[],[],["65"],["65"],["65"]],path)
            elif name=="play-bar":
                verify([p["id"] for p in path if p["key"]=="down"]==["settings.controls.touch"],ids)
                state=[p["playBar"] for p in path if p["key"] in {"initial","wait"}]
                verify(state[0]==state[2] and state[1]!=state[0] and not any(p["editing"] for p in path),state)
            elif name=="cpu-left":
                verify(all(not s["editing"] and not s["cpuWrites"] for s in path),path)
            elif name=="cpu-touch":
                verify(path[1]["editing"] and not path[-1]["editing"] and not path[-1]["active"],path)
                verify(not path[-1]["cpuWrites"],path)
            elif name=="library":
                verify(last.startswith("library.game.") and last!=seed and len(set(ids))>=4,ids)
            elif name in ("advanced","advanced-return"):
                check_advanced(name,report,ids)
            elif name=="advanced-overrides" or name.startswith("overrides-reset"):
                scope="settings.all.overrides"
                expected=["settings.list.all","settings.all.search","settings.all.guide",scope,scope,scope]
                if name=="advanced-overrides":
                    row="settings.all.key.env.MADEIRA_XINPUT"
                    expected+=[row,row,scope,scope,scope,end,end]
                else:
                    expected+=[end,end,scope,scope,scope,scope,scope,scope,end,end]
                    verify("settings.all.reset-defaults" not in report["actions"],report["actions"])
                verify(ids==expected and all(step["active"] for step in path),ids)
                for step in path:
                    if step["key"]=="wait" and step["id"]==scope:visible(report,step=step)
            elif name in ("page-recommended","vertical-recommended","recommended-return","recommended-filter","recommended-empty"):
                check_recommended(name,report,ids)
            elif name=="install-drive":
                # A stacked Options button adds one stop before the external drive.
                stops=[s for s in path if s["key"]=="wait"]
                verify(len(stops)==2,ids)
                drive=stops[1] if stops[0]["id"]=="game.options" else stops[0]
                verify(drive["id"]=="game.other.0",ids)
                visible(report,step=drive)
            elif name=="game-options":
                order=["quick.resolution","quick.fps","quick.framegen","quick.upscaling","quick.hud",
                       "quick.touch","quick.sound.volume","cloud"]
                verify(list(dict.fromkeys(ids))==[seed]+[PANEL+k for k in order],ids)
            elif name in prompts:
                verify(path[0]["prompt"]==prompts[name][1],path[0])
            elif name in ("third-party-vpn", "third-party-off"):
                active = name == "third-party-vpn"
                expected = "开启 JIT" if args.system_language == "zh-Hans" else "Enable JIT"
                verify(path[0]["prompt"] == prompts["conflict"][1], path[0])
                verify(path[-1]["prompt"] == (expected if active else path[0]["prompt"]), path)
                actions = set(report["actions"])
                test = "thirdParty.test" if active else "vpn.test"
                verify({"settings.jit.thirdParty", "settings.jit."+test} <= actions, actions)
                if active: verify(last == "settings.jit.thirdParty.test", ids)
                for control in ("autoVPN", "shortcut", "wg"):
                    verify(("settings.jit."+control in actions) != active, actions)
            if section and (name.startswith(("page-","start-","end-","vertical-")) or name=="portrait"):
                verify(last.startswith("settings."+section+"."),ids)
            memory_settings=name in ("memory-guide","memory-back")
            if memory_settings:
                _,_,width,height=report["viewport"]
                verify(height>width if name=="memory-guide" else width>height,("orientation",report["viewport"]))
                events=[s["key"] for s in path]
                verify(events==["initial",*steps,"settled"],events)
                verify(ids[:len(memory_rows)]==memory_rows,ids)
                visible(report,step=path[0])
                waits=[s for s in path if s["key"]=="wait"]
                start=waits[0]
                verify(start["id"]=="settings.list.memory" and start["active"] and start["frame"],start)
                # On small landscape phones the directory row can extend below the viewport.
                x,y,w,h=start["frame"]
                verify(w>0 and h>0 and 0<x+w/2<width and 0<y+h/2<height,
                       ("directory focus",start["frame"],report["viewport"]))
                verify([s["id"] for s in waits[1:3]]==["settings.memory.memoryGuide","ideck.memory.copy"],ids)
                for step in waits[1:3]:
                    visible(report,step=step)
            if section or memory_settings:
                verify("settings.done" not in report["actions"],report["actions"])
            # Play closes the game page. Its progress overlay is not a focus target.
            if name!="cpu-touch" and not name.startswith("saves-play"):
                visible(report,35 if name in {"library","sidebar","advanced","collection"} else 0)
            print("PASS",name,last,path[-1]["frame"],flush=True)
        except Exception as e:
            errors.append(name)
            print("FAIL",name,str(e)[:260],flush=True)
    print(len(tests)-len(errors),"passed of",len(tests),flush=True)
    if errors:raise SystemExit("Failed: "+", ".join(errors))

if __name__=="__main__":
    os.umask(0o077)
    main()
