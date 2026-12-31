// SPDX-License-Identifier: GPL-3.0-only
// Run the actual launch worker, PE reader and Steam path rules without
// starting Wine or contacting a store. No program is executed.
import Foundation
import Darwin

struct DockGame { let library: String, installDir: String }
struct SteamLaunchOption { let executable: String, arguments: String }
struct LibraryEntry {
    var relativePath: String
    var desktop: Bool? = nil
    var steamAppID: Int? = nil
    var steamLaunchOption: Int? = nil
    var steamProgram: String? = nil
    var steamProgramArguments: String? = nil
    var startsSteamGameDirectly = false
    var arguments = ""
}

enum LibraryModel {
    static let drive = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
}
enum ExternalDrives {
    static func nativeURL(_ mount: String) throws -> URL {
        guard mount == "External/SSD" else { throw DeckFileError.storage }
        return LibraryModel.drive.appendingPathComponent("mounted")
    }
}
enum LogStore {
    static let shared = LogStore.self
    static func log(_ message: String) { precondition(!message.contains("private-argument")) }
}
enum GameProfile {
    static func values(ofFile: URL) -> [String: String] { ["gl-backend": "off", "env.MADEIRA_GDI_SHARED_SECTION": "0"] }
}
enum MadeiraConfig {
    static var settings: [String: String] = [:]
    static func all() -> [String: String] { settings }
}
func jit_task_map_range(_ low: inout UInt64, _ high: inout UInt64) -> Bool {
    high = 512 << 30
    return true
}

