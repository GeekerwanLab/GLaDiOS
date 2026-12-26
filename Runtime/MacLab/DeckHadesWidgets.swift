// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import UIKit

// Keep the SwiftUI value and its calling convention on the Swift side.
// The AppKit adapter lends us a desktop image and returns a retained
// CGImage, which remains valid if the original image is autoreleased.
@_silgen_name("DeckHadesCopyCGImage")
private func copyCGImage(_ object: UnsafeRawPointer) -> UnsafeRawPointer?

@_silgen_name("DeckHadesImage")
public func deckHadesImage(_ image: consuming AnyObject) -> SwiftUI.Image {
    if let native = image as? UIImage { return Image(uiImage: native) }
    return withExtendedLifetime(image) {
        let pointer = Unmanaged.passUnretained(image).toOpaque()
        guard let cg = copyCGImage(pointer) else { return Image(uiImage: UIImage()) }
        let value = Unmanaged<CGImage>.fromOpaque(cg).takeRetainedValue()
        return Image(uiImage: UIImage(cgImage: value))
    }
}
