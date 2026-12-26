import Foundation

@main
enum ReadinessChecks {
    static func main() {
        let name = "nvlowlatencyvk.dll"
        let optional = BCDReadinessModule(file: "SL.Common.dll", is64: true, imports: [name])
        let direct = BCDReadinessModule(file: "game.exe", is64: true, imports: [name])
        func findings(_ modules: [BCDReadinessModule], game: Int? = 2358720,
                      files: Set<String> = [], complete: Bool = true) -> [BCDReadinessFinding] {
            BCDReadiness.evaluate(modules: modules, files: files, provided: BCDReadinessProvided(),
                                  complete: complete, steamAppID: game)
        }
        precondition(findings([optional]).isEmpty)
        precondition(findings([optional], game: nil).map(\.id) == ["nvlowlatency"])
        precondition(findings([optional], game: 1174180).map(\.id) == ["nvlowlatency"])
        var x86 = optional
        x86.is64 = false
        precondition(findings([x86]).map(\.id) == ["nvlowlatency"])
        var other = optional
        other.file = "sl.other.dll"
        precondition(findings([other]).map(\.id) == ["nvlowlatency"])
        for modules in [[direct], [optional, direct], [direct, optional]] {
            let warnings = findings(modules)
            precondition(warnings.map(\.id) == ["nvlowlatency"])
            precondition(warnings[0].text.contains("game.exe") && warnings[0].text.contains(name))
            precondition(findings(modules, files: [name]).isEmpty)
            precondition(findings(modules, complete: false).isEmpty)
        }
        var mixed = optional
        mixed.imports.insert("steam_api64.dll")
        let warnings = findings([mixed])
        precondition(warnings.map(\.id) == ["steamapi"])
        precondition(warnings[0].text.contains("steam_api64.dll"))
        precondition(findings([mixed, direct]).map(\.id) == ["steamapi", "nvlowlatency"])
        print("PASS launch readiness with optional and required imports")
    }
}
