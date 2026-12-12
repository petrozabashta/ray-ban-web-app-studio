public struct PixelSize: Sendable, Equatable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var isValid: Bool {
        width > 0 && height > 0
    }
}

public struct NormalizedPoint: Sendable, Equatable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let center = NormalizedPoint(x: 0.5, y: 0.5)
}

public struct PixelRect: Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct PixelTileSlice: Sendable, Equatable {
    public let origin: Int
    public let validLength: Int
    public let discardLeading: Int
    public let discardTrailing: Int

    public init(
        origin: Int,
        validLength: Int,
        discardLeading: Int,
        discardTrailing: Int
    ) {
        self.origin = origin
        self.validLength = validLength
        self.discardLeading = discardLeading
        self.discardTrailing = discardTrailing
    }
}

public enum FrameOrientation: Sendable {
    case up
    case right
    case down
    case left
}

public enum DisplayGeometry {
    public static let displaySize = PixelSize(width: 600, height: 600)

    public static func orientedSize(_ size: PixelSize, orientation: FrameOrientation) -> PixelSize? {
        guard size.isValid else { return nil }
        switch orientation {
        case .left, .right:
            return PixelSize(width: size.height, height: size.width)
        case .up, .down:
            return size
        }
    }

    public static func squareCrop(
        source: PixelSize,
        zoom: Double,
        center: NormalizedPoint = .center
    ) -> PixelRect? {
        guard source.isValid,
              zoom.isFinite,
              center.x.isFinite,
              center.y.isFinite
        else {
            return nil
        }

        let clampedZoom = min(max(zoom, 1), 10)
        let side = Double(min(source.width, source.height)) / clampedZoom
        let width = Double(source.width)
        let height = Double(source.height)
        let centerX = min(max(center.x * width, side / 2), width - side / 2)
        let centerY = min(max(center.y * height, side / 2), height - side / 2)

        return PixelRect(
            x: centerX - side / 2,
            y: centerY - side / 2,
            width: side,
            height: side
        )
    }

    public static func maximumDetailPreservingZoom(
        source: PixelSize,
        target: PixelSize = displaySize
    ) -> Double? {
        guard source.isValid, target.isValid else { return nil }
        return Double(min(source.width, source.height))
            / Double(min(target.width, target.height))
    }

    public static func tileSlices(
        length: Int,
        tileLength: Int,
        overlap: Int,
        maximumCount: Int
    ) -> [PixelTileSlice]? {
        guard length > 0,
              tileLength > 0,
              overlap >= 0,
              overlap < tileLength,
              maximumCount > 0
        else {
            return nil
        }

        var origins = [0]
        var origin = 0
        let step = tileLength - overlap
        while tileLength < length - origin {
            let (nextOrigin, overflow) = origin.addingReportingOverflow(step)
            guard !overflow, nextOrigin > origin else { return nil }
            origins.append(nextOrigin)
            guard origins.count <= maximumCount else { return nil }
            origin = nextOrigin
        }

        return origins.enumerated().map { index, tileOrigin in
            let leadingOverlap = index == 0
                ? 0
                : (tileLength - (tileOrigin - origins[index - 1])) / 2
            let trailingOverlap = index == origins.count - 1
                ? 0
                : (tileLength - (origins[index + 1] - tileOrigin)) / 2
            return PixelTileSlice(
                origin: tileOrigin,
                validLength: min(tileLength, length - tileOrigin),
                discardLeading: leadingOverlap,
                discardTrailing: trailingOverlap
            )
        }
    }
}
