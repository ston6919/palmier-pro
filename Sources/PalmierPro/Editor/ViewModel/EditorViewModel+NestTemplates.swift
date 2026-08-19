import AppKit
import Foundation
import UniformTypeIdentifiers

extension EditorViewModel {

    struct NestTemplateImportResult: Sendable {
        var rootTimelineId: String
        var importedTimelineIds: [String]
        var warnings: [String]
    }

    /// Writes a self-contained nest template `.palmier` for `rootTimelineId`.
    @discardableResult
    func exportNestTemplate(rootTimelineId: String, to url: URL) throws -> PalmierProjectExporter.Report {
        let collected = try NestTemplateCollector.collect(
            rootId: rootTimelineId,
            projectFile: projectFileSnapshot(),
            manifest: mediaManifest
        )
        let report = try PalmierProjectExporter.export(
            projectFile: collected.projectFile,
            manifest: collected.manifest,
            sourceProjectURL: projectURL,
            to: url
        )
        var messages = collected.warnings
        messages.append(contentsOf: report.warnings)
        if !messages.isEmpty {
            mediaPanelToast = MediaPanelToast(message: messages.joined(separator: " "))
        }
        return report
    }

    /// Presents a save panel and exports the given timeline as a nest template.
    func presentSaveNestTemplate(rootTimelineId: String) {
        guard let named = timeline(for: rootTimelineId) else { return }
        Telemetry.beginOperation("save_panel", data: ["flow": "nest_template_export"])
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(Project.typeIdentifier) ?? .package]
        panel.nameFieldStringValue = "\(named.name).\(Project.fileExtension)"
        panel.begin { [weak self] response in
            Telemetry.endOperation("save_panel")
            guard let self, response == .OK, let url = panel.url else { return }
            do {
                _ = try self.exportNestTemplate(rootTimelineId: rootTimelineId, to: url)
            } catch {
                self.mediaPanelToast = MediaPanelToast(message: error.localizedDescription)
            }
        }
    }

    /// Presents an open panel and imports a nest template into the open project.
    func presentImportNestTemplate(placeOnTimeline: Bool = true) {
        Telemetry.beginOperation("open_panel", data: ["flow": "nest_template_import"])
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [
            UTType(Project.typeIdentifier)
                ?? UTType(filenameExtension: Project.fileExtension, conformingTo: .package)
                ?? .package
        ]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = false
        panel.title = L10n.string("Import Nest Template…")
        panel.begin { [weak self] response in
            Telemetry.endOperation("open_panel")
            guard let self, response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    _ = try await self.importNestTemplate(from: url, placeOnTimeline: placeOnTimeline)
                } catch {
                    self.mediaPanelToast = MediaPanelToast(message: error.localizedDescription)
                }
            }
        }
    }

    /// Merges a nest-template package into this project, remapping ids and copying media.
    @discardableResult
    func importNestTemplate(
        from packageURL: URL,
        placeOnTimeline: Bool = true
    ) async throws -> NestTemplateImportResult {
        let contents = try VideoProject.readProjectPackage(at: packageURL)
        let sourceManifest = contents.manifest ?? MediaManifest()
        guard !contents.projectFile.timelines.isEmpty else {
            throw NestTemplateCollector.CollectError.emptyTimeline("Template")
        }

        let remapped = NestTemplateRemapper.remap(
            projectFile: contents.projectFile,
            manifest: sourceManifest
        )
        guard let root = remapped.timelines.first(where: { $0.id == remapped.rootTimelineId })
                ?? remapped.timelines.first else {
            throw NestTemplateCollector.CollectError.timelineNotFound(remapped.rootTimelineId)
        }

        var warnings: [String] = []
        if root.fps != timeline.fps {
            warnings.append("Template fps (\(root.fps)) differs from this timeline (\(timeline.fps)).")
        }
        if root.width != timeline.width || root.height != timeline.height {
            warnings.append(
                "Template canvas (\(root.width)×\(root.height)) differs from this timeline (\(timeline.width)×\(timeline.height))."
            )
        }

        let before = mediaLibraryUndoSnapshot()
        var installedEntries: [MediaManifestEntry] = []
        var installedAssets: [MediaAsset] = []
        var missingCount = 0

        let sourceById = Dictionary(uniqueKeysWithValues: sourceManifest.entries.map { ($0.id, $0) })
        let oldIdByNew = Dictionary(uniqueKeysWithValues: remapped.mediaIdMap.map { ($0.value, $0.key) })

        for entry in remapped.manifest.entries {
            let sourceEntry = oldIdByNew[entry.id].flatMap { sourceById[$0] } ?? entry
            let sourceURL = MediaResolver.expectedURLMap(
                entries: [sourceEntry],
                projectURL: packageURL
            )[sourceEntry.id]

            guard let sourceURL, FileManager.default.fileExists(atPath: sourceURL.path) else {
                missingCount += 1
                installedEntries.append(
                    MediaManifestEntry(
                        id: entry.id,
                        name: entry.name,
                        type: entry.type,
                        source: sourceEntry.source,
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
                )
                continue
            }

            let ext = sourceURL.pathExtension
            let filename = ext.isEmpty
                ? "tmpl-\(entry.id.prefix(8))"
                : "tmpl-\(entry.id.prefix(8)).\(ext)"
            let staged = FileIO.temporaryFileURL(pathExtension: ext.isEmpty ? "bin" : ext)
            try FileIO.copyReplacingDestination(from: sourceURL, to: staged)
            let destURL = try await commitStagedProjectMedia(staged, filename: filename)
            let relative = "\(Project.mediaDirectoryName)/\(destURL.lastPathComponent)"
            let installed = MediaManifestEntry(
                id: entry.id,
                name: entry.name,
                type: entry.type,
                source: .project(relativePath: relative),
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
            installedEntries.append(installed)
            installedAssets.append(MediaAsset(entry: installed, resolvedURL: destURL))
        }

        if missingCount > 0 {
            warnings.append("\(missingCount) media file(s) were missing from the template and could not be imported.")
        }

        var importedIds: [String] = []
        let placeFrame = currentFrame
        let rootId = remapped.rootTimelineId
        undo.perform("Import Nest Template") {
            undo.register("Import Nest Template", withTarget: self) { vm in
                vm.restoreMediaLibraryUndoSnapshot(before, actionName: "Import Nest Template")
            }

            for var imported in remapped.timelines {
                let baseName = imported.name
                imported.name = uniqueName({
                    $0 == 1 ? baseName : "\(baseName) \($0)"
                }, startingAt: 1)
                timelines.append(imported)
                importedIds.append(imported.id)
                if !openTimelineIds.contains(imported.id) {
                    openTimelineIds.append(imported.id)
                }
            }

            mediaManifest.entries.append(contentsOf: installedEntries)
            for asset in installedAssets {
                importMediaAsset(asset)
            }

            if placeOnTimeline {
                undo.withoutRegistration {
                    let placed = nestTimeline(rootId, cursor: .newTrackAt(0), atFrame: placeFrame)
                    if !placed, let reason = nestBlockReason(childId: rootId) {
                        warnings.append(reason)
                    }
                }
            }

            notifyTimelineChanged()
            refreshMissingMediaCache()
        }

        if !warnings.isEmpty {
            mediaPanelToast = MediaPanelToast(message: warnings.joined(separator: " "))
        }

        return NestTemplateImportResult(
            rootTimelineId: rootId,
            importedTimelineIds: importedIds,
            warnings: warnings
        )
    }

    /// Saves the nest under the selected sequence clip, or the active timeline.
    func saveNestTemplateFromSelectionOrActive() {
        if let id = selectedClipIds.first,
           let loc = findClip(id: id) {
            let clip = timeline.tracks[loc.trackIndex].clips[loc.clipIndex]
            if clip.sourceClipType == .sequence {
                presentSaveNestTemplate(rootTimelineId: clip.mediaRef)
                return
            }
        }
        presentSaveNestTemplate(rootTimelineId: activeTimelineId)
    }
}
