// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 GeekerwanLab
// Additional permission under GPL-3.0 section 7. See legal/LICENSE-EXCEPTION.md.
// The harness prepends the restored StikJITHelper methods. Exercise actual
// non-overwriting Mach reservations in a separate process with a private home.
import Foundation

enum MadeiraConfig {
    static var game: String?
    static var global: String?
    static func gameValue(_ key: String) -> String? { game }
    static func get(_ key: String) -> String? { global }
}

struct LogStore {
    static let shared = LogStore()
    enum Level { case info, error }
    func log(_ text: String, level: Level = .info) {}
}

extension StikJITHelper {
    static func check() throws {
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let docs = home.appendingPathComponent("Documents", isDirectory: true)
        let fm = FileManager.default
        precondition(fm.urls(for: .documentDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath()
                     == docs.resolvingSymlinksInPath())
        let steam = docs.appendingPathComponent("wine/drive_c/Program Files (x86)/Steam/steamapps")
        let legacy = steam.appendingPathComponent("appmanifest_271590.acf")
        let enhanced = steam.appendingPathComponent("appmanifest_3240220.acf")
        let pursuit = steam.appendingPathComponent("appmanifest_1328660.acf")
        let manifest = steam.appendingPathComponent("appmanifest_1174180.acf")
        let base: vm_address_t = 0x7000000000
        let alias: vm_address_t = 0x7900000000
        let span: vm_size_t = 4 << 30
        func available() -> Bool {
            var a = base
            guard vm_allocate(mach_task_self_, &a, span, VM_FLAGS_FIXED) == KERN_SUCCESS else { return false }
            precondition(a == base && vm_deallocate(mach_task_self_, a, span) == KERN_SUCCESS)
            return true
        }
        precondition(available())
        stageSocialClubSpace()
        precondition(available())
        try fm.createDirectory(at: steam, withIntermediateDirectories: true)
        try Data().write(to: legacy)
        stageSocialClubSpace()
        precondition(available())
        try fm.removeItem(at: legacy)

        // With just Hot Pursuit installed, preserve EA's range and release it
        // for the desktop or another title that does not use the EA layout.
        try Data().write(to: pursuit)
        stageSocialClubSpace()
        precondition(!available() && rwAliasHint() == base && available())
        MadeiraConfig.game = "2"
        stageSocialClubSpace()
        precondition(!available() && rwAliasHint() == alias && !available())
        rwAliasDrop(KERN_NO_SPACE)
        precondition(available())
        MadeiraConfig.game = nil
        try fm.removeItem(at: pursuit)

        // Enhanced alone needs the same early hold, gated by the effective setting.
        try Data().write(to: enhanced)
        stageSocialClubSpace()
        precondition(!available() && rwAliasHint() == base && available())
        MadeiraConfig.game = "2"
        stageSocialClubSpace()
        precondition(!available() && rwAliasHint() == alias && !available())
        rwAliasDrop(KERN_NO_SPACE)
        precondition(available())
        MadeiraConfig.game = nil
        try fm.removeItem(at: enhanced)
        try Data().write(to: manifest)

        // A pre-existing mapping in the middle must survive both attempts.
        var address = base + (128 << 20)
        precondition(vm_allocate(mach_task_self_, &address, vm_page_size, VM_FLAGS_FIXED) == KERN_SUCCESS)
        let sentinel = UnsafeMutablePointer<UInt32>(bitPattern: address)!
        sentinel.pointee = 1174180
        stageSocialClubSpace()
        MadeiraConfig.game = "2"
        precondition(rwAliasHint() == base)
        rwAliasDrop(KERN_NO_SPACE)
        precondition(sentinel.pointee == 1174180)
        precondition(vm_deallocate(mach_task_self_, address, vm_page_size) == KERN_SUCCESS)

        // Other launches must get the whole range back even with RDR2 installed.
        MadeiraConfig.global = "2"
        for value in ["", "0", "1"] {
            MadeiraConfig.game = value
            stageSocialClubSpace()
            precondition(!available() && rwAliasHint() == base && available())
        }
        MadeiraConfig.game = nil
        MadeiraConfig.global = nil
        stageSocialClubSpace()
        precondition(rwAliasHint() == base && available())

        // With both games installed there is still only one reservation.
        try Data().write(to: enhanced)
        // Repeated startup and alias probes keep the hold until the ordinary
        // JIT path gives it back after a failed or misplaced alias.
        for mismatch in [false, true] {
            MadeiraConfig.global = " 2 "
            stageSocialClubSpace()
            stageSocialClubSpace()
            // Mach can split one allocation into multiple 128 MiB entries.
            var cursor = base
            while cursor < base + span {
                var start = cursor
                var size: vm_size_t = 0
                var info = vm_region_basic_info_data_64_t()
                var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / 4)
                var port: mach_port_t = 0
                let kr = withUnsafeMutablePointer(to: &info) {
                    $0.withMemoryRebound(to: Int32.self, capacity: Int(count)) {
                        vm_region_64(mach_task_self_, &start, &size, VM_REGION_BASIC_INFO_64, $0, &count, &port)
                    }
                }
                if port != 0 { mach_port_deallocate(mach_task_self_, port) }
                precondition(kr == KERN_SUCCESS && start == cursor && size > 0 && info.protection == VM_PROT_NONE)
                cursor += size
            }
            precondition(cursor == base + span)
            precondition(rwAliasHint() == alias && rwAliasHint() == alias && !available())
            precondition(rwAliasKeep(alias) && !available())
            if mismatch { precondition(!rwAliasKeep(base)) }
            else { rwAliasDrop(KERN_NO_SPACE) }
            precondition(available())
        }
        // A game installed after launch still has the original late path.
        precondition(rwAliasHint() == alias && !available())
        rwAliasDrop(KERN_NO_SPACE)
        precondition(available())
    }
}

@main struct SocialClubSpace {
    static func main() throws {
        try StikJITHelper.check()
        print("Social Club early hold, collision, handoff and release passed")
    }
}
