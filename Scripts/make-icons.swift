// Рисует значки обоих приложений. Запуск из корня проекта: swift Scripts/make-icons.swift
import AppKit

func draw(side: Int, mac: Bool) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let context = NSGraphicsContext.current!.cgContext
    let s = CGFloat(side)
    // На Mac значок — скруглённый квадрат с полями и тенью; на iOS система сама обрезает углы.
    let plate = mac ? CGRect(x: s * 0.098, y: s * 0.098, width: s * 0.804, height: s * 0.804) : CGRect(x: 0, y: 0, width: s, height: s)
    let shape = CGPath(roundedRect: plate, cornerWidth: mac ? plate.width * 0.225 : 0, cornerHeight: mac ? plate.width * 0.225 : 0, transform: nil)
    if mac {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        context.addPath(shape)
        context.setFillColor(NSColor.black.cgColor)
        context.fillPath()
        context.restoreGState()
    }
    context.saveGState()
    context.addPath(shape)
    context.clip()
    let space = CGColorSpaceCreateDeviceRGB()
    let background = CGGradient(colorsSpace: space, colors: [NSColor(red: 0.13, green: 0.18, blue: 0.32, alpha: 1).cgColor,
                                                              NSColor(red: 0.03, green: 0.035, blue: 0.06, alpha: 1).cgColor] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(background, start: CGPoint(x: plate.midX, y: plate.maxY), end: CGPoint(x: plate.midX, y: plate.minY), options: [])
    let glow = CGGradient(colorsSpace: space, colors: [NSColor(red: 0.40, green: 0.66, blue: 1, alpha: 0.55).cgColor,
                                                        NSColor(red: 0.40, green: 0.66, blue: 1, alpha: 0).cgColor] as CFArray, locations: [0, 1])!
    context.drawRadialGradient(glow, startCenter: CGPoint(x: plate.midX, y: plate.minY + plate.height * 0.66), startRadius: 0,
                               endCenter: CGPoint(x: plate.midX, y: plate.minY + plate.height * 0.66), endRadius: plate.width * 0.5, options: [])
    let violet = CGGradient(colorsSpace: space, colors: [NSColor(red: 0.55, green: 0.32, blue: 0.85, alpha: 0.35).cgColor,
                                                          NSColor(red: 0.55, green: 0.32, blue: 0.85, alpha: 0).cgColor] as CFArray, locations: [0, 1])!
    context.drawRadialGradient(violet, startCenter: CGPoint(x: plate.maxX, y: plate.minY + plate.height * 0.2), startRadius: 0,
                               endCenter: CGPoint(x: plate.maxX, y: plate.minY + plate.height * 0.2), endRadius: plate.width * 0.55, options: [])

    // Пульт: стеклянная пластина с кольцом сенсорной панели и двумя кнопками.
    let u = plate.width
    let body = CGRect(x: plate.midX - u * 0.17, y: plate.minY + u * 0.14, width: u * 0.34, height: u * 0.72)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: u * 0.105, cornerHeight: u * 0.105, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -u * 0.02), blur: u * 0.06, color: NSColor.black.withAlphaComponent(0.5).cgColor)
    context.addPath(bodyPath)
    context.setFillColor(NSColor(white: 1, alpha: 0.16).cgColor)
    context.fillPath()
    context.restoreGState()
    context.saveGState()
    context.addPath(bodyPath)
    context.clip()
    let sheen = CGGradient(colorsSpace: space, colors: [NSColor(white: 1, alpha: 0.42).cgColor, NSColor(white: 1, alpha: 0.10).cgColor] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(sheen, start: CGPoint(x: body.minX, y: body.maxY), end: CGPoint(x: body.maxX, y: body.minY), options: [])
    context.restoreGState()
    context.addPath(bodyPath)
    context.setStrokeColor(NSColor(white: 1, alpha: 0.55).cgColor)
    context.setLineWidth(max(1, u * 0.008))
    context.strokePath()

    let pad = CGRect(x: body.midX - u * 0.115, y: body.maxY - u * 0.285, width: u * 0.23, height: u * 0.23)
    context.setFillColor(NSColor(white: 1, alpha: 0.95).cgColor)
    context.fillEllipse(in: pad)
    context.setFillColor(NSColor(red: 0.08, green: 0.11, blue: 0.2, alpha: 1).cgColor)
    context.fillEllipse(in: pad.insetBy(dx: u * 0.06, dy: u * 0.06))
    for (index, x) in [body.midX - u * 0.065, body.midX + u * 0.065].enumerated() {
        let button = CGRect(x: x - u * 0.042, y: body.minY + u * 0.235, width: u * 0.084, height: u * 0.084)
        context.setFillColor(index == 0 ? NSColor(white: 1, alpha: 0.9).cgColor : NSColor(red: 0.40, green: 0.66, blue: 1, alpha: 1).cgColor)
        context.fillEllipse(in: button)
    }
    let bar = CGRect(x: body.midX - u * 0.042, y: body.minY + u * 0.075, width: u * 0.084, height: u * 0.12)
    context.addPath(CGPath(roundedRect: bar, cornerWidth: u * 0.042, cornerHeight: u * 0.042, transform: nil))
    context.setFillColor(NSColor(white: 1, alpha: 0.5).cgColor)
    context.fillPath()
    context.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func write(_ data: Data, _ path: String) {
    try! data.write(to: URL(fileURLWithPath: path))
}

write(draw(side: 1024, mac: false), "Phone/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
var images = [[String: String]]()
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let name = "icon-\(points)@\(scale)x.png"
    write(draw(side: points * scale, mac: true), "Mac/Assets.xcassets/AppIcon.appiconset/\(name)")
    images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
}
let info: [String: Any] = ["version": 1, "author": "xcode"]
write(try! JSONSerialization.data(withJSONObject: ["images": images, "info": info], options: [.prettyPrinted, .sortedKeys]),
      "Mac/Assets.xcassets/AppIcon.appiconset/Contents.json")
let phone: [String: Any] = ["images": [["idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": "icon-1024.png"]], "info": info]
write(try! JSONSerialization.data(withJSONObject: phone, options: [.prettyPrinted, .sortedKeys]), "Phone/Assets.xcassets/AppIcon.appiconset/Contents.json")
print("значки готовы")
