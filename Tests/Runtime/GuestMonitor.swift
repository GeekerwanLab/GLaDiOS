// Compile against the same GuestDisplay.swift used by the device target.
// Capture the native display notification without starting a Wine process.
import Foundation
import CoreGraphics

private var latest: (Int32,Int32)?
func winios_display_mode_changed(_ w: Int32, _ h: Int32) {
    latest = (w,h)
}

@main enum GuestMonitorTests {
    static func checkLibrary() throws {
        func panel(_ w: Int, _ h: Int) {
            ResolutionChoices.screen = .init(points: .zero, pixels: .init(width: w, height: h))
        }
        panel(2316,1512)
        let original = DisplayEntry()
        precondition(original.followsPanel && original.resolutionChoice == DeckDisplayPolicy.followPanel)
        let saved = try JSONEncoder().encode(original)
        precondition(!String(decoding: saved, as: UTF8.self).contains(DeckDisplayPolicy.followPanel))
        let old = try JSONDecoder().decode(DisplayEntry.self, from: Data(#"{"resolution":"1158x756"}"#.utf8))
        precondition(!old.followsPanel)
        panel(2420,1668)
        var migrated = try JSONDecoder().decode(DisplayEntry.self, from: saved).matchingPanel()
        let current = ResolutionChoices.defaultValue
        precondition(migrated.resolution == current && migrated.followsPanel)
        precondition(old.matchingPanel().resolution == "1158x756")
        let edited = try JSONDecoder().decode(DisplayEntry.self,
            from: Data(#"{"resolution":"1280x720","iDeckAutomaticResolution":"1158x756"}"#.utf8))
        precondition(!edited.followsPanel && edited.matchingPanel().resolution == "1280x720")
        // A MetalFX intermediate override belongs only to the working copy.
        var fx = migrated
        fx.resolution = "1024x704"
        precondition(fx.matchingPanel().resolutionChoice == "1024x704" && migrated.followsPanel)
        migrated.chooseResolution(current)
        precondition(!migrated.followsPanel)
        panel(2556,1179)
        let pinned = try JSONDecoder().decode(DisplayEntry.self, from: JSONEncoder().encode(migrated))
        precondition(pinned.matchingPanel().resolution == current)
        migrated.chooseResolution(DeckDisplayPolicy.followPanel)
        precondition(migrated.followsPanel && migrated.resolution == ResolutionChoices.defaultValue)
        print("Library display mode: automatic, legacy, pinned, migrated, edited and transient FX passed")
    }

    static func main() throws {
        try checkLibrary()
        let panels = [(2420,1668),(2316,1512),(2732,2048),(2556,1179),(1334,750),(1920,1080),(2266,1488),(1280,720)]
        for (w,h) in panels {
            // Deliberately feed in the wrong logical aspect to catch use of points.
            ResolutionChoices.screen = .init(points:CGSize(width:800,height:600),
                                              pixels:CGSize(width:w,height:h))
            let choices = ResolutionChoices.groups().flatMap(\.choices)
            let values = choices.map(\.value)
            let recommended = ResolutionChoices.defaultValue
            precondition(Set(values).count == values.count)
            precondition(values.contains(recommended))
            precondition(choices.first { $0.value == recommended }?.label.hasSuffix(" · default") == true)
            let expected = DeckDisplayPolicy.recommended(.init(width:w,height:h))
            precondition(recommended == expected.value)
            for knob in [nil, DeckDisplayPolicy.followPanel, "1920xx1080", "0x800", "1600x900x10"] as [String?] {
                let screen = GuestDisplay.configureSessionDefault(view: ResolutionChoices.screen.pixels, knob: knob)
                precondition(screen.source == "panel" && screen.w == expected.w && screen.h == expected.h)
                precondition(latest?.0 == Int32(expected.w) && latest?.1 == Int32(expected.h))
            }
            for item in [expected, .init(w:1408,h:648), .init(w:1280,h:720), .init(w:1920,h:1080)] {
                let selected = GuestDisplay.configureSessionDefault(view:.init(width:1280,height:720),knob:item.value)
                precondition(selected.w == item.w && selected.h == item.h)
                precondition(String(cString:getenv("MADEIRA_SCREEN_W")) == String(item.w))
                precondition(String(cString:getenv("MADEIRA_SCREEN_H")) == String(item.h))
                precondition(latest?.0 == Int32(item.w) && latest?.1 == Int32(item.h))
            }
            let guest = CGSize(width:expected.w,height:expected.h)
            let view = CGRect(x:0,y:0,width:w,height:h)
            let rect = GameSurfaceLayout.rect(guest:guest,bounds:view,mode:.fit)
            precondition(rect.width <= view.width + 0.01 && rect.height <= view.height + 0.01)
            precondition(view.width - rect.width < 4 && view.height - rect.height < 4)
            let center = GameSurfaceLayout.map(point:.init(x:view.midX,y:view.midY),guest:guest,bounds:view,mode:.fit)
            precondition(abs(center.x-guest.width/2) < 0.01 && abs(center.y-guest.height/2) < 0.01)
            print("Panel \(w)x\(h) → \(expected.value), \(values.count) distinct modes")
        }
    }
}
