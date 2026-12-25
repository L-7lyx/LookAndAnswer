import CoreGraphics
import Foundation
import Vision

/// 本机 OCR：只调用 Apple Vision 的 RecognizeTextRequest，图片不离开这台电脑。
enum TextRecognizer {
    struct Line {
        let text: String
        let box: CGRect
    }

    static func recognize(cgImage: CGImage) async throws -> OCRResult {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = false
        request.recognitionLanguages = [
            Locale.Language(identifier: "zh-Hans"),
            Locale.Language(identifier: "en-US")
        ]

        let observations = try await request.perform(on: cgImage)

        let lines: [Line] = observations.compactMap { observation in
            guard let candidate = observation.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return Line(text: text, box: observation.boundingBox.cgRect)
        }

        let ordered = arrangeReadingOrder(lines)
        let text = ordered.map(\.text).joined(separator: "\n")
        return OCRResult(text: text, lineCount: ordered.count)
    }

    /// 把 Vision 给出的文字块整理成“从上到下、同一行从左到右”的阅读顺序。
    /// Vision 的归一化坐标原点在左下角，所以 y 越大越靠上。
    /// 纯函数，方便单独测试。
    static func arrangeReadingOrder(_ lines: [Line]) -> [Line] {
        guard !lines.isEmpty else { return [] }

        // 1. 先按垂直位置从高到低排。
        let sortedByY = lines.sorted { $0.box.midY > $1.box.midY }

        // 2. 把垂直中心接近的块归为同一行（同一行的高度差容忍为该行最小高度的一半）。
        var rows: [[Line]] = []
        for line in sortedByY {
            if let lastRow = rows.last,
               let anchor = lastRow.first,
               abs(line.box.midY - anchor.box.midY) < min(line.box.height, anchor.box.height) * 0.5 {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }

        // 3. 每一行内部从左到右。
        return rows.flatMap { row in
            row.sorted { $0.box.minX < $1.box.minX }
        }
    }
}