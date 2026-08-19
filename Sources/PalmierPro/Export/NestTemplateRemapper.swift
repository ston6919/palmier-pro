import Foundation

/// Clones a nest-template package into fresh timeline and media ids for merge import.
enum NestTemplateRemapper {
    struct Result: Equatable, Sendable {
        var timelines: [Timeline]
        var rootTimelineId: String
        var manifest: MediaManifest
        var timelineIdMap: [String: String]
        var mediaIdMap: [String: String]
    }

    static func remap(
        projectFile: ProjectFile,
        manifest: MediaManifest,
        preferredRootId: String? = nil
    ) -> Result {
        let rootId = preferredRootId
            ?? projectFile.activeTimelineId
            ?? projectFile.timelines.first?.id
            ?? UUID().uuidString

        var timelineIdMap: [String: String] = [:]
        timelineIdMap.reserveCapacity(projectFile.timelines.count)
        for timeline in projectFile.timelines {
            timelineIdMap[timeline.id] = UUID().uuidString
        }
        // Ensure preferred root is present even if package was empty/corrupt.
        if timelineIdMap[rootId] == nil {
            timelineIdMap[rootId] = UUID().uuidString
        }

        var mediaIdMap: [String: String] = [:]
        mediaIdMap.reserveCapacity(manifest.entries.count)
        for entry in manifest.entries {
            mediaIdMap[entry.id] = UUID().uuidString
        }

        var remappedManifest = MediaManifest()
        remappedManifest.version = manifest.version
        remappedManifest.entries = manifest.entries.map { entry in
            MediaManifestEntry(
                id: mediaIdMap[entry.id] ?? UUID().uuidString,
                name: entry.name,
                type: entry.type,
                source: entry.source,
                duration: entry.duration,
                generationInput: entry.generationInput,
                sourceWidth: entry.sourceWidth,
                sourceHeight: entry.sourceHeight,
                sourceFPS: entry.sourceFPS,
                hasAudio: entry.hasAudio,
                folderId: nil,
                cachedRemoteURL: entry.cachedRemoteURL,
                cachedRemoteURLExpiresAt: entry.cachedRemoteURLExpiresAt,
                generationStatus: entry.generationStatus,
                importInput: entry.importInput
            )
        }

        var timelines: [Timeline] = []
        timelines.reserveCapacity(projectFile.timelines.count)
        for var timeline in projectFile.timelines {
            let oldId = timeline.id
            timeline.id = timelineIdMap[oldId] ?? UUID().uuidString
            timeline.folderId = nil
            timeline.regenerateIds()
            for ti in timeline.tracks.indices {
                for ci in timeline.tracks[ti].clips.indices {
                    var clip = timeline.tracks[ti].clips[ci]
                    if clip.sourceClipType == .sequence {
                        clip.mediaRef = timelineIdMap[clip.mediaRef] ?? clip.mediaRef
                    } else if let mapped = mediaIdMap[clip.mediaRef] {
                        clip.mediaRef = mapped
                    }
                    // Multicam metadata is project-scoped and not packaged in MVP.
                    clip.multicamGroupId = nil
                    timeline.tracks[ti].clips[ci] = clip
                }
            }
            timelines.append(timeline)
        }

        let newRoot = timelineIdMap[rootId] ?? timelines.first?.id ?? UUID().uuidString
        return Result(
            timelines: timelines,
            rootTimelineId: newRoot,
            manifest: remappedManifest,
            timelineIdMap: timelineIdMap,
            mediaIdMap: mediaIdMap
        )
    }
}
