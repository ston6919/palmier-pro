import Foundation
import Testing
@testable import PalmierPro

@Suite("Nest timeline templates")
struct NestTemplateTests {

    private let fm = FileManager.default

    @Test func collectIncludesReachableNestsAndReferencedMediaOnly() throws {
        var text = Fixtures.clip(id: "txt", mediaRef: "", mediaType: .text, start: 0, duration: 30)
        text.textContent = "Hi"
        let grandchild = Fixtures.timeline(tracks: [
            Fixtures.videoTrack(clips: [text]),
        ])

        var nestedCarrier = Fixtures.clip(
            id: "nest-g", mediaRef: grandchild.id, mediaType: .sequence, start: 0, duration: 30
        )
        nestedCarrier.sourceClipType = .sequence
        let child = Fixtures.timeline(tracks: [
            Fixtures.videoTrack(clips: [
                Fixtures.clip(id: "v1", mediaRef: "asset-in", start: 0, duration: 30),
                nestedCarrier,
            ]),
        ])

        var rootCarrier = Fixtures.clip(
            id: "nest-c", mediaRef: child.id, mediaType: .sequence, start: 0, duration: 30
        )
        rootCarrier.sourceClipType = .sequence
        let root = Fixtures.timeline(tracks: [
            Fixtures.videoTrack(clips: [rootCarrier]),
        ])
        let unrelated = Fixtures.timeline(tracks: [
            Fixtures.videoTrack(clips: [Fixtures.clip(id: "other", mediaRef: "asset-out", start: 0, duration: 10)]),
        ])

        var manifest = MediaManifest()
        manifest.entries = [
            MediaManifestEntry(id: "asset-in", name: "In", type: .video,
                               source: .external(absolutePath: "/tmp/in.mp4"), duration: 1),
            MediaManifestEntry(id: "asset-out", name: "Out", type: .video,
                               source: .external(absolutePath: "/tmp/out.mp4"), duration: 1),
        ]

        let file = ProjectFile(timelines: [root, child, grandchild, unrelated], activeTimelineId: root.id, openTimelineIds: [root.id])
        let result = try NestTemplateCollector.collect(rootId: child.id, projectFile: file, manifest: manifest)

        let ids = Set(result.projectFile.timelines.map(\.id))
        #expect(ids == Set([child.id, grandchild.id]))
        #expect(result.rootTimelineId == child.id)
        #expect(result.manifest.entries.map(\.id) == ["asset-in"])
        #expect(!ids.contains(unrelated.id))
        #expect(!ids.contains(root.id))
    }

