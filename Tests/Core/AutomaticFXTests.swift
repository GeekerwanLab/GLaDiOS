// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import DeckCore

final class AutomaticFXTests: XCTestCase {
    typealias Policy = DeckAutomaticFX
    typealias FX = BCDLocalFX
    let panel = FX.Size(2316,1512)

    func testNewInstallationAndExplicitOptOut() throws {
        let initial = ["env.OTHER":"1"]
        let session = Policy.effective(initial,component:.library)
        XCTAssertEqual(session,[FX.key:"auto",FX.source:"ngx","env.OTHER":"1"])
        XCTAssertEqual(Policy.effective(initial,component:nil),initial)
        var draft = DeckFXDraft(session)
        XCTAssertEqual(draft.friendly,DeckLanguage.isChinese ? "自动" : "Automatic")
        XCTAssertTrue(draft.enabled && draft.ngx)
        draft.mode = ""
        let text = try DeckFXFile.merged("env.OTHER = 1\n",expected:[:],draft:draft,resolution:"1158x756",screen:panel)
        XCTAssertEqual(text,"env.OTHER = 1\nbcd-fx-mode = off\n")
        let disabled = Policy.effective(DeckFXFile.values(text),component:.unreal)
        XCTAssertFalse(DeckFXDraft(disabled).enabled)
        XCTAssertNil(try FX.plan(disabled,resolution:"1158x756",screen:panel).get())
        XCTAssertFalse(DeckFXDraft(Policy.effective(session,component:nil)).enabled)
    }

    func testDoesNotProbeWhenAnOlderUserChoiceExists() {
        var called = false
        func probe() -> Policy.Component? { called = true; return .unrealDual }
        for values in [[FX.key:"off"],[FX.key:""],[FX.key:"speed",FX.source:"xess"],[FX.source:"native"],
                       [FX.source:"ngx"],[FX.input:"720x440"],[FX.key:"custom",FX.spatial:"1.4",FX.source:"ngx"]] {
            XCTAssertEqual(Policy.effective(values,component:probe()),values)
        }
        XCTAssertFalse(called)
    }

    func testAutoReprobesAndManualSourcesWin() {
        for component in [Policy.Component.unrealDual,.libraryDual] {
            XCTAssertTrue(component.dual)
            XCTAssertEqual(component.backend,"dual")
            XCTAssertEqual(component.source,"ngx")
            XCTAssertEqual(Policy.effective([:],component:component),[FX.key:"auto",FX.source:"ngx"])
        }
        for component in [Policy.Component.unreal,.library,.xess,.standby] {
            XCTAssertFalse(component.dual)
            XCTAssertEqual(component.backend,component.source)
        }
        let ngx = [FX.key:"auto",FX.source:"ngx"]
        let xess = [FX.key:"auto",FX.source:"xess"]
        XCTAssertEqual(Policy.effective([:],component:.standby),xess)
        XCTAssertEqual(Policy.effective([:],component:.xess),xess)
        XCTAssertEqual(Policy.effective(xess,component:.unrealDual),ngx)
        XCTAssertEqual(Policy.effective(ngx,component:.xess),xess)
        XCTAssertEqual(Policy.effective(xess,component:nil),[FX.key:"off"])
        for preset in [[FX.key:"speed"],[FX.key:"custom",FX.spatial:"1.4"]] {
            XCTAssertEqual(Policy.effective(preset,component:nil),preset)
            for component in [Policy.Component.unrealDual,.library,.xess,.standby] {
                var expected = preset
                expected[FX.source] = component.source
                XCTAssertEqual(Policy.effective(preset,component:component),expected)
                for source in ["native","ngx","xess"] {
                    expected[FX.source] = source
                    XCTAssertEqual(Policy.effective(expected,component:component),expected)
                }
            }
        }
    }

