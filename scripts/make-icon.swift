// Draws the app icon: a charging cable's plug on an orange field.
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
let set = FileManager.default.temporaryDirectory.appendingPathComponent("pdc005-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }
func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px), box = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    let shape = NSBezierPath(roundedRect: box, xRadius: s * 0.18, yRadius: s * 0.18)
    NSGradient(starting: NSColor(red: 1, green: 0.62, blue: 0.2, alpha: 1), ending: NSColor(red: 0.9, green: 0.36, blue: 0.08, alpha: 1))!.draw(in: shape, angle: -90)
    let c = NSImage.SymbolConfiguration(pointSize: s * 0.42, weight: .semibold).applying(.init(paletteColors: [.white]))
    let i = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)!.withSymbolConfiguration(c)!
    i.draw(in: NSRect(x: (s - i.size.width) / 2, y: (s - i.size.height) / 2, width: i.size.width, height: i.size.height))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
for p in [16, 32, 128, 256, 512] {
    try draw(p).write(to: set.appendingPathComponent("icon_\(p)x\(p).png"))
    try draw(p * 2).write(to: set.appendingPathComponent("icon_\(p)x\(p)@2x.png"))
}
let t = Process()
t.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
t.arguments = ["-c", "icns", set.path, "-o", out.path]
try t.run(); t.waitUntilExit()
exit(t.terminationStatus)
