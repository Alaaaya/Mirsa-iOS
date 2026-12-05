// Offline image-resource inspection only. No UIKit, app launch, device, or accounts.
import Foundation
import CoreGraphics
import ImageIO

for path in CommandLine.arguments.dropFirst() {
    let url = URL(fileURLWithPath: path)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0,
              [kCGImageSourceShouldCache: true, kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
          (1...1024).contains(image.width), (1...1024).contains(image.height) else {
        fatalError("Invalid or oversized PNG resource \(url.lastPathComponent)")
    }
    var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
    pixels.withUnsafeMutableBytes { bytes in
        let bitmap = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmap) else {
            fatalError("PNG decode context failed")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
    }
    if url.lastPathComponent.hasPrefix("MirsaIcon") {
        precondition(stride(from: 3, to: pixels.count, by: 4).allSatisfy { pixels[$0] == 255 },
                     "Transparent alternate PNG \(url.lastPathComponent)")
    }
    print("DECODED \(url.lastPathComponent) \(image.width)x\(image.height)")
}
