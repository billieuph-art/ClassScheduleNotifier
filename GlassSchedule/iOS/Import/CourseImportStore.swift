import SwiftData

/// Only confirmed drafts enter the store. A merge must never shorten an existing schedule.
@MainActor
enum CourseImportStore {
    static func save(_ drafts: [CourseDraft], major: String, replacing: Bool,
                     in context: ModelContext) throws {
        let selected = drafts.filter { $0.isIncluded && $0.canCommit }
        guard !selected.isEmpty else { return }

        // Keep unrelated, pending edits outside the rollback boundary.
        if context.hasChanges { try context.save() }
        var courses = try context.fetch(FetchDescriptor<Course>())
        if replacing {
            for course in courses { context.delete(course) }
            courses.removeAll()
        }

        for draft in selected {
            let sameSlot = courses.filter {
                $0.name == draft.name && $0.classroom == draft.classroom &&
                $0.weekday == draft.weekday &&
                $0.startPeriod == draft.startPeriod && $0.endPeriod == draft.endPeriod &&
                $0.startMinutes == draft.startMinutes && $0.endMinutes == draft.endMinutes
            }
            // An absent teacher is safe to fill only when the match is unambiguous.
            let match = sameSlot.first { $0.teacher == draft.teacher } ??
                (sameSlot.count == 1 && (draft.teacher.isEmpty || sameSlot[0].teacher.isEmpty)
                    ? sameSlot[0] : nil)
            if let match {
                // [] means every week, including when the incoming screenshot shows one week.
                if match.weeks.isEmpty || draft.weeks.isEmpty {
                    match.weeks = []
                } else {
                    match.weeks = Set(match.weeks + draft.weeks).sorted()
                }
                if match.teacher.isEmpty { match.teacher = draft.teacher }
                if !major.isEmpty { match.major = major }
            } else {
                let course = draft.makeCourse(major: major)
                context.insert(course)
                courses.append(course)
            }
        }
        do {
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }
}