@main enum WindowsSessionTest {
    typealias Policy = DeckWindowsPolicy
    static func image(_ target: URL, imports: String, x86: Bool = false) throws {
        var file = Data(repeating: 0, count: 1024)
        func set(_ offset: Int, _ value: Int, _ length: Int = 2) {
            for i in 0..<length { file[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
        }
        set(0,0x5a4d); set(60,80); set(80,0x4550); set(84,x86 ? 0x14c : 0x8664)
        set(86,1); set(100,0xf0); set(102,2); set(104,x86 ? 0x10b : 0x20b)
        set(80 + (x86 ? 128 : 144), 0x1000, 4)
        set(344+8,512,4); set(344+12,0x1000,4); set(344+16,512,4); set(344+20,512,4)
        set(512+12,0x1060,4)
        file.replaceSubrange(608..<(608 + imports.utf8.count), with: imports.utf8)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try file.write(to: target)
    }

    static func main() throws {
        let drive = LibraryModel.drive
        defer { try? FileManager.default.removeItem(at: drive) }
        let relative = "SteamLibrary/steamapps/common/Example"
        let root = drive.appendingPathComponent(relative)
        try image(root.appendingPathComponent("D3D.exe"), imports: "d3d11.dll")
        try image(root.appendingPathComponent("Bin/Render.exe"), imports: "OPENGL32.dll")
        try image(root.appendingPathComponent("Bin/Config.exe"), imports: "user32.dll", x86: true)
        try image(drive.appendingPathComponent("mounted/Game/Launch.exe"), imports: "opengl32.dll")
        let steam = DockGame(library: "SteamLibrary/steamapps", installDir: "Example")
        let alternate = SteamLaunchOption(executable: "bin\\render.EXE", arguments: "private-argument")
        let dock = DeckWindowsSession.DockTarget(steam, selected: alternate)
        func reset() {
            for key in [Policy.gl, Policy.gdi, Policy.gc, "COMPlus_GCRegionRange", "MADEIRA_CFG_GAME"] { unsetenv(key) }
            MadeiraConfig.settings = [:]
        }
        func env(_ key: String) -> String? { getenv(key).map { String(cString: $0) } }
        reset()
        for option in DeckFEXOptions.controls { unsetenv(option.name) }
        let original: [String: [CChar]] = [
            "GLADIOS_FEX_SCALAR": [49, 0], "GLADIOS_FEX_BITFIELDS": [-1, -2, 0],
            "GLADIOS_FEX_LEA": [48, 0], "GLADIOS_FEX_SIMD": [0],
            "GLADIOS_FEX_BRANCH_MOVES": [48, 49, 0], "GLADIOS_FEX_RIP_LOADS": [48, 0],
            "GLADIOS_FEX_MOVMSKPS": [-1, 0], "GLADIOS_FEX_BLEND_MASK": [0],
            "GLADIOS_FEX_WOW64_ABSOLUTE_LOADS": [49, 0], "GLADIOS_FEX_SCALAR_MASK": [48, 49, 0],
            "GLADIOS_FEX_NARROW_COMPARE": [0], "GLADIOS_FEX_MOVZX_SHR": [-1, 0],
            "GLADIOS_FEX_SHIFT_ALU": [48, 0], "GLADIOS_FEX_PRODUCT_ALU": [49, 0],
            "MADEIRA_FEX_CALLRET_ELIDE": [48, 0], "MADEIRA_FEX_CALLRET_RESERVE_KB": [0],
            "MADEIRA_FEX_CALLRET_LEAN": [-1, 0], "Wine_Host_Madeira_Fex_CallRet_Lean": [49, 0]
        ]
        for (name, value) in original {
            value.withUnsafeBufferPointer { precondition(setenv(name, $0.baseAddress!, 1) == 0) }
        }
        setenv("GlAdIoS_FeX_SeTcC", "1", 1)
        setenv("GLADIOS_FEX_UNRELATED", "1", 1)
        DeckFEXOptions.captureInheritedEnvironment()
        setenv("GLADIOS_FEX_SCALAR", "0", 1)
        DeckFEXOptions.captureInheritedEnvironment()
        func checkInherited() {
            precondition(DeckFEXOptions.inheritedKeys == DeckFEXOptions.keys)
            precondition(DeckFEXOptions.inheritedEnabledKeys == ["env.GLADIOS_FEX_SCALAR",
                "env.GLADIOS_FEX_WOW64_ABSOLUTE_LOADS", "env.GLADIOS_FEX_PRODUCT_ALU"])
            for (name, value) in original {
                guard let p = getenv(name) else { preconditionFailure("Missing inherited " + name) }
                precondition(Array(UnsafeBufferPointer(start: p, count: strlen(p) + 1)) == value)
            }
            precondition(getenv("GLADIOS_FEX_SETCC") == nil && env("GlAdIoS_FeX_SeTcC") == "1")
            precondition(env("GLADIOS_FEX_UNRELATED") == "1")
        }
        DeckWindowsSession.apply(nil, tool: nil, dock: dock, installing: false)
        checkInherited()
        // Simulate exported game values and a launch aborted before the
        // normal end callback. The following launch must restore its inputs.
        for option in DeckFEXOptions.controls { setenv(option.name, "0", 1) }
        for name in original.keys where !name.hasPrefix("GLADIOS_FEX_") {
            setenv(name, "changed", 1)
        }
        precondition(env(Policy.gl) == "zink" && env(Policy.gdi) == "1" && env(Policy.gc) == "400000000")
        reset()
        let direct = LibraryEntry(relativePath: relative, steamAppID: 77, steamProgram: "Bin/Render.exe",
                                  startsSteamGameDirectly: true)
        DeckWindowsSession.apply(direct, tool: nil, dock: nil, installing: false)
        checkInherited()
        precondition(env(Policy.gl) == "zink" && env(Policy.gdi) == "1")
        reset()
        let manual = LibraryEntry(relativePath: "External/SSD/Game/Launch.exe")
        DeckWindowsSession.apply(manual, tool: nil, dock: nil, installing: false)
        precondition(env(Policy.gl) == "zink" && env(Policy.gdi) == nil)
        reset()
        setenv("MADEIRA_CFG_GAME", "test", 1)
        setenv(Policy.gc, "80000000", 1)
        DeckWindowsSession.apply(direct, tool: nil, dock: nil, installing: false)
        precondition(env(Policy.gl) == nil && env(Policy.gdi) == nil && env(Policy.gc) == "80000000")
        for name in ["D3D.exe", "../Elsewhere.exe", "/external.exe", "missing.exe"] {
            reset()
            let target = DeckWindowsSession.DockTarget(steam, selected: .init(executable: name, arguments: ""))
            DeckWindowsSession.apply(nil, tool: nil, dock: target, installing: false)
            // The D3D program also has a real x86 helper under Bin. It needs
            // the GDI table, but must not be opted into the OpenGL driver.
            precondition(env(Policy.gl) == nil)
            precondition(env(Policy.gdi) == (name == "D3D.exe" ? "1" : nil))
        }
        reset()
        DeckWindowsSession.apply(nil, tool: nil, dock: dock, installing: true)
        precondition(env(Policy.gl) == nil)
        reset()
        let selected = try DeckFileRoot(base: drive, relative: DeckFilePath(relative), windows: "C:\\Game")
        let tool = try DeckWindowsProgram.resolve(root: selected, target: DeckFilePath("Bin/Render.exe"), arguments: "-dx11")
        precondition(tool != nil)
        DeckWindowsSession.apply(direct, tool: tool, dock: nil, installing: false)
        precondition(env(Policy.gl) == nil && env(Policy.gdi) == "1")
        print("PASS Wine launch defaults: Steam Dock option, direct EXE, external drive, manual overrides, mixed bitness and renderer conflicts")
    }
}
