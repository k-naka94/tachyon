import SwiftUI

#if os(macOS)
import AppKit
typealias Picture = NSImage
typealias Representable = NSViewRepresentable
#else
import UIKit
typealias Picture = UIImage
typealias Representable = UIViewRepresentable
#endif

extension Image {
    init(picture: Picture) {
        #if os(macOS)
        self.init(nsImage: picture)
        #else
        self.init(uiImage: picture)
        #endif
    }
}

extension Color {
    init(hex: UInt32, _ opacity: Double = 1) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, opacity: opacity)
    }
}
