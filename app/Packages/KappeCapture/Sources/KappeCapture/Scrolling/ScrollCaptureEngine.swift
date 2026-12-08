// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation

/// The stitcher behind a live scrolling capture (Scrolling.png). Frames arrive about 8 times a second;
/// a frame whose pixels equal the last one received is not fed to the stitcher. Each call returns what
/// the preview panel shows, with a new preview image only when its visible part changed.
public actor ScrollCaptureEngine {
    public struct Update: @unchecked Sendable {   // CGImage is immutable
        /// nil: the frame had the same pixels as the last one and was not fed to the stitcher.
        public let result: ScrollStitcher.FrameResult?
        public let width: Int
        public let height: Int
        /// Frames that added to the result.
        public let frames: Int
        /// Joins in result rows, the first (0) included.
        public let seams: [Int]
        public let stickyTop: Int
        public let stickyBottom: Int
        public let reachedLimit: Bool
        /// The top of the result scaled to the preview width; nil when unchanged since the last update.
        public let preview: CGImage?
    }

    private let stitcher: ScrollStitcher
    private let previewWidth: Int
    private let previewAspect: Double
    private var lastPixels: Data?
    private var previewRows = 0

    /// `previewSize`: the preview box in pixels (its width is the scale; its height says how much of the
    /// top of the page it can show).
    public init(maxHeight: Int = ScrollStitcher.maxHeight, previewSize: CGSize) {
        stitcher = ScrollStitcher(maxHeight: maxHeight)
        previewWidth = max(1, Int(previewSize.width.rounded()))
        previewAspect = Double(previewSize.height / max(1, previewSize.width))
    }

    public func add(_ frame: FrozenImage) -> Update {
        let image = frame.image
        let pixels = image.dataProvider?.data as Data?
        var result: ScrollStitcher.FrameResult?
        if pixels == nil || pixels != lastPixels {
            lastPixels = pixels
            result = stitcher.add(image)
        }
        return update(result)
    }

    /// The stitched image at native pixels.
    public func finish() -> FrozenImage? {
        stitcher.result().map(FrozenImage.init)
    }

    private func update(_ result: ScrollStitcher.FrameResult?) -> Update {
        var preview: CGImage?
        let visible = Int((Double(stitcher.width) * previewAspect).rounded(.up))
        let rows = min(stitcher.height, visible)
        if rows > previewRows, let top = stitcher.top(rows: rows) {
            previewRows = rows
            preview = Self.scaled(top, width: min(previewWidth, top.width))
        }
        return Update(result: result, width: stitcher.width, height: stitcher.height, frames: stitcher.acceptedFrames,
                      seams: stitcher.seams, stickyTop: stitcher.stickyTop, stickyBottom: stitcher.stickyBottom,
                      reachedLimit: stitcher.reachedLimit, preview: preview)
    }

    static func scaled(_ image: CGImage, width: Int) -> CGImage? {
        guard width > 0, image.width > 0 else { return nil }
        if width == image.width { return image }
        let height = max(1, Int((Double(image.height) * Double(width) / Double(image.width)).rounded()))
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}
