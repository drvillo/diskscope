// Original DiskScope artwork. From repo root: swift Assets/Icon.swift
import CoreGraphics
import Foundation
import ImageIO

let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let canvas = CGContext(
  data: nil, width: 1024, height: 1024, bitsPerComponent: 8,
  bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ hex: Int) -> CGColor {
  let channels = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
  return CGColor(colorSpace: rgb, components: channels + [1])!
}
func shade(_ path: CGPath, _ colors: [Int]) {
  canvas.saveGState()
  canvas.addPath(path)
  canvas.clip()
  let rect = path.boundingBoxOfPath
  let gradient = CGGradient(colorsSpace: rgb, colors: colors.map(color) as CFArray, locations: nil)!
  canvas.drawLinearGradient(
    gradient, start: CGPoint(x: rect.minX, y: rect.maxY),
    end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
  canvas.restoreGState()
}
func disk(_ radius: CGFloat) -> CGPath {
  CGPath(
    ellipseIn: CGRect(x: 512 - radius, y: 512 - radius, width: radius * 2, height: radius * 2),
    transform: nil)
}
let tile = CGPath(
  roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
  cornerWidth: 188, cornerHeight: 188, transform: nil)
canvas.saveGState()
canvas.setShadow(offset: CGSize(width: 0, height: -15), blur: 30)
canvas.addPath(tile)
canvas.fillPath()
canvas.restoreGState()
shade(tile, [0x534ad3, 0x282466, 0x11153d])
shade(disk(336), [0x161335, 0x524d9d])
shade(disk(320), [0xffffff, 0xb7d4ff, 0xe7f7ff, 0x879bd8])
shade(disk(280), [0xc0cef3, 0xfaffff, 0xb4c7fe, 0xeefeff])
canvas.saveGState()
canvas.addPath(disk(320))
canvas.clip()
for (rect, ink) in [
  (CGRect(x: 500, y: 500, width: 340, height: 340), 0x26205b),
  (CGRect(x: 528, y: 528, width: 144, height: 314), 0x16e7cb),
  (CGRect(x: 696, y: 528, width: 144, height: 96), 0x28b7ee),
  (CGRect(x: 696, y: 648, width: 144, height: 190), 0x867aff),
] {
  canvas.setFillColor(color(ink))
  canvas.fill(rect)
}
canvas.restoreGState()
shade(disk(110), [0x312977, 0x181844])
shade(disk(65), [0x98fff5, 0x03c5b7])
let target = URL(fileURLWithPath: "Assets/DiskScope.png")
let png = CGImageDestinationCreateWithURL(target as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(png, canvas.makeImage()!, nil)
precondition(CGImageDestinationFinalize(png))
