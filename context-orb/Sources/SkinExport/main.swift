import AppKit

// Export the original AppKit liquid, glass and rim for the Windows painter.
let destination = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
let app = NSApplication.shared
let tile = 88
let frames = 16
let fills = 21
let view = OrbView(frame: NSRect(x: 0, y: 0, width: tile, height: tile))
let colorSpace = CGColorSpaceCreateDeviceRGB()

for level in [ContextLevel.idle, .peak, .warm, .compact, .reset] {
    guard let sheet = CGContext(data: nil, width: tile * frames, height: tile * fills, bitsPerComponent: 8,
                               bytesPerRow: 0, space: colorSpace,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { fatalError("Could not create orb texture") }
    for row in 0..<fills {
        for frame in 0..<frames {
            autoreleasepool {
                view.renderSkin(level: level, fill: CGFloat(row) / CGFloat(fills - 1),
                                phase: CGFloat(frame) * 2 * .pi / CGFloat(frames))
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: bitmap)
                guard let image = bitmap.cgImage else { return }
                sheet.draw(image, in: CGRect(x: tile * frame, y: tile * (fills - 1 - row), width: tile, height: tile))
            }
        }
    }
    guard let image = sheet.makeImage(),
          let output = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { fatalError("Could not encode orb texture") }
    try output.write(to: destination.appendingPathComponent("\(level.rawValue).png"))
}
