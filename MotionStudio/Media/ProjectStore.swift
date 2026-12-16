import Foundation

struct ProjectSnapshot: Codable, Equatable {
    struct Edits: Codable, Equatable {
        var selection: PixelRect?
        var shapedSelection: SubjectSelection?
        var selectionShape: SubjectShape?
        var correctingFrame: Int?
        var tracking: TrackingResult?
        var masks: PlateTrackResult?
        var cover: PlateCover = .mosaic
        var privacyAnalysis: PrivacyAnalysis?
        var trackingMode: TrackingMode = .vision
        var autoRecoverSubject: Bool?
        var lockEnabled = true
        var lockStrength = 1.0
        var speedEnabled = false
        var speedStrength = 1.0
        var speedMode: SpeedAnalysisMode?
        var speedEvidence: TrackingResult?
        var speedEngineUsed: CinematicTracker?
        var blur: MotionBlurSettings?
        var zoom = 1.0
        var edges: StabilizationEdges = .fill
        var framing: StabilizationFraming?
        var cameraMotion: CameraStabilization?
        var cameraEnabled: Bool?
        var cameraStrength: Double?
        var trim: ClipTrim?
        var cinematic: CinematicEdit?
        var cinematicEnabled: Bool?
        var cinematicZoomLimit: Double?
        var cinematicSpeedEnabled: Bool?
        var cinematicTarget: CinematicEdit.Target?
        var cuts: [CutSegment]?
        var timelineEnabled: Bool?
        var tailGap: MediaTimestamp?
        var sourceLooks: [String: TimelineSource.Look]?
    }

    var frameIndex = 0
    var edits = Edits()
    var activeCutID: UUID?
    var media: [TimelineSource]?
    var primaryMedia: TimelineSource?
    var playheadGap: MediaTimestamp?
}

struct RecentProject: Codable, Equatable, Identifiable {
    struct Revision: Codable, Equatable, Identifiable {
        let id: UUID
        let date: Date
    }

    let id: UUID
    let sourceName: String
    var updatedAt: Date
    var revisions: [Revision]
    var customName: String?

    var name: String { customName ?? (sourceName as NSString).deletingPathExtension }
}

actor ProjectStore {
    static let shared = ProjectStore()
    private let root: URL
    private let files = FileManager.default
    private let historyLimit = 15
    private let encoder = PropertyListEncoder()
    private let decoder = PropertyListDecoder()

    init(root: URL = URL.applicationSupportDirectory.appending(path: "Projects", directoryHint: .isDirectory)) {
        self.root = root
    }

    func create(source: URL, snapshot: ProjectSnapshot) throws -> RecentProject {
        try Task.checkCancellation()
        let id = UUID()
        let folder = directory(id)
        let name = source.lastPathComponent
        let date = Date()
        let revision = RecentProject.Revision(id: UUID(), date: date)
        let project = RecentProject(id: id, sourceName: name, updatedAt: date, revisions: [revision])
        do {
            let target = mediaURL(project)
            let mediaDirectory = target.deletingLastPathComponent()
            try files.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
            let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize
            let space = try mediaDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage
            if let size, let space, Int64(size) > space { throw MediaError.insufficientStorage }
            try files.copyItem(at: source, to: target)
            try Task.checkCancellation()
            try write(snapshot, to: snapshotURL(revision, project: id))
            try write(project, to: manifestURL(id))
            return project
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    func recent() throws -> [RecentProject] {
        guard files.fileExists(atPath: root.path) else { return [] }
        let folders = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        return folders.compactMap { UUID(uuidString: $0.lastPathComponent) }
            .compactMap { try? read(RecentProject.self, from: manifestURL($0)) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func rename(id: UUID, name: String) throws -> RecentProject {
        var project = try read(RecentProject.self, from: manifestURL(id))
        let cleaned = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        project.customName = cleaned.isEmpty ? nil : cleaned
        try write(project, to: manifestURL(id))
        return project
    }

    func previewMedia(id: UUID) throws -> URL {
        try mediaURL(read(RecentProject.self, from: manifestURL(id)))
    }

    func addMedia(id: UUID, source: URL, media: TimelineSource) throws -> URL {
        let folder = directory(id).appending(path: "Media", directoryHint: .isDirectory)
            .appending(path: media.id.uuidString, directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: source.lastPathComponent)
        do {
            let bytes = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize
            let capacity = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            if let bytes, let capacity, Int64(bytes) > capacity { throw MediaError.insufficientStorage }
            try files.copyItem(at: source, to: target)
            return target
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    func sourceURL(id: UUID, media: TimelineSource?) throws -> URL {
        guard let media else { return try previewMedia(id: id) }
        return directory(id).appending(path: "Media", directoryHint: .isDirectory)
            .appending(path: media.id.uuidString, directoryHint: .isDirectory).appending(path: media.fileName)
    }

    func analysisDirectory(id: UUID) -> URL {
        directory(id).appendingPathComponent("TrackingAnalysis", isDirectory: true)
    }

    func relinkMedia(id: UUID, media: TimelineSource?, replacement: URL) throws {
        let target = try sourceURL(id: id, media: media)
        let parent = target.deletingLastPathComponent()
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appending(path: UUID().uuidString + ".relink")
        defer { try? files.removeItem(at: staging) }
        try files.copyItem(at: replacement, to: staging)
        if files.fileExists(atPath: target.path) { _ = try files.replaceItemAt(target, withItemAt: staging) }
        else { try files.moveItem(at: staging, to: target) }
    }

    func load(id: UUID, revisionID: UUID? = nil) throws -> (RecentProject, ProjectSnapshot, URL) {
        let project = try read(RecentProject.self, from: manifestURL(id))
        let revision = revisionID.flatMap { key in project.revisions.first { $0.id == key } }
        if revisionID != nil, revision == nil { throw CocoaError(.fileNoSuchFile) }
        guard let selected = revision ?? project.revisions.first else { throw CocoaError(.fileReadCorruptFile) }
        let snapshot = try read(ProjectSnapshot.self, from: snapshotURL(selected, project: id))
        return (project, snapshot, mediaURL(project))
    }

    func save(id: UUID, snapshot: ProjectSnapshot) throws -> RecentProject {
        try Task.checkCancellation()
        let (record, previous, _) = try load(id: id)
        var project = record
        guard previous != snapshot else { return project }
        let date = Date()
        if previous.edits != snapshot.edits {
            let revision = RecentProject.Revision(id: UUID(), date: date)
            try write(snapshot, to: snapshotURL(revision, project: id))
            project.revisions.insert(revision, at: 0)
        } else if let current = project.revisions.first {
            try write(snapshot, to: snapshotURL(current, project: id))
        }
        let expired = Array(project.revisions.dropFirst(historyLimit))
        project.revisions = Array(project.revisions.prefix(historyLimit))
        project.updatedAt = date
        try write(project, to: manifestURL(id))
        for revision in expired { try? files.removeItem(at: snapshotURL(revision, project: id)) }
        return project
    }

    private func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try decoder.decode(type, from: Data(contentsOf: url))
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    private func directory(_ id: UUID) -> URL { root.appending(path: id.uuidString, directoryHint: .isDirectory) }
    private func manifestURL(_ id: UUID) -> URL { directory(id).appending(path: "project.plist") }
    private func snapshotURL(_ revision: RecentProject.Revision, project id: UUID) -> URL {
        directory(id).appending(path: revision.id.uuidString + ".plist")
    }
    private func mediaURL(_ project: RecentProject) -> URL {
        directory(project.id).appending(path: "Media", directoryHint: .isDirectory).appending(path: project.sourceName)
    }
}
