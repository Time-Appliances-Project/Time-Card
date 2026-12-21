// SPDX-License-Identifier: BSD-3-Clause
// Run 'swift BuildStudioIcons.swift' from DRV on macOS after replacing the iOS icon.
// Package only Studio artwork. Device Manager and DriverKit assets stay independent.
import AppKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let master = root.appendingPathComponent("iOS/Studio/Assets.xcassets/AppIcon.appiconset/Icon.png")
let catalog = root.appendingPathComponent("MacOS/App/Assets.xcassets")
let windows = root.appendingPathComponent("Windows/assets")
guard let source = NSBitmapImageRep(data: try Data(contentsOf: master))?.cgImage,
      source.width == 1024, source.height == 1024 else { fatalError("Expected 1024 by 1024 Studio icon") }

func png(_ size: Int, dock: Bool = false) -> Data {
    let side = CGFloat(size)
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let inset = dock ? (side * 0.09765625).rounded() : 0
    let rect = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: inset, dy: inset)
    let radius = rect.width * 0.22
    let outline = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
    if dock {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -0.013 * side), blur: side * 0.025,
                          color: CGColor(gray: 0, alpha: 0.24))
        context.addPath(outline)
        context.setFillColor(CGColor(red: 0.13, green: 0.29, blue: 0.65, alpha: 1))
        context.fillPath()
        context.restoreGState()
    }
    context.addPath(outline)
    context.clip()
    context.interpolationQuality = .high
    context.draw(source, in: rect)
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

struct Catalog: Decodable {
    struct Entry: Decodable { let filename, size, scale: String }
    let images: [Entry]
}
let dock = catalog.appendingPathComponent("AppIcon.appiconset")
let entries = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: dock.appendingPathComponent("Contents.json")))
for entry in entries.images {
    let size = Int(entry.size.split(separator: "x")[0])! * Int(entry.scale.dropLast())!
    try png(size, dock: true).write(to: dock.appendingPathComponent(entry.filename), options: .atomic)
}
let splash = catalog.appendingPathComponent("TimeCardArtwork.imageset")
try png(512).write(to: splash.appendingPathComponent("timecard.png"), options: .atomic)
try png(1024).write(to: splash.appendingPathComponent("timecard@2x.png"), options: .atomic)
try png(512).write(to: windows.appendingPathComponent("timecard-app-icon.png"), options: .atomic)

// ICO directory followed by lossless PNG representations at native Windows sizes.
let sizes = [16, 20, 24, 32, 40, 48, 64, 96, 128, 256]
var directory = Data([0, 0, 1, 0, UInt8(sizes.count), 0])
var payload = Data()
for size in sizes {
    let image = png(size)
    let side = UInt8(truncatingIfNeeded: size) // ICO encodes 256 as zero.
    directory.append(contentsOf: [side, side, 0, 0, 1, 0, 32, 0])
    for field in [image.count, 6 + 16 * sizes.count + payload.count] {
        withUnsafeBytes(of: UInt32(field).littleEndian) { directory.append(contentsOf: $0) }
    }
    payload.append(image)
}
try (directory + payload).write(to: windows.appendingPathComponent("timecard-app.ico"), options: .atomic)
