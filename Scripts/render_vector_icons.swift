// Exact-size vector rasterization. No source bitmap, resizing, masking, or glow.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct Shape: Decodable { let name: String; let rect: [Double]; let color: String }
struct Variant: Decodable {
    let top: String; let bottom: String; let glass: Bool; let geometry: String
    let colors: [String: String]?
}
struct Geometry: Decodable { let rects: [String: [Double]]? }
struct Source: Decodable {
    let canvas: Double; let shapes: [Shape]; let variants: [String: Variant]
    let geometry_options: [String: Geometry]
}
struct Job: Decodable { let pixels: Int; let path: String }

func color(_ hex: String) -> CGColor {
    let value = UInt32(hex.dropFirst(), radix: 16)!
    return CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [
        CGFloat((value >> 16) & 255) / 255, CGFloat((value >> 8) & 255) / 255,
        CGFloat(value & 255) / 255, 1])!
}

let source = try JSONDecoder().decode(Source.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
let variant = source.variants[CommandLine.arguments[2]]!
let rects = source.geometry_options[variant.geometry]!.rects ?? [:]
let jobs = try JSONDecoder().decode([Job].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3])))
for job in jobs {
    let context = CGContext(data: nil, width: job.pixels, height: job.pixels,
        bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setShouldAntialias(true)
    context.translateBy(x: 0, y: CGFloat(job.pixels))
    context.scaleBy(x: CGFloat(job.pixels) / source.canvas, y: -CGFloat(job.pixels) / source.canvas)
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: [color(variant.top), color(variant.bottom)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0),
        end: CGPoint(x: 0, y: source.canvas), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    for shape in source.shapes {
        let r = rects[shape.name] ?? shape.rect
        let rect = CGRect(x: r[0], y: r[1], width: r[2], height: r[3])
        let radius = min(rect.width, rect.height) / 2
        let path = CGMutablePath()
        if rect.width >= rect.height {
            path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
            path.addArc(center: CGPoint(x: rect.maxX - radius, y: rect.midY), radius: radius,
                        startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
            path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
            path.addArc(center: CGPoint(x: rect.minX + radius, y: rect.midY), radius: radius,
                        startAngle: .pi / 2, endAngle: 3 * .pi / 2, clockwise: false)
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + radius))
            path.addArc(center: CGPoint(x: rect.midX, y: rect.minY + radius), radius: radius,
                        startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
            path.addArc(center: CGPoint(x: rect.midX, y: rect.maxY - radius), radius: radius,
                        startAngle: 0, endAngle: .pi, clockwise: false)
        }
        path.closeSubpath()
        context.addPath(path)
        context.setFillColor(color(variant.colors?[shape.name] ?? shape.color))
        context.fillPath()
    }
    let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: job.path) as CFURL,
        UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(destination))
}
print("Rendered \(jobs.count) PNG slots directly from vector geometry")
