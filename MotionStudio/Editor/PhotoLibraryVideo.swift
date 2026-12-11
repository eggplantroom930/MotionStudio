import CoreTransferable
import UniformTypeIdentifiers

struct PhotoLibraryVideo: Transferable {
    let source: MediaImport.StagedVideo

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            // The picker may remove its file when this callback returns.
            PhotoLibraryVideo(source: try MediaImport.stage(received.file))
        }
    }
}
