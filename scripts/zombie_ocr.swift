// 只读截图 OCR：用 Vision 识别图片中的文本与位置，供业务效果验收引用。
// 用法：zombie_ocr <image.png> [--json]
import Foundation
import Vision
import AppKit

struct Line: Codable {
    let text: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let confidence: Double
}

func recognize(path: String) -> [Line] {
    guard let image = NSImage(contentsOfFile: path),
          let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
        FileHandle.standardError.write("无法读取图片：\(path)\n".data(using: .utf8)!)
        exit(2)
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["zh-Hans", "en-US"]
    request.usesLanguageCorrection = false
    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
    do {
        try handler.perform([request])
    } catch {
        FileHandle.standardError.write("OCR 失败：\(error)\n".data(using: .utf8)!)
        exit(3)
    }
    var lines: [Line] = []
    for case let observation as VNRecognizedTextObservation in request.results ?? [] {
        guard let top = observation.topCandidates(1).first else { continue }
        let box = observation.boundingBox
        lines.append(Line(
            text: top.string,
            x: Double(box.origin.x),
            y: Double(1.0 - box.origin.y - box.height),
            width: Double(box.width),
            height: Double(box.height),
            confidence: Double(top.confidence)
        ))
    }
    return lines
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("用法：zombie_ocr <image.png> [--json]\n".data(using: .utf8)!)
    exit(2)
}
let lines = recognize(path: args[1])
if args.contains("--json") {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if let data = try? encoder.encode(lines) {
        print(String(data: data, encoding: .utf8)!)
    }
} else {
    for line in lines {
        print(String(format: "%.3f,%.3f  %@", line.x, line.y, line.text))
    }
}
