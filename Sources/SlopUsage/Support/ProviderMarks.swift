#if canImport(AppKit)
import AppKit
#endif
import SwiftUI

struct ProviderIcon: View {
    let id: String
    let side: CGFloat
    var inset: CGFloat = 0.14

    var body: some View {
        Image(nsImage: ProviderMarks.image(for: id, side: PanelMetrics.scaled(side), inset: inset))
            .renderingMode(.template)
            .foregroundStyle(Theme.iconGray)
    }
}

/// The account badge cuts through the provider mark. Composite the two together.
struct AccountBadge: View {
    let text: String

    static func overhang(for text: String?) -> CGSize {
        guard let text else { return .zero }
        return CGSize(width: text.count > 1 ? 9 : 5, height: 2.5)
    }

    var body: some View {
        ZStack {
            Capsule().fill(Color.black)
                .padding(-1.25)
                .blendMode(.destinationOut)
            Capsule().fill(Color.black)
            Text(text)
                .font(.system(size: 6.5, weight: .heavy))
                .padding(.horizontal, 2)
                .frame(minWidth: 8, minHeight: 8)
                .foregroundStyle(Color.black)
                .blendMode(.destinationOut)
        }
        .fixedSize()
    }
}

/// An account's provider mark. An account mirrored from a CLIProxyAPI hub carries the hub's mark in the
/// bottom-trailing corner, cut out of the provider's mark so the two never touch.
struct AccountIcon: View {
    let provider: Provider
    let side: CGFloat
    var inset: CGFloat = 0.14

    @ViewBuilder
    var body: some View {
        if provider.hubHost == nil {
            ProviderIcon(id: provider.icon, side: side, inset: inset)
        } else {
            let badge = side * 0.52
            let offset = side * 0.08
            ProviderIcon(id: provider.icon, side: side, inset: inset)
                .mask {
                    Rectangle()
                        .overlay(alignment: .bottomTrailing) {
                            Circle()
                                .frame(width: badge * 1.24, height: badge * 1.24)
                                .offset(x: offset + badge * 0.12, y: offset + badge * 0.12)
                                .blendMode(.destinationOut)
                        }
                        .compositingGroup()
                }
                .overlay(alignment: .bottomTrailing) {
                    ProviderIcon(id: CLIProxyHub.markID, side: badge, inset: 0)
                        .offset(x: offset, y: offset)
                }
                .accessibilityLabel("Managed by CLIProxyAPI")
        }
    }
}

extension CGImage {
    /// The smallest box around everything drawn, or nil for an empty picture.
    var visibleBounds: CGRect? {
        let (width, height) = (self.width, self.height)
        guard width > 0, height > 0 else { return nil }
        var alpha = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(
            data: &alpha, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
        ) else { return nil }
        context.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))

        var minX = width, maxX = -1, minY = height, maxY = -1
        for y in 0..<height {
            let row = y * width
            for x in 0..<width where alpha[row + x] != 0 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }
}

#if os(macOS)
struct ProviderMark {
    let rep: NSImageRep
    let bounds: CGRect

    init?(contentsOf url: URL) {
        guard let rep = NSImage(contentsOf: url)?.representations.first, rep.size.width > 0, rep.size.height > 0 else { return nil }
        let pixels = 1024
        guard
            let raster = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0
            ),
            let context = NSGraphicsContext(bitmapImageRep: raster)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        rep.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        guard let cgImage = raster.cgImage, let box = cgImage.visibleBounds else { return nil }
        let unit = CGSize(width: rep.size.width / CGFloat(pixels), height: rep.size.height / CGFloat(pixels))
        self.rep = rep
        self.bounds = CGRect(
            x: box.minX * unit.width,
            y: (CGFloat(pixels) - box.maxY) * unit.height,
            width: box.width * unit.width,
            height: box.height * unit.height
        )
    }

    func fitted(side: CGFloat, inset: CGFloat) -> NSImage {
        let fitted = NSImage(size: NSSize(width: side, height: side), flipped: false) { square in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let target = square.insetBy(dx: square.width * inset, dy: square.height * inset)
            let scale = min(target.width / bounds.width, target.height / bounds.height)
            context.saveGState()
            context.translateBy(x: target.midX - bounds.midX * scale, y: target.midY - bounds.midY * scale)
            context.scaleBy(x: scale, y: scale)
            rep.draw(in: NSRect(origin: .zero, size: rep.size))
            context.restoreGState()
            return true
        }
        fitted.isTemplate = true
        return fitted
    }
}

@MainActor
enum ProviderMarks {
    private static var marks: [String: ProviderMark] = [:]
    private static var images: [String: NSImage] = [:]

    static func mark(for id: String) -> ProviderMark {
        if let cached = marks[id] { return cached }
        guard
            let url = Bundle.slopUsageResources.url(forResource: id, withExtension: "svg", subdirectory: "ProviderIcons"),
            let mark = ProviderMark(contentsOf: url)
        else { preconditionFailure("The bundled mark \(id).svg failed to load") }
        marks[id] = mark
        return mark
    }

    static func image(for id: String, side: CGFloat, inset: CGFloat) -> NSImage {
        let key = "\(id)@\(side)@\(inset)"
        if let cached = images[key] { return cached }
        let image = mark(for: id).fitted(side: side, inset: inset)
        images[key] = image
        return image
    }
}
#else
@MainActor
enum ProviderMarks {
    private static var images: [String: UIImage] = [:]

    static func image(for id: String, side: CGFloat, inset: CGFloat) -> UIImage {
        let key = "\(id)@\(side)@\(inset)"
        if let cached = images[key] { return cached }
        guard let mark = UIImage(named: id), let bounds = visibleBounds(of: mark) else {
            preconditionFailure("The bundled mark \(id).svg failed to load")
        }
        let square = CGRect(x: 0, y: 0, width: side, height: side)
        let target = square.insetBy(dx: side * inset, dy: side * inset)
        let scale = min(target.width / bounds.width, target.height / bounds.height)
        let image = UIGraphicsImageRenderer(size: square.size).image { _ in
            mark.draw(in: CGRect(
                x: target.midX - bounds.midX * scale, y: target.midY - bounds.midY * scale,
                width: mark.size.width * scale, height: mark.size.height * scale
            ))
        }.withRenderingMode(.alwaysTemplate)
        images[key] = image
        return image
    }

    /// Where the mark is inside its picture, in the picture's points.
    private static func visibleBounds(of mark: UIImage) -> CGRect? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let raster = UIGraphicsImageRenderer(size: CGSize(width: 512, height: 512), format: format).image { _ in
            mark.draw(in: CGRect(x: 0, y: 0, width: 512, height: 512))
        }
        guard let box = raster.cgImage?.visibleBounds else { return nil }
        let unit = CGSize(width: mark.size.width / 512, height: mark.size.height / 512)
        return CGRect(x: box.minX * unit.width, y: box.minY * unit.height, width: box.width * unit.width, height: box.height * unit.height)
    }
}
#endif
