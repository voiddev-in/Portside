#!/usr/bin/env swift
// Rebuild with `swift GenerateIcon.swift`. All artwork is drawn in a 1024 pt square.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ rgb: Int, _ opacity: CGFloat = 1) -> CGColor {
    let components = [16, 8, 0].map { CGFloat(rgb >> $0 & 255) / 255 }
    return CGColor(colorSpace: srgb, components: components + [opacity])!
}
func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

extension CGContext {
    func layer(_ body: () -> Void) {
        saveGState()
        body()
        restoreGState()
    }

    func fill(_ path: CGPath, _ paint: CGColor) {
        setFillColor(paint)
        addPath(path)
        fillPath()
    }

    func outline(_ path: CGPath, _ width: CGFloat, _ paint: CGColor) {
        setStrokeColor(paint)
        setLineWidth(width)
        addPath(path)
        strokePath()
    }

    func shade(_ path: CGPath, _ start: CGPoint, _ end: CGPoint,
               _ colors: [CGColor], _ stops: [CGFloat]? = nil) {
        layer {
            addPath(path)
            clip()
            let gradient = CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: stops)!
            drawLinearGradient(gradient, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }

    func glow(_ center: CGPoint, _ radius: CGFloat, _ hue: Int, _ strength: CGFloat) {
        let colors = [color(hue, strength), color(hue, 0)]
        let gradient = CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: nil)!
        drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center,
                           endRadius: radius, options: [])
    }

    func shadow(_ y: CGFloat, _ blur: CGFloat, _ opacity: CGFloat) {
        let scale = abs(ctm.a)
        setShadow(offset: CGSize(width: 0, height: -y * scale), blur: blur * scale, color: color(0x020e2e, opacity))
    }
}

func squircle(_ inset: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let width = 1024 - 2 * inset
    var transform = CGAffineTransform(translationX: inset, y: inset).scaledBy(x: width, y: width)
    path.move(to: point(0.5, 0).applying(transform))
    for _ in 0..<4 {
        path.addLine(to: point(0.66, 0).applying(transform))
        path.addCurve(to: point(1, 0.34).applying(transform),
                      control1: point(0.922, 0).applying(transform),
                      control2: point(1, 0.078).applying(transform))
        transform = transform.translatedBy(x: 1, y: 0).rotated(by: .pi / 2)
    }
    path.closeSubpath()
    return path
}

func drawTile(_ context: CGContext, inset: CGFloat) {
    let tile = squircle(inset)
    context.layer {
        context.shadow(14, 24, 0.4)
        context.fill(tile, color(0x061638))
    }
    context.shade(tile, point(300, 70), point(705, 915),
                  [color(0x08b7b8), color(0x01647d), color(0x07395a), color(0x111c49)])
    context.layer {
        context.addPath(tile)
        context.clip()
        context.glow(point(194, 114), 550, 0x50f9d2, 0.66)
        context.glow(point(927, 705), 500, 0x2864f6, 0.48)
        context.glow(point(223, 916), 430, 0x046d92, 0.48)
        context.outline(tile, 9, color(0xebffff, 0.32))
        context.outline(squircle(inset + 6), 4, color(0x04233f, 0.17))
    }
}

func drawServer(_ c: CGContext, centerY y: CGFloat, compact: Bool) {
    let w: CGFloat = 321, h: CGFloat = 146
    let depth: CGFloat = 128, corner: CGFloat = 44
    let slope = h / w, rise = slope * corner, side = w - corner / 2
    c.layer {
        c.translateBy(x: 512, y: y)
        // The roundover of each corner continues from the top down both sides.
        func shell(_ height: CGFloat) -> CGPath {
            let path = CGMutablePath()
            path.move(to: point(-corner, -h + rise))
            path.addQuadCurve(to: point(corner, -h + rise), control: point(0, -h))
            path.addLine(to: point(w - corner, -rise))
            path.addQuadCurve(to: point(side, 0), control: point(side, -rise / 2))
            path.addLine(to: point(side, height))
            path.addQuadCurve(to: point(w - corner, height + rise), control: point(side, height + rise / 2))
            path.addLine(to: point(corner, height + h - rise))
            path.addQuadCurve(to: point(-corner, height + h - rise), control: point(0, height + h))
            path.addLine(to: point(-w + corner, height + rise))
            path.addQuadCurve(to: point(-side, height), control: point(-side, height + rise / 2))
            path.addLine(to: point(-side, 0))
            path.addQuadCurve(to: point(-w + corner, -rise), control: point(-side, -rise / 2))
            path.closeSubpath()
            return path
        }
        let body = shell(depth)
        c.layer {
            c.shadow(22, 34, 0.74)
            c.fill(body, color(0x0a2947))
        }
        c.shade(body, point(-side, 0), point(side, 0),
                [color(0xa9e6eb), color(0xe5fffa), color(0xb1e4ed), color(0xdafaff),
                 color(0x78bacf), color(0x73a3d2), color(0xb4d8ff)],
                [0, 0.05, 0.439, 0.478, 0.538, 0.94, 1])
        c.outline(body, 2, color(0xeaffff, 0.64))
        let cap = shell(0)
        c.shade(cap, point(-34, -h), point(28, h),
                [color(0xe5fffa), color(0xffffff), color(0xe0f5ff)])
        c.outline(cap, 4, color(0xffffff, 0.95))

        // Recessed lights on the left and a card slot on the right.
        for sign: CGFloat in [-1, 1] {
            c.layer {
                c.concatenate(CGAffineTransform(a: 1, b: -slope * sign, c: 0, d: 1, tx: 0, ty: h + depth / 2))
                func aperture(_ x: CGFloat, _ length: CGFloat, _ width: CGFloat, _ tint: Int) {
                    let rect = CGRect(x: x - length / 2, y: -width / 2, width: length, height: width)
                    let hole = CGPath(roundedRect: rect, cornerWidth: width / 2, cornerHeight: width / 2, transform: nil)
                    c.layer {
                        c.translateBy(x: 0, y: 3)
                        c.fill(hole, color(0xffffff, 0.8))
                    }
                    c.shade(hole, point(0, -width / 2), point(0, width / 2),
                            [color(0x042540), color(tint)])
                }
                if sign < 0 {
                    let diameter: CGFloat = compact ? 70 : 42
                    aperture(-220, diameter, diameter, 0x00ac9f)
                    if !compact { aperture(-151, diameter, diameter, 0x247399) }
                } else {
                    aperture(166, 179, compact ? 52 : 34, 0x185581)
                }
            }
        }
    }
}

func render(_ pixels: Int) -> CGImage {
    let scale = CGFloat(pixels) / 1024
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                      bytesPerRow: 0, space: srgb,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.translateBy(x: 0, y: CGFloat(pixels))
    c.scaleBy(x: scale, y: -scale)
    drawTile(c, inset: 100)
    drawServer(c, centerY: 553, compact: pixels <= 32)
    drawServer(c, centerY: 344, compact: pixels <= 32)
    return c.makeImage()!
}

let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let source = temporary.appendingPathComponent("Portside.iconset")
try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temporary) }
for size in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let filename = "icon_\(size)x\(size)\(scale == 1 ? "" : "@2x").png"
        let png = source.appendingPathComponent(filename)
        let destination = CGImageDestinationCreateWithURL(png as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, render(size * scale), nil)
        precondition(CGImageDestinationFinalize(destination))
    }
}
let compiler = Process()
compiler.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
compiler.arguments = ["-c", "icns", source.path, "-o", directory.appendingPathComponent("Portside.icns").path]
try compiler.run()
compiler.waitUntilExit()
guard compiler.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