    func testXeSSSourceAndDraft() throws {
        let auto = [FX.key:"auto",FX.source:"xess"]
        var draft = DeckFXDraft(auto)
        XCTAssertTrue(draft.automatic && draft.xess && draft.bridged && !draft.ngx)
        let plan = try XCTUnwrap(draft.plan(resolution:"1158x756",screen:panel).get())
        XCTAssertEqual(plan.middle,FX.Size(1158,756))
        for guide in [plan.shortGuide(wukong:false,path:"xess"),plan.gameNote(path:"xess",wukong:true)] {
            XCTAssertTrue(guide.contains("XeSS"))
            XCTAssertFalse(guide.contains("DLSS") || guide.contains("DLAA"))
        }
        draft.mode = "speed"
        let text = try DeckFXFile.merged("env.OTHER = 1\n",expected:[:],draft:draft,resolution:"1158x756",screen:panel)
        XCTAssertEqual(DeckFXFile.values(text),[FX.key:"speed",FX.source:"xess"])
        XCTAssertTrue(text.hasPrefix("env.OTHER = 1\n"))
        draft.customize()
        XCTAssertEqual(draft.changes[FX.source],"xess")
        XCTAssertNoThrow(try draft.plan(resolution:"1158x756",screen:panel).get())
        draft.source = "xess_fg"
        XCTAssertThrowsError(try draft.plan(resolution:"1158x756",screen:panel).get())
    }

    func testXeSSRequiresDX12AndHonoursLaunchOverrides() {
        func allowed(_ api:String?, _ args:String = "", known:Bool = false) -> Bool {
            Policy.permits(api:api,arguments:args,settings:[:],xess:true,knownDX12:known)
        }
        XCTAssertFalse(allowed(nil))
        XCTAssertTrue(allowed(nil,known:true))
        XCTAssertTrue(allowed(nil,"-dx12"))
        XCTAssertTrue(allowed("Direct3D 12","-NoDLSS"))
        for api in ["D3D11","DX9","DirectX 11","Vulkan","OpenGL"] {
            XCTAssertFalse(allowed(api,known:true))
        }
        for args in ["-d3d11","-Vulkan","-NoXeSS","-XeSSDisable","-xessenable=false","-xessenable=0"] {
            XCTAssertFalse(allowed("D3D12",args))
        }
        XCTAssertFalse(Policy.requestNGX(.xess,arguments:"",api:"D3D12"))
        XCTAssertFalse(Policy.requestNGX(.standby,arguments:"",api:"D3D12"))
        XCTAssertFalse(Policy.requestNGX(.libraryDual,arguments:"",api:"D3D12"))
        XCTAssertTrue(Policy.requestNGX(.unrealDual,arguments:"",api:"D3D12"))
        XCTAssertFalse(Policy.requestNGX(.unrealDual,arguments:"-NoDLSS",api:"D3D12"))
    }

    func testRetainsDisplayAndDoesNotStretch() throws {
        let auto = DeckFXDraft([FX.key:"auto"])
        let first = try XCTUnwrap(auto.plan(resolution:"1158x756",screen:panel).get())
        XCTAssertEqual(first.encoded,"772,504,1158,756,2316,1512")
        for size in [FX.Size(1280,720),FX.Size(1920,1080),FX.Size(968,632),FX.Size(3840,2160),FX.Size(640,360)] {
            let plan = try XCTUnwrap(auto.plan(resolution:size.dimensions,screen:panel).get())
            XCTAssertEqual(plan.middle,size)
            XCTAssertLessThan(abs(plan.output.ratio/size.ratio-1),0.005)
            XCTAssertTrue((1...2).contains(plan.s))
        }
        for bad in ["641x360","0x0","500x320","720x1280","wrong"] {
            XCTAssertThrowsError(try auto.plan(resolution:bad,screen:panel).get())
        }
    }

    func testRendererAndIdentityOverridesWin() {
        for api in ["D3D11","DX9","DirectX 11","Vulkan","OpenGL"] {
            XCTAssertFalse(Policy.permits(api:api,arguments:"",settings:[:]))
        }
        for args in ["-d3d11","-NoDLSS -test","\"-DX11\"","/vulkan","--force-d3d11","-nONGX"] {
            XCTAssertFalse(Policy.permits(api:"D3D12",arguments:args,settings:[:]))
        }
        for key in Policy.conflicts {
            XCTAssertFalse(Policy.permits(api:nil,arguments:"",settings:[key:"0"]))
        }
        XCTAssertTrue(Policy.permits(api:"D3D11 / D3D12",arguments:"-DX12",settings:[:]))
        XCTAssertTrue(Policy.permits(api:nil,arguments:"-ansimalloc",settings:[:]))
    }

