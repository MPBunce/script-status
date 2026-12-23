// Draws the app icon. Usage: swift Tools/make-icon.swift out.png
import AppKit

let size = 1024.0
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                              samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                              bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)

let card = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(starting: NSColor(red: 0.09, green: 0.11, blue: 0.16, alpha: 1),
           ending: NSColor(red: 0.20, green: 0.25, blue: 0.36, alpha: 1))!.draw(in: card, angle: 90)

// A prompt: chevron and cursor.
let prompt = NSBezierPath()
prompt.lineWidth = 64
prompt.lineCapStyle = .round
prompt.lineJoinStyle = .round
prompt.move(to: NSPoint(x: 280, y: 650))
prompt.line(to: NSPoint(x: 430, y: 512))
prompt.line(to: NSPoint(x: 280, y: 374))
prompt.move(to: NSPoint(x: 500, y: 374))
prompt.line(to: NSPoint(x: 660, y: 374))
NSColor.white.setStroke()
prompt.stroke()

// The status light.
NSColor(red: 0.24, green: 0.84, blue: 0.45, alpha: 1).setFill()
NSBezierPath(ovalIn: NSRect(x: 660, y: 640, width: 140, height: 140)).fill()

try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
