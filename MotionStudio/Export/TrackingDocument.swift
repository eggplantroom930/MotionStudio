import SwiftUI
import UniformTypeIdentifiers

struct TrackingDocument: FileDocument {
    enum Format {
        case json, csv
    }

    static let readableContentTypes: [UTType] = [.json, .commaSeparatedText]
    let contentType: UTType
    let data: Data

    init(_ result: TrackingResult, format: Format = .json) throws {
        switch format {
        case .json:
            contentType = .json
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            data = try encoder.encode(result)
        case .csv:
            contentType = .commaSeparatedText
            data = Self.csv(result)
        }
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        contentType = configuration.contentType
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }

    private static func csv(_ result: TrackingResult) -> Data {
        let header = [
            "schema_version", "coordinate_space", "source_file", "source_width", "source_height",
            "frame_index", "pts_value", "pts_timescale", "pts_epoch", "state",
            "x", "y", "box_width", "box_height", "confidence", "termination"
        ]
        var data = Data((header.joined(separator: ",") + "\r\n").utf8)
        let fileName = "\"" + result.source.fileName.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        let source = [String(result.schemaVersion), result.coordinateSpace, fileName,
                      String(result.source.width), String(result.source.height)]

        for sample in result.samples {
            let pts = sample.presentationTime
            var fields = source
            fields += [String(sample.frameIndex), String(pts.value), String(pts.timescale),
                       String(pts.epoch), sample.state.rawValue]
            if let rect = sample.bounds {
                fields += [String(rect.x), String(rect.y), String(rect.width), String(rect.height)]
            } else {
                fields += ["", "", "", ""]
            }
            fields += [sample.confidence.map { String($0) } ?? "", result.termination.rawValue]
            data.append(contentsOf: (fields.joined(separator: ",") + "\r\n").utf8)
        }
        return data
    }
}