    func testDefaultScreenFitDoesNotVetoNGX() {
        let fit = ["metalfx-upscale":"fit"]
        func permits(_ global:[String:String],_ local:[String:String] = [:]) -> Bool {
            Policy.permits(api:"DX12",arguments:"",settings:Policy.compatibleSettings(global:global,local:local))
        }
        XCTAssertTrue(permits(fit))
        XCTAssertFalse(permits(fit,fit))
        XCTAssertFalse(permits(["metalfx-upscale":"1.5"]))
        XCTAssertFalse(permits(fit,["gpu-card":"amd"]))
    }

    func testUnrealStartupRespectsLaunchOptions() {
        XCTAssertTrue(Policy.requestNGX(.unreal,arguments:"-pc -dx12",api:nil))
        XCTAssertFalse(Policy.requestNGX(.library,arguments:"",api:"D3D12"))
        XCTAssertFalse(Policy.requestNGX(nil,arguments:"",api:"D3D12"))
        XCTAssertFalse(Policy.requestNGX(.unreal,arguments:"",api:"Vulkan"))
        for flags in ["-ngxenable", "-ngxenable=1", "-NoDlss", "-DLSSDisable", "-DX11",
                      "-ngxdisable", "-ngxenable=0", "-ngxenable=False", "-noNGX"] {
            XCTAssertFalse(Policy.requestNGX(.unreal,arguments:flags,api:nil))
        }
    }