    @Test func collectRejectsEmptyTimeline() {
        let empty = Fixtures.timeline()
        let file = ProjectFile(timelines: [empty], activeTimelineId: empty.id, openTimelineIds: [empty.id])
        #expect(throws: NestTemplateCollector.CollectError.emptyTimeline(empty.name)) {
            try NestTemplateCollector.collect(rootId: empty.id, projectFile: file, manifest: MediaManifest())
        }
    }

    @Test func remapMintsUniqueTimelineAndMediaIdsAndRewritesNestRefs() {
        let grandchild = Fixtures.timeline(tracks: [
            Fixtures.videoTrack(clips: [Fixtures.clip(id: "v", mediaRef: "media-a", start: 0, duration: 20)]),
        ])
        var carrier = Fixtures.clip(
            id: "c", mediaRef: grandchild.id, mediaType: .sequence, start: 0, duration: 20
        )
        carrier.sourceClipType = .sequence
        carrier.linkGroupId = "link-1"
        var audioCarrier = Fixtures.clip(
            id: "ca", mediaRef: grandchild.id, mediaType: .audio, start: 0, duration: 20
        )
        audioCarrier.sourceClipType = .sequence
        audioCarrier.linkGroupId = "link-1"
        let child = Fixtures.timeline(tracks: [
            Fixtures.videoTrack(clips: [carrier]),
            Fixtures.audioTrack(clips: [audioCarrier]),
        ])

        var manifest = MediaManifest()
        manifest.entries = [
            MediaManifestEntry(id: "media-a", name: "A", type: .video,
                               source: .project(relativePath: "media/a.mp4"), duration: 1),
        ]
        let file = ProjectFile(timelines: [child, grandchild], activeTimelineId: child.id, openTimelineIds: [child.id])
        let remapped = NestTemplateRemapper.remap(projectFile: file, manifest: manifest)

        #expect(remapped.timelines.count == 2)
        #expect(remapped.rootTimelineId != child.id)
        #expect(Set(remapped.timelines.map(\.id)).isDisjoint(with: Set([child.id, grandchild.id])))
        #expect(remapped.manifest.entries.count == 1)
        #expect(remapped.manifest.entries[0].id != "media-a")

        let newRoot = remapped.timelines.first { $0.id == remapped.rootTimelineId }!
        let nestedRefs = newRoot.tracks.flatMap(\.clips).filter { $0.sourceClipType == .sequence }.map(\.mediaRef)
        #expect(Set(nestedRefs).count == 1)
        #expect(remapped.timelines.contains { $0.id == nestedRefs[0] })

        let links = newRoot.tracks.flatMap(\.clips).compactMap(\.linkGroupId)
        #expect(Set(links).count == 1)
        #expect(links[0] != "link-1")

        let newGrand = remapped.timelines.first { $0.id == nestedRefs[0] }!
        #expect(newGrand.tracks.flatMap(\.clips).map(\.mediaRef) == [remapped.manifest.entries[0].id])
    }

    @Test func exportSubsetPackageRoundTripsThroughExporter() throws {
        let (root, source, dest) = try makePackageDirs()
        defer { try? fm.removeItem(at: root) }

        try Data("CLIP".utf8).write(to: source.appendingPathComponent(Project.mediaDirectoryName)
            .appendingPathComponent("clip.mp4"))

        var text = Fixtures.clip(id: "txt", mediaRef: "", mediaType: .text, start: 0, duration: 30)
        text.textContent = "Title"
        let child = Fixtures.timeline(tracks: [
            Fixtures.videoTrack(clips: [
                Fixtures.clip(id: "v", mediaRef: "clip-1", start: 0, duration: 30),
                text,
            ]),
        ])
        var carrier = Fixtures.clip(id: "n", mediaRef: child.id, mediaType: .sequence, start: 0, duration: 30)
        carrier.sourceClipType = .sequence
        let parent = Fixtures.timeline(tracks: [Fixtures.videoTrack(clips: [carrier])])

        var manifest = MediaManifest()
        manifest.entries = [
            MediaManifestEntry(
                id: "clip-1", name: "Clip", type: .video,
                source: .project(relativePath: "media/clip.mp4"), duration: 1
            ),
            MediaManifestEntry(
                id: "unused", name: "Unused", type: .video,
                source: .project(relativePath: "media/clip.mp4"), duration: 1
            ),
        ]

        let project = ProjectFile(timelines: [parent, child], activeTimelineId: parent.id, openTimelineIds: [parent.id])
        let collected = try NestTemplateCollector.collect(rootId: child.id, projectFile: project, manifest: manifest)
        #expect(collected.manifest.entries.map(\.id) == ["clip-1"])

        try PalmierProjectExporter.export(
            projectFile: collected.projectFile,
            manifest: collected.manifest,
            sourceProjectURL: source,
            to: dest
        )

        let loaded = try VideoProject.readProjectPackage(at: dest)
        #expect(loaded.projectFile.timelines.count == 1)
        #expect(loaded.projectFile.timelines[0].id == child.id)
        #expect(loaded.manifest?.entries.count == 1)

        let remapped = NestTemplateRemapper.remap(
            projectFile: loaded.projectFile,
            manifest: loaded.manifest ?? MediaManifest()
        )
        #expect(remapped.timelines.count == 1)
        #expect(remapped.rootTimelineId != child.id)
        #expect(remapped.manifest.entries[0].id != "clip-1")
    }

    private func makePackageDirs() throws -> (root: URL, source: URL, dest: URL) {
        let root = fm.temporaryDirectory.appendingPathComponent("nest-tmpl-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("Source.palmier", isDirectory: true)
        let dest = root.appendingPathComponent("Template.palmier", isDirectory: true)
        try fm.createDirectory(
            at: source.appendingPathComponent(Project.mediaDirectoryName, isDirectory: true),
            withIntermediateDirectories: true
        )
        return (root, source, dest)
    }
}
