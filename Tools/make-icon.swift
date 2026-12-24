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

// A clock whose rim is a repeating arrow: work that runs on a schedule.
let center = NSPoint(x: 512, y: 512)
NSColor.white.setStroke()

let rim = NSBezierPath()
rim.lineWidth = 56
rim.lineCapStyle = .round
rim.appendArc(withCenter: center, radius: 250, startAngle: 70, endAngle: 20, clockwise: false)
rim.stroke()

// Arrowhead where the rim ends, pointing the way it travels.
let end = 20.0 * .pi / 180
let tip = NSPoint(x: center.x + 250 * cos(end), y: center.y + 250 * sin(end))
let along = NSPoint(x: -sin(end), y: cos(end))
let out = NSPoint(x: cos(end), y: sin(end))
let head = NSBezierPath()
head.move(to: NSPoint(x: tip.x + along.x * 92, y: tip.y + along.y * 92))
head.line(to: NSPoint(x: tip.x + out.x * 72, y: tip.y + out.y * 72))
head.line(to: NSPoint(x: tip.x - out.x * 72, y: tip.y - out.y * 72))
head.close()
NSColor.white.setFill()
head.fill()

let hands = NSBezierPath()
hands.lineWidth = 48
hands.lineCapStyle = .round
hands.lineJoinStyle = .round
hands.move(to: NSPoint(x: 512, y: 660))
hands.line(to: center)
hands.line(to: NSPoint(x: 612, y: 452))
hands.stroke()

// The status badge: a green tick.
let badge = NSBezierPath(ovalIn: NSRect(x: 590, y: 180, width: 250, height: 250))
NSColor(red: 0.24, green: 0.80, blue: 0.44, alpha: 1).setFill()
badge.fill()
let tick = NSBezierPath()
tick.lineWidth = 36
tick.lineCapStyle = .round
tick.lineJoinStyle = .round
tick.move(to: NSPoint(x: 656, y: 308))
tick.line(to: NSPoint(x: 698, y: 266))
tick.line(to: NSPoint(x: 776, y: 346))
tick.stroke()

try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