    func testOnlySuperResolutionLibrariesInThisInstall() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:temp) }
        let game = temp.appendingPathComponent("Title")
        let ue = game.appendingPathComponent("Engine/Plugins/Runtime/Nvidia/DLSS/Binaries/ThirdParty/Win64")
        try fm.createDirectory(at:ue,withIntermediateDirectories:true)
        var pe = Data(count:4096)
        pe[0..<2] = Data([0x4d,0x5a])
        pe[60] = 128
        pe[128..<134] = Data([0x50,0x45,0,0,0x64,0x86])
        pe[151] = 0x20
        pe[152] = 11
        pe[153] = 2
        for name in ["nvngx_dlssg.dll","nvngx_dlssd.dll","sl.dlss_g.dll","sl.common.dll",
                     "libxess_fg.dll","libxessfg.dll","libxell.dll","libxess_dx11.dll"] {
            try pe.write(to:game.appendingPathComponent(name))
        }
        XCTAssertFalse(Policy.containsSR(in:game))
        let dll = ue.appendingPathComponent("nvngx_dlss.dll")
        let outside = temp.appendingPathComponent("nvngx_dlss.dll")
        try pe.write(to:outside)
        try fm.createSymbolicLink(at:dll,withDestinationURL:outside)
        XCTAssertFalse(Policy.containsSR(in:game))
        try fm.removeItem(at:dll)
        try Data(count:4096).write(to:dll)
        XCTAssertFalse(Policy.containsSR(in:game))
        var x86 = pe
        x86[132] = 0x4c
        try x86.write(to:dll)
        XCTAssertFalse(Policy.containsSR(in:game))
        try pe.write(to:dll)
        XCTAssertTrue(Policy.containsSR(in:game))
        XCTAssertEqual(Policy.component(in:game),.unreal)
        let platform = game.appendingPathComponent("platform/steam")
        try fm.createDirectory(at:platform,withIntermediateDirectories:true)
        let program = platform.appendingPathComponent("PBZ.exe")
        try pe.write(to:program)
        XCTAssertEqual(Policy.component(in:program),.unreal)
        let adjacent = platform.appendingPathComponent("libxess.dll")
        try pe.write(to:adjacent)
        XCTAssertEqual(Policy.component(in:program),.unrealDual)
        XCTAssertEqual(Policy.component(in:game,executable:program),.unrealDual)
        try fm.removeItem(at:adjacent)
        let bin = game.appendingPathComponent("Project/Binaries/Win64")
        try fm.createDirectory(at:bin,withIntermediateDirectories:true)
        for name in ["Game.exe","Setup.exe"] { try pe.write(to:bin.appendingPathComponent(name)) }
        XCTAssertTrue(Policy.containsSR(in:bin.appendingPathComponent("Game.exe")))
        XCTAssertFalse(Policy.containsSR(in:bin.appendingPathComponent("Setup.exe")))
        try fm.removeItem(at:dll)
        let unrelated = temp.appendingPathComponent("Other/Binaries/Win64")
        try fm.createDirectory(at:unrelated,withIntermediateDirectories:true)
        try pe.write(to:unrelated.appendingPathComponent("libxess.dll"))
        let other = unrelated.appendingPathComponent("Game.exe")
        try pe.write(to:other)
        XCTAssertNil(Policy.component(in:game,executable:other))
        XCTAssertNil(Policy.component(in:game))
        XCTAssertNil(Policy.component(in:bin.appendingPathComponent("Game.exe")))
        let shortcut = game.appendingPathComponent("bin")
        try fm.createSymbolicLink(at:shortcut,withDestinationURL:unrelated)
        XCTAssertNil(Policy.component(in:game))
        try fm.removeItem(at:shortcut)
        let stream = game.appendingPathComponent("Engine/Plugins/Runtime/Nvidia/StreamlineCore/Binaries/ThirdParty/Win64")
        try fm.createDirectory(at:stream,withIntermediateDirectories:true)
        try pe.write(to:stream.appendingPathComponent("nvngx_dlss.dll"))
        XCTAssertEqual(Policy.component(in:game),.library)
        try fm.removeItem(at:stream)
        let project = game.appendingPathComponent("Custom/PLUGINS/runtime/NVIDIA/dLsS/BINARIES/ThirdParty/Win64")
        try fm.createDirectory(at:project,withIntermediateDirectories:true)
        try pe.write(to:project.appendingPathComponent("NVNGX_DLSS.DLL"))
        try pe.write(to:game.appendingPathComponent("sl.dlss.dll"))
        XCTAssertEqual(Policy.component(in:game),.unreal)
        try fm.removeItem(at:project)
        XCTAssertTrue(Policy.containsSR(in:game))
        try fm.removeItem(at:game.appendingPathComponent("sl.dlss.dll"))
        let xess = game.appendingPathComponent("LIBXESS.DLL")
        try x86.write(to:xess)
        XCTAssertNil(Policy.component(in:game))
        try pe.write(to:xess)
        XCTAssertEqual(Policy.component(in:game),.xess)
        XCTAssertNil(Policy.component(in:game,allowXeSS:false))
        XCTAssertNil(Policy.component(in:game,source:"ngx"))
        let nested = bin.appendingPathComponent("nvngx_dlss.dll")
        try pe.write(to:nested)
        let exe = bin.appendingPathComponent("Game.exe")
        XCTAssertEqual(Policy.component(in:game,executable:exe),.libraryDual)
        XCTAssertEqual(Policy.component(in:game,executable:exe,source:"xess"),.xess)
        try fm.removeItem(at:nested)
        try fm.removeItem(at:xess)
        for name in ["Plugins/XeSS/Binaries/ThirdParty/Win64",
                     "Engine/Plugins/Runtime/Intel/XeSS/Binaries/Win64",
                     "Engine/Plugins/Marketplace/XeSS/Binaries/ThirdParty/Win64",
                     "ProjectPBZ/Plugins/Xess/Binaries/ThirdParty/Win64",
                     "A different project/pLUGIns/MARKETPLACE/Intel/XeSS/Binaries/ThirdParty/WIN64",
                     "Example_Data/Plugins/x86_64"] {
            let dir = game.appendingPathComponent(name)
            try fm.createDirectory(at:dir,withIntermediateDirectories:true)
            let lib = dir.appendingPathComponent("libxess.dll")
            try pe.write(to:lib)
            XCTAssertEqual(Policy.component(in:game),.xess)
            XCTAssertEqual(Policy.component(in:program),.xess)
            try pe.write(to:dll)
            XCTAssertEqual(Policy.component(in:game),.unrealDual)
            XCTAssertEqual(Policy.component(in:program),.unrealDual)
            XCTAssertEqual(Policy.component(in:game,source:"ngx"),.unreal)
            XCTAssertEqual(Policy.component(in:game,source:"xess"),.xess)
            XCTAssertEqual(Policy.component(in:game,allowXeSS:false),.unreal)
            try fm.removeItem(at:dll)
            try fm.removeItem(at:lib)
        }
    }
}
