import Foundation

/// Builds a subset `.palmier` payload from one timeline and its nest closure.
enum NestTemplateCollector {
    struct Result: Equatable, Sendable {
        var projectFile: ProjectFile
        var manifest: MediaManifest
        var warnings: [String]
        var rootTimelineId: String
    }

    enum CollectError: LocalizedError, Equatable {
        case timelineNotFound(String)
        case emptyTimeline(String)

        var errorDescription: String? {
            switch self {
            case .timelineNotFound(let id):
                "Timeline \(id.prefix(8)) was not found in the project."
            case .emptyTimeline(let name):
                "\"\(name)\" is empty. Add clips before saving it as a template."
            }
        }
    }

    static func collect(
        rootId: String,
        projectFile: ProjectFile,
        manifest: MediaManifest
    ) throws -> Result {
        let byId = Dictionary(uniqueKeysWithValues: projectFile.timelines.map { ($0.id, $0) })
        guard let root = byId[rootId] else { throw CollectError.timelineNotFound(rootId) }
        guard root.totalFrames > 0 else { throw CollectError.emptyTimeline(root.name) }

        let nested = root.reachableTimelines(resolve: { byId[$0] })
        var timelines = [root] + nested
        // Drop folder pointers so the subset package doesn't reference missing folders.
        for i in timelines.indices {
            timelines[i].folderId = nil
        }

        var mediaIds = Set<String>()
        var warnings: [String] = []
        var hasMulticam = false
        for timeline in timelines {
            for clip in timeline.tracks.flatMap(\.clips) {
                if clip.multicamGroupId != nil { hasMulticam = true }
                if clip.sourceClipType == .sequence { continue }
                if clip.mediaType == .text || clip.mediaType == .subtitle { continue }
                if !clip.mediaRef.isEmpty { mediaIds.insert(clip.mediaRef) }
            }
        }
        if hasMulticam {
            warnings.append("Multicam groups are not packaged with nest templates yet. Multicam clips may be offline after import.")
        }

        var subset = MediaManifest()
        subset.version = manifest.version
        subset.entries = manifest.entries.compactMap { entry in
            guard mediaIds.contains(entry.id) else { return nil }
            var copy = entry
            copy.folderId = nil
            return copy
        }

        let missingFromManifest = mediaIds.subtracting(Set(subset.entries.map(\.id)))
        if !missingFromManifest.isEmpty {
            warnings.append("\(missingFromManifest.count) media reference(s) were missing from the project library.")
        }

        let file = ProjectFile(
            timelines: timelines,
            activeTimelineId: root.id,
            openTimelineIds: [root.id]
        )
        return Result(projectFile: file, manifest: subset, warnings: warnings, rootTimelineId: root.id)
    }
}
