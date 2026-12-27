import Foundation
import Photos
import SwiftData

/// 按“拍摄时间落在某节课的上课时间内”把照片归类到该课程的复习资料。
@MainActor
final class PhotoClassifier: ObservableObject {
    static let shared = PhotoClassifier()
    private static let skippedKey = "skippedPhotoAssets.multilingual.v1"

    @Published private(set) var isRunning = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var status: PhotoSortMessage?
    @Published private var result: PhotoSortMessage?
    var lastSummary: String? { result?.text() }

    func classifyRecent(days: Int, requestAccessIfNeeded: Bool) async {
        let now = Date.now
        let stored = SharedSettings.semesterStart
        let firstMonday = SemesterCalendar.semesterStart(forTeachingWeek: 1, referenceDate: stored) ?? stored
        let start = max(firstMonday, now.addingTimeInterval(-Double(days) * 86_400))
        await classify(from: start, to: now, requestAccessIfNeeded: requestAccessIfNeeded)
    }

    func classify(from start: Date, to end: Date, requestAccessIfNeeded: Bool) async {
        guard !isRunning else { return }
        isRunning = true
        progress = 0
        status = .searching
        defer { status = nil; isRunning = false }
        if !PhotoLibraryService.hasAccess {
            guard requestAccessIfNeeded, await PhotoLibraryService.requestAccess() else {
                if requestAccessIfNeeded { result = .permissionRequired }
                return
            }
        }

        let store = DataStore.shared
        let courses = store.courses()
        var skippedIDs = Set(SharedSettings.defaults.stringArray(forKey: Self.skippedKey) ?? [])
        var known = Set(((try? store.context.fetch(FetchDescriptor<StudyMaterial>())) ?? []).map(\.assetLocalIdentifier))
            .union(requestAccessIfNeeded || !SharedSettings.onlyStudyPhotos ? [] : skippedIDs)
        let tolerance = TimeInterval(SharedSettings.photoToleranceMinutes * 60)
        let occurrences = ScheduleQuery.occurrences(of: courses.map(\.snapshot),
                                                    from: start.addingTimeInterval(-tolerance),
                                                    to: end.addingTimeInterval(tolerance),
                                                    semesterStart: SharedSettings.semesterStart)

        var added = 0
        var skipped = 0
        var albumCache: [UUID: PHAssetCollection] = [:]

        for (index, occurrence) in occurrences.enumerated() {
            if Task.isCancelled { break }
            progress = Double(index) / Double(max(occurrences.count, 1))
            let snapshot = occurrence.course
            guard let course = store.course(id: snapshot.id), course.snapshot == snapshot else { continue }

            let candidates = PhotoLibraryService.assets(from: max(start, occurrence.start.addingTimeInterval(-tolerance)),
                                                         to: min(end, occurrence.end.addingTimeInterval(tolerance)))
                .filter { asset in
                    guard !known.contains(asset.localIdentifier), let taken = asset.creationDate else { return false }
                    return ScheduleQuery.classForPhoto(at: taken, in: occurrences, tolerance: tolerance)?.id == occurrence.id
                }
            guard !candidates.isEmpty else { continue }
            status = .analyzing(course.name, week: occurrence.week, count: candidates.count)

            var accepted: [PHAsset] = []
            for asset in candidates {
                guard !Task.isCancelled else {return}
                guard let image = await PhotoLibraryService.image(for: asset, maxDimension: 2_048) else { continue }
                let analysis = await MaterialAnalyzer.analyze(image: image, courseName: snapshot.name)
                guard !Task.isCancelled else {return}
                if SharedSettings.onlyStudyPhotos && !analysis.isStudyMaterial {
                    skipped += 1
                    known.insert(asset.localIdentifier)
                    skippedIDs.insert(asset.localIdentifier)
                    continue
                }
                let capturedAt = asset.creationDate ?? occurrence.start
                var relativePath: String?
                let file = SharedSettings.exportToFiles ? await PhotoLibraryService.originalData(for: asset) : nil
                // The user may edit or remove the course while Vision or iCloud is busy.
                guard let course = store.course(id: snapshot.id), course.snapshot == snapshot else { break }
                if let file {
                    relativePath = try? MaterialFileStore.save(data: file.0, ext: file.1, major: course.majorFolderName,
                                                               course: course.name, capturedAt: capturedAt,
                                                               periodText: occurrence.course.periodText)
                    MaterialFileStore.appendNote(major: course.majorFolderName, course: course.name, capturedAt: capturedAt,
                                                 title: analysis.title, summary: analysis.summary, keywords: analysis.keywords)
                }
                let material = StudyMaterial(assetLocalIdentifier: asset.localIdentifier, capturedAt: capturedAt,
                                             week: occurrence.week, relativeFilePath: relativePath,
                                             title: analysis.title, summary: analysis.summary,
                                             keywords: analysis.keywords, course: course)
                store.context.insert(material)
                known.insert(asset.localIdentifier)
                skippedIDs.remove(asset.localIdentifier)
                accepted.append(asset)
            }

            if !accepted.isEmpty, let course = store.course(id: snapshot.id), course.snapshot == snapshot {
                do {
                    let album: PHAssetCollection
                    if let cached = albumCache[course.id] {
                        album = cached
                    } else {
                        let folder = try await PhotoLibraryService.folder(named: course.majorFolderName)
                        album = try await PhotoLibraryService.album(named: "\(course.name) · 复习资料", in: folder)
                        albumCache[course.id] = album
                    }
                    try await PhotoLibraryService.add(accepted, to: album)
                } catch {
                    print("写入相簿失败：\(error)")
                }
                added += accepted.count
                store.save()
            }
        }

        SharedSettings.defaults.set(Array(skippedIDs.suffix(5_000)), forKey: Self.skippedKey)
        progress = 1
        result = .finished(added: added, skipped: skipped)
    }
}
