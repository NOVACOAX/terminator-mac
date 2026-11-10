#!/usr/bin/env swift
// Renders Resources/AppIcon.svg into AppIcon.icns and Resources/MenuBarGlyph.svg into template PNGs.
// Usage: swift scripts/make-icons.swift [iconset-dir]
// The generated Resources/AppIcon.icns and Resources/MenuBarGlyph*.png are committed, so normal
// builds do not need to run this.
import AppKit
import Foundation

let root = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
    .deletingLastPathComponent().deletingLastPathComponent()
let resources = root.appending(path: "Resources", directoryHint: .isDirectory)
let iconsetDir = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    : root.appending(path: "build/AppIcon.iconset", directoryHint: .isDirectory)

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

/// Draws `image` into an sRGB bitmap of exactly `pixels` x `pixels` and returns PNG data.
func png(_ image: NSImage, pixels: Int, template: Bool = false) -> Data {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: pixels * 4, bitsPerPixel: 32)
    else { fail("cannot create bitmap") }
    rep.size = NSSize(width: pixels, height: pixels)
    guard let context = NSGraphicsContext(bitmapImageRep: rep) else { fail("cannot create context") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    (template ? NSColor.white : NSColor.clear).set()
    NSRect(x: 0, y: 0, width: pixels, height: pixels).fill(using: .copy)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    if template, let p = rep.bitmapData {
        // Black on white -> black with alpha = darkness, which is what a template image needs.
        for i in 0..<(pixels * pixels) {
            let o = i * 4
            p[o + 3] = 255 - p[o]
            p[o] = 0; p[o + 1] = 0; p[o + 2] = 0
        }
    }
    guard let data = rep.representation(using: .png, properties: [:]) else { fail("cannot encode PNG") }
    return data
}

func load(_ name: String) -> NSImage {
    guard let image = NSImage(contentsOf: resources.appending(path: name)) else { fail("cannot load \(name)") }
    return image
}

// App icon -> iconset -> icns
let icon = load("AppIcon.svg")
let fm = FileManager.default
try? fm.removeItem(at: iconsetDir)
try fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
        try png(icon, pixels: base * scale).write(to: iconsetDir.appending(path: name))
    }
}
let icns = resources.appending(path: "AppIcon.icns")
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconsetDir.path, "-o", icns.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fail("iconutil failed") }

// Menu bar glyph: 18 pt template image at 1x and 2x.
let glyph = load("MenuBarGlyph.svg")
try png(glyph, pixels: 18, template: true).write(to: resources.appending(path: "MenuBarGlyph.png"))
try png(glyph, pixels: 36, template: true).write(to: resources.appending(path: "MenuBarGlyph@2x.png"))
print("Wrote \(icns.lastPathComponent), MenuBarGlyph.png, MenuBarGlyph@2x.png; iconset in \(iconsetDir.path)")
