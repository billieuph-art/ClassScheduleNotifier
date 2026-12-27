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
            let candidates = courses.filter {
                $0.name == draft.name && $0.classroom == draft.classroom &&
                $0.weekday == draft.weekday &&
                ($0.startPeriod == 0 || draft.startPeriod == 0 ||
                 ($0.startPeriod == draft.startPeriod && $0.endPeriod == draft.endPeriod)) &&
                $0.startMinutes == draft.startMinutes && $0.endMinutes == draft.endMinutes
            }
            // A merge into another major must not move an existing course's notes.
            let exactMajor = candidates.filter { $0.major == major }
            let inMajor = !exactMajor.isEmpty ? exactMajor : candidates.filter {
                candidates.count == 1 && ($0.major.isEmpty || major.isEmpty)
            }
            let exactPeriods = inMajor.filter { $0.startPeriod == draft.startPeriod && $0.endPeriod == draft.endPeriod }
            let sameSlot = exactPeriods.isEmpty ? inMajor : exactPeriods
            // An absent teacher is safe to fill only when the match is unambiguous.
            let teachers = sameSlot.filter { $0.teacher == draft.teacher }
            let match = teachers.count == 1 ? teachers[0] :
                (sameSlot.count == 1 && (draft.teacher.isEmpty || sameSlot[0].teacher.isEmpty)
                    ? sameSlot[0] : nil)
            if let match {
                // [] means every week, including when the incoming screenshot shows one week.
                if match.weeks.isEmpty || draft.weeks.isEmpty {
                    match.weeks = []
                    match.weekRange = nil
                } else {
                    match.weeks = Set(match.weeks + draft.weeks).sorted()
                    // Keep an interval only when it still describes the entire union.
                    match.weekRange = [match.weekRange, draft.weekRange].compactMap { $0 }
                        .filter { range in match.weeks.allSatisfy(range.contains) }
                        .max { $0.count < $1.count }
                }
                if match.teacher.isEmpty { match.teacher = draft.teacher }
                if match.startPeriod == 0 && draft.startPeriod > 0 {
                    match.startPeriod = draft.startPeriod
                    match.endPeriod = draft.endPeriod
                }
                if !major.isEmpty { match.major = major }
            } else {
                let course = draft.makeCourse(major: major)
                course.weekRange = draft.weeks.isEmpty ? nil : draft.weekRange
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
