import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Paint at each icon size so the Finder icon also stays legible in compact lists.
let sizes = [(16, "icp4"), (32, "icp5"), (64, "icp6"), (128, "ic07"), (256, "ic08"), (512, "ic09"), (1024, "ic10")]
var chunks = Data()
func appendHeader(_ tag: String, _ length: Int, to data: inout Data) {
    data.append(contentsOf: tag.utf8)
    var big = UInt32(length).bigEndian
    withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
}
let rgb = CGColorSpaceCreateDeviceRGB()
func col(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: 1)
}
for (size, tag) in sizes {
    let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                      space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.scaleBy(x: CGFloat(size) / 128, y: CGFloat(size) / 128)
    c.addPath(CGPath(roundedRect: CGRect(x: 7, y: 7, width: 114, height: 114),
                     cornerWidth: 26, cornerHeight: 26, transform: nil)); c.clip()
    func gradient(_ colors: [CGColor], _ from: CGPoint, _ to: CGPoint) {
        c.drawLinearGradient(CGGradient(colorsSpace: rgb, colors: colors as CFArray, locations: nil)!,
                             start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    gradient([col(0.10, 0.22, 0.20), col(0.24, 0.43, 0.32)], .zero, CGPoint(x: 115, y: 127))
    c.translateBy(x: 67, y: 66); c.rotate(by: -.pi / 8)
    func oval(_ x: Double, _ width: Double, _ height: Double) -> CGRect {
        CGRect(x: x-width/2, y: -height/2, width: width, height: height)
    }
    c.setFillColor(col(0.05, 0.13, 0.10)); c.fillEllipse(in: oval(-19, 45, 74))
    for x in -18...17 {
        c.setFillColor(col(0.94, 0.58, 0.37)); c.fillEllipse(in: oval(Double(x), 40, 63))
        c.setStrokeColor(x.isMultiple(of: 2) ? col(0.98, 0.72, 0.51) : col(0.72, 0.40, 0.25))
        c.setLineWidth(0.5); c.strokeEllipse(in: oval(Double(x), 40, 63))
    }
    let face = CGMutablePath(); face.addEllipse(in: oval(18, 47, 75))
    for i in 0..<5 {
        let a = Double(i) * .pi * 2 / 5 + 0.17
        for j in 0...12 {
            let t = a + Double(j) * 0.072
            let p = CGPoint(x: 18 + 18 * cos(t), y: 29 * sin(t))
            if j == 0 { face.move(to: p) } else { face.addLine(to: p) }
        }
        for j in (0...12).reversed() {
            let t = a + Double(j) * 0.072
            face.addLine(to: CGPoint(x: 18 + 8 * cos(t), y: 12 * sin(t)))
        }
        face.closeSubpath()
    }
    c.addPath(face); c.setFillColor(col(0.84, 0.91, 0.81)); c.fillPath(using: .evenOdd)
    c.setFillColor(col(0.13, 0.23, 0.18)); c.fillEllipse(in: oval(18, 8, 13))
    let bytes = NSMutableData()
    let dest = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, c.makeImage()!, nil)
    guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    appendHeader(tag, bytes.length + 8, to: &chunks); chunks.append(bytes as Data)
}
var result = Data()
appendHeader("icns", chunks.count + 8, to: &result); result.append(chunks)
try result.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
