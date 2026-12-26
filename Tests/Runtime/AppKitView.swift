// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
#if os(macOS)
import AppKit
#else
import UIKit
private typealias NSView = DeckAppKit.View
private typealias NSEvent = DeckMacEvent
private typealias NSGraphicsContext = DeckAppKit.GraphicsContext
#endif

/// Identical game-side code on both platforms.
@MainActor private final class TargetView: NSView {
    var useTopOrigin = false
    var target = CGPoint.zero
    var events: [String] = []
    override var isFlipped: Bool { useTopOrigin }
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        target = convert(event.locationInWindow, from: nil)
        events.append("down")
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        target = convert(event.locationInWindow, from: nil)
        events.append("drag")
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) { events.append("up") }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 124 { target.x += event.modifierFlags.contains(.shift) ? 8 : 1 }
        events.append("key\(event.keyCode)")
        setNeedsDisplay(bounds)
    }
    override func keyUp(with event: NSEvent) { events.append("release\(event.keyCode)") }
    override func draw(_ dirtyRect: CGRect) {
        let ctx = NSGraphicsContext.current!.cgContext
        ctx.setFillColor(red: 0.04, green: 0.12, blue: 0.19, alpha: 1)
        ctx.fill(bounds)
        ctx.setFillColor(red: 0.3, green: 1, blue: 0.66, alpha: 1)
        ctx.fill(CGRect(x: target.x - 12, y: target.y - 12, width: 24, height: 24))
    }
}

@MainActor enum AppKitViewCheck {
    static func run(flipped: Bool) -> String {
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 200)
        let view = TargetView(frame: bounds)
        view.useTopOrigin = flipped
        let ctx = CGContext(data: nil, width: 320, height: 200, bitsPerComponent: 8, bytesPerRow: 1280,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        #if os(macOS)
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                               windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        func key(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: 0,
                             context: nil, characters: "\u{f703}", charactersIgnoringModifiers: "\u{f703}",
                             isARepeat: false, keyCode: 124)!
        }
        view.mouseDown(with: mouse(.leftMouseDown, 80, 150))
        view.mouseDragged(with: mouse(.leftMouseDragged, 240, 50))
        view.mouseUp(with: mouse(.leftMouseUp, 240, 50))
        view.keyDown(with: key(.keyDown))
        view.keyUp(with: key(.keyUp))
        if flipped { ctx.translateBy(x: 0, y: 200); ctx.scaleBy(x: 1, y: -1) }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: flipped)
        view.draw(bounds)
        NSGraphicsContext.restoreGraphicsState()
        #else
        let surface = DeckAppKit.Surface(content: view)
        surface.frame = bounds
        surface.pointer(.leftMouseDown, at: CGPoint(x: 80, y: 50))
        surface.pointer(.leftMouseDragged, at: CGPoint(x: 240, y: 150))
        surface.pointer(.leftMouseUp, at: CGPoint(x: 240, y: 150))
        surface.key(UIKeyboardHIDUsage.keyboardRightArrow.rawValue, down: true, characters: "\u{f703}",
                    unmodified: "\u{f703}", flags: .shift)
        surface.releaseInput()
        ctx.translateBy(x: 0, y: 200)
        ctx.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(ctx)
        surface.draw(bounds)
        UIGraphicsPopContext()
        #endif
        precondition(view.events == ["down", "drag", "up", "key124", "release124"])
        precondition(view.target == CGPoint(x: 248, y: flipped ? 150 : 50))
        let data = Data(bytes: ctx.data!, count: ctx.height * ctx.bytesPerRow)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

#if os(macOS)
@main enum AppKitReference {
    @MainActor static func main() {
        let normal = AppKitViewCheck.run(flipped: false)
        let flipped = AppKitViewCheck.run(flipped: true)
        precondition(normal == flipped)
        print("AppKit mouse, drag, key and flipped drawing passed", normal)
    }
}
#endif
