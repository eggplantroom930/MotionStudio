import SwiftUI
import UIKit

enum MovieDestination: Equatable { case photos, files }

final class MovieDelivery: Identifiable {
    let id = UUID()
    let urls: [URL]
    private let source: MediaImport.StagedVideo?
    private let temporaryDirectory: URL?
    let isFrameSequence: Bool

    init(source: MediaImport.StagedVideo) {
        self.source = source
        urls = [source.url]
        temporaryDirectory = nil
        isFrameSequence = false
    }

    init(sourceName: String, container: VideoPhotoExport.Container, cutNumbers: [Int?] = [nil], cutNames: [String?] = []) throws {
        let directory = URL.temporaryDirectory.appending(path: id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = String((sourceName as NSString).deletingPathExtension.prefix(48))
        urls = cutNumbers.enumerated().map { index, number in
            let suffix = number.map { String(format: "-컷-%02d", $0) } ?? "-편집"
            let custom = cutNames.indices.contains(index) ? cutNames[index] : nil
            let invalid = CharacterSet(charactersIn: "/\\:").union(.controlCharacters)
            let base = custom.map { String($0.components(separatedBy: invalid).joined(separator: "-").prefix(48)) } ?? name
            return directory.appending(path: base + suffix + "." + container.rawValue)
        }
        source = nil
        temporaryDirectory = directory
        isFrameSequence = false
    }

    init(framesFor sourceName: String) throws {
        let directory = URL.temporaryDirectory.appending(path: id.uuidString, directoryHint: .isDirectory)
        let folder = directory.appending(path: String((sourceName as NSString).deletingPathExtension.prefix(48)) + "-PNG", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        urls = [folder]
        source = nil
        temporaryDirectory = directory
        isFrameSequence = true
    }

    deinit {
        if let temporaryDirectory { try? FileManager.default.removeItem(at: temporaryDirectory) }
    }
}

struct MovieDeliveryPicker: UIViewControllerRepresentable {
    let delivery: MovieDelivery
    let completion: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: delivery.urls, asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) { }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let completion: (Bool) -> Void

        init(completion: @escaping (Bool) -> Void) { self.completion = completion }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            completion(!urls.isEmpty)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { completion(false) }
    }
}
