import Foundation

enum DisplayPreset: Int, CaseIterable {
    case p720, p768, p600

    var width: Int { return [1280, 1366, 1024][rawValue] }
    var height: Int { return [720, 768, 600][rawValue] }
    var fps: Int { return 60 }
    var title: String { return ["720p60", "768p60", "600p60"][rawValue] }
    /// H.264 codes whole 16x16 macroblocks. 1366 and 600 are not multiples of 16, so encoders pad to this size
    /// and signal the crop in the SPS; the hardware decoder applies it.
    var codedWidth: Int { return (width + 15) & ~15 }
    var codedHeight: Int { return (height + 15) & ~15 }

    static func matching(width: Int, height: Int) -> DisplayPreset? {
        return allCases.first { $0.width == width && $0.height == height }
    }

    var plist: [String: Any] {
        return ["widthPixels": width, "heightPixels": height, "maxFPS": fps,
                "codedWidthPixels": codedWidth, "codedHeightPixels": codedHeight]
    }
}
