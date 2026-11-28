// Renders macos/Resources/AppIcon.icns  —  run: swift scripts/make-icon.swift
import AppKit
let sizes = [16, 32, 64, 128, 256, 512, 1024]
let set = URL(fileURLWithPath: "build/AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.09, rect = NSRect(x: inset, y: inset, width: s - 2*inset, height: s - 2*inset)
    let shape = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGradient(colors: [NSColor(red: 0.20, green: 0.45, blue: 1.0, alpha: 1),
                        NSColor(red: 0.05, green: 0.75, blue: 0.80, alpha: 1)])!.draw(in: shape, angle: -60)
    // glass highlight
    NSGraphicsContext.current!.saveGraphicsState(); shape.addClip()
    NSGradient(colors: [NSColor.white.withAlphaComponent(0.35), NSColor.white.withAlphaComponent(0)])!
        .draw(in: NSRect(x: rect.minX, y: rect.midY, width: rect.width, height: rect.height/2), angle: -90)
    NSGraphicsContext.current!.restoreGraphicsState()
    NSColor.white.withAlphaComponent(0.35).setStroke(); shape.lineWidth = max(1, s * 0.006); shape.stroke()
    let cfg = NSImage.SymbolConfiguration(pointSize: s * 0.42, weight: .bold)
        .applying(.init(paletteColors: [.white]))
    if let sym = NSImage(systemSymbolName: "arrow.up.arrow.down", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
        let r = NSRect(x: (s - sym.size.width)/2, y: (s - sym.size.height)/2, width: sym.size.width, height: sym.size.height)
        sym.draw(in: r)
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for px in sizes {
    if px <= 512 { try! render(px).write(to: set.appendingPathComponent("icon_\(px)x\(px).png")) }
    if px >= 32 { try! render(px).write(to: set.appendingPathComponent("icon_\(px/2)x\(px/2)@2x.png")) }
}
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", "macos/Resources/AppIcon.icns"]
try! p.run(); p.waitUntilExit()
print("wrote macos/Resources/AppIcon.icns")
