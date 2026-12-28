import SwiftUI

/// This reads the local launcher's summary, never a game save or Steam profile.
/// Show a warning instead of changing pool sizes or restarting on the user's behalf.
struct DeckLaunchWatch: View {
    let steamID: Int
    var compact = false
    var expanded = false
    @Environment(\.scenePhase) private var phase
    @State private var watch = DeckLaunchWatchState()
    var body: some View {
        if DeckLaunchProfile.supported(steamID) {
            let request = DeckLaunchWatchState.Request(steamID: steamID, active: phase == .active)
            let check = watch.profile(for: steamID)
            VStack(alignment:.leading,spacing:5) {
                if let label=check.message, !compact || check.caution {
                    Label(label,systemImage: check.tested ? "checkmark.shield" : "exclamationmark.triangle")
                        .foregroundStyle(check.tested ? DeckInk.success : DeckInk.warning)
                        .font(.footnote.weight(.medium))
                    if expanded {
                        Text(verbatim: check.detail).font(.caption.monospacedDigit()).foregroundStyle(DeckInk.muted)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                }
            }.task(id: request) {
                #if !BCD_PREVIEW
                guard let file = FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)
                    .first?.appendingPathComponent("BCDLauncher.state") else { return }
                await watch.refresh(request, read: { try Data(contentsOf:file) })
                #endif
            }
        }
    }
}
