import PhotosUI
import SwiftData
import SwiftUI

struct ImportView: View {
    @Namespace private var motion
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query private var existing: [Course]

    @State private var showFileImporter = false
    @State private var photoItem: PhotosPickerItem?
    @State private var pastedText = ""
    @State private var showPaste = false
    @State private var submittedText: String?
    @State private var showProgress = false

    @State private var isProcessing = false
    @State private var errorMessage: String?
    @State private var outcome: ImportOutcome?
    @State private var drafts: [CourseDraft] = []
    @State private var expandedDrafts: Set<CourseDraft.ID> = []
    @State private var major = SharedSettings.defaultMajor
    @State private var replaceExisting = false
    @State private var weekScope: ImportWeekScope = .everyWeek
    @State private var manualWeek: Int?
    private var selectedWeek: Int? { outcome?.detectedTeachingWeek ?? manualWeek }
    private var needsWeek: Bool { weekScope == .screenshotWeek && selectedWeek == nil }
    @State private var showSaveReviewAlert = false

    var body: some View {
        NavigationStack {
            ZStack {
                if outcome != nil {
                    previewList.transition(reduce ? .opacity : .move(edge: .trailing))
                } else {
                    sourcePicker.transition(reduce ? .opacity : .move(edge: .leading))
                }
            }
            .clipped()
            .animation(reduce ? .easeOut(duration: 0.14) : .smooth(duration: 0.36), value: outcome != nil)
            .background(GlassBackground())
            .navigationTitle(outcome == nil ? L.t("导入课程表") : L.t("确认课程"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L.t("关闭"), systemImage: "xmark", role: .close) { dismiss() }
                }
                if outcome != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L.t("保存"), systemImage: "checkmark", role: .confirm) { requestSave() }
                            .disabled(needsWeek || !drafts.contains { $0.isIncluded && $0.canCommit })
                    }
                }
            }
            .alert(L.t("仍有待确认课程"), isPresented: $showSaveReviewAlert) {
                Button(L.t("继续保存"), role: .destructive) { save() }
                Button(L.t("回去检查"), role: .cancel) {}
            } message: {
                Text(outcome?.hasUnlabeledGridCells == true
                     ? L.t("部分课格未能定位。只会保存已勾选且时间完整的课程，请先核对课表。")
                     : L.t("勾选的课程里仍有「待确认」项（字段不全或课名可疑）。未点保存前不会写入课表；建议先修改或取消勾选。"))
            }
            .fileImporter(isPresented: $showFileImporter, allowedContentTypes: TextExtractor.supportedTypes) { result in
                if case .success(let url) = result {
                    run { try await TextExtractor.extract(fileAt: url) }
                }
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                run {
                    guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                        throw ImportError.unreadable
                    }
                    return try await TextExtractor.extract(image: image)
                }
            }
            .alert(L.t("导入失败"), isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button(L.t("好"), role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .sheet(isPresented: $showPaste, onDismiss: {
                // The button is the return anchor. Keep it in place until the sheet lands.
                guard let text = submittedText else { return }
                submittedText = nil
                run { ExtractedDocument(plainText: text) }
            }) {
                pasteSheet.motionDestination("paste", in: motion)
            }
        }
    }

    // MARK: - 选择来源

    private var sourcePicker: some View {
        ScrollView {
            VStack(spacing: 14) {
                GlassEffectContainer(spacing: 14) {
                    VStack(spacing: 14) {
                        PhotosPicker(selection: $photoItem, matching: .images, preferredItemEncoding: .current) {
                            sourceRow("photo.on.rectangle.angled", L.t("从截图导入"), L.t("教务系统、App 里的课表截图"))
                        }
                        Button { showFileImporter = true } label: {
                            sourceRow("doc.richtext", L.t("从文件导入"), L.t("PDF、图片、ICS 日历、CSV、TXT、HTML"))
                        }
                        Button { showPaste = true } label: {
                            sourceRow("doc.on.clipboard", L.t("粘贴文字"), L.t("从网页或聊天里复制的课表文字"))
                        }
                        .accessibilityIdentifier("pasteTable")
                        .motionSource("paste", in: motion, radius: 22)
                    }
                }
                .buttonStyle(CardPress())
                .disabled(isProcessing)

                if showProgress {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.large)
                        Text(processingTitle).font(.headline)
                        Text(L.t("所有识别均在本机完成，课表不会上传")).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(30)
                    .glassEffect(.regular, in: .rect(cornerRadius: 24))
                }

                versionLabel
                Label(intelligenceCaption, systemImage: AIScheduleExtractor.isAvailable ? "apple.intelligence" : "text.viewfinder")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
            }
            .padding()
            .animation(reduce ? .easeOut(duration: 0.14) : .smooth(duration: 0.32), value: showProgress)
            .task(id: isProcessing) {
                guard isProcessing else { return }
                // Short text imports often finish before a spinner would be visible.
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                if isProcessing && !Task.isCancelled { showProgress = true }
            }
        }
    }

    @ViewBuilder private var versionLabel: some View {
        if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
            Text("Classio \(version) · Build \(build)").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var processingTitle: String {
        if AIScheduleExtractor.isAvailable && SharedSettings.useAppleIntelligence {
            return L.t("正在识别课程表…")
        }
        return L.t("正在用本地规则识别课程表…")
    }

    private var intelligenceCaption: String {
        if AIScheduleExtractor.isAvailable {
            return L.t("可用 Apple 智能辅助；超星网格也会优先用本地规则。")
        }
        return L.t("此机型无 Apple 智能，将使用本机 Vision OCR + 本地规则识别（可正常导入截图）。")
    }

    private func sourceRow(_ symbol: String, _ title: String, _ subtitle: String) -> some View {
        HStack(spacing: 16) {
            Image(systemName: symbol).font(.title2).frame(width: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .padding(18)
        .contentShape(.rect)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
    }

    private var pasteSheet: some View {
        NavigationStack {
            TextEditor(text: $pastedText)
                .scrollContentBackground(.hidden)
                .padding()
                .background(GlassBackground())
                .navigationTitle(L.t("粘贴课表文字"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L.t("取消"), systemImage: "xmark", role: .cancel) { showPaste = false }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L.t("识别"), role: .confirm) {
                            submittedText = pastedText
                            showPaste = false
                        }
                        .disabled(pastedText.isEmpty)
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }

    // MARK: - 预览

    private var previewList: some View {
        List {
            Section {
                if let outcome {
                    Label(L.t("{0} · 识别到 {1} 条课程", outcome.engine.label, drafts.count), systemImage: outcome.engine.symbol)
                    if outcome.printedCardCount > 0 {
                        Label(L.t("原图检测到 {0} 个课块 · 已勾选 {1} 条", outcome.printedCardCount, drafts.filter { $0.isIncluded }.count),
                              systemImage: "square.grid.3x3")
                            .font(.subheadline)
                    }
                    if let week = outcome.detectedTeachingWeek {
                        Label(L.t("截图显示第 {0} 周", week), systemImage: "calendar")
                            .foregroundStyle(.secondary)
                    }
                }
                if !drafts.isEmpty && drafts.allSatisfy({ $0.teacher.isEmpty }) {
                    Text(L.t("未识别到教师姓名，已留空。可以稍后补充。")).font(.caption).foregroundStyle(.secondary)
                }
                TextField(L.t("专业（资料归档文件夹）"), text: $major)

                Picker(L.t("周次归属"), selection: $weekScope) {
                    ForEach(ImportWeekScope.allCases) { scope in
                        if scope != .autoDetected || outcome?.requiresWeekChoice != true {
                            Text(scope == .screenshotWeek && outcome?.detectedTeachingWeek == nil
                                 ? L.t("指定一周") : scope.title(detectedWeek: selectedWeek)).tag(scope)
                        }
                    }
                }
                .onChange(of: weekScope) { _, _ in updateWeeks() }

                if weekScope == .screenshotWeek && outcome?.detectedTeachingWeek == nil {
                    Picker(L.t("教学周"), selection: $manualWeek) {
                        Text(L.t("请选择")).tag(nil as Int?)
                        ForEach(1...30, id: \.self) { week in
                            Text(L.t("第 {0} 周", week)).tag(Optional(week))
                        }
                    }
                    .onChange(of: manualWeek) { _, _ in updateWeeks() }
                }

                Toggle(L.t("替换现有课表（{0} 门）", existing.count), isOn: $replaceExisting)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(weekScopeFooter)
                    if !replaceExisting && !existing.isEmpty {
                        Text(L.t("合并时保留已有周次。原来每周都上的课程仍为每周。"))
                    }
                    versionLabel
                }
            }

            if !reviewHints.isEmpty {
                Section {
                    ForEach(reviewHints, id: \.self) { hint in
                        Label(hint, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text(L.t("请核对"))
                }
            }

            ForEach(1...7, id: \.self) { day in
                if drafts.contains(where: { $0.weekday == day }) {
                    Section(L.day(day)) {
                        ForEach($drafts) { $draft in
                            if draft.weekday == day {
                                let id = draft.id
                                DraftRow(draft: $draft, needsWeek: needsWeek, expanded: expandedDrafts.contains(id)) {
                                    if expandedDrafts.contains(id) { expandedDrafts.remove(id) }
                                    else { expandedDrafts.insert(id) }
                                }
                                .swipeActions {
                                    Button(L.t("删除"), systemImage: "trash", role: .destructive) {
                                        expandedDrafts.remove(id)
                                        drafts.removeAll { $0.id == id }
                                    }
                                }
                                // Inserting a separate row keeps the summary still while the fields open.
                                if expandedDrafts.contains(id) {
                                    DraftFields(draft: $draft)
                                        .transition(.opacity)
                                }
                            }
                        }
                    }
                }
            }

            Section {
                Button(L.t("重新选择"), systemImage: "arrow.counterclockwise") {
                    outcome = nil
                    expandedDrafts.removeAll()
                    drafts = []
                    photoItem = nil
                }
            }
        }
        .scrollContentBackground(.hidden)
    }

    private var reviewHints: [String] {
        var hints: [String] = []
        let included = drafts.filter(\.isIncluded)
        if outcome?.hasUnlabeledGridCells == true {
            hints.append(L.t("部分格子的内容或节次无法核对，未自动导入。请检查原图，必要时补一张更清晰的截图。"))
        }
        let suspicious = included.filter {
            OCRCleanup.looksLikeMergedCourses($0.name) || OCRCleanup.isBogusCourseName($0.name)
        }
        if !suspicious.isEmpty {
            hints.append(L.t("有 {0} 门课名疑似识别拼接错误，请点「修改」检查或取消勾选。", suspicious.count))
        }
        let missingRooms = included.filter { $0.classroom.isEmpty }.count
        let missingTeachers = included.filter { $0.teacher.isEmpty }.count
        if missingRooms > 0 { hints.append(L.t("有 {0} 条课程未读到教室。", missingRooms)) }
        if missingTeachers > 0 && missingTeachers < included.count { hints.append(L.t("有 {0} 条课程未读到教师姓名。原图未显示时请留空，或从课程详情手动补充。", missingTeachers)) }
        // 同学期同学段冲突仅提示，不自动删除（可能是单双周两套课）
        var seen: [String: Int] = [:]
        for d in included where d.hasClockTime {
            let key = "\(d.weekday)-\(d.startMinutes)-\(d.endMinutes)"
            seen[key, default: 0] += 1
        }
        let conflicts = seen.values.filter { $0 > 1 }.count
        if conflicts > 0 {
            hints.append(L.t("有 {0} 个时段存在多门课，若非单双周两套请核对。", conflicts))
        }
        return hints
    }

    private func updateWeeks() {
        if weekScope == .autoDetected, let original = outcome?.drafts {
            for i in drafts.indices {
                if let match = original.first(where: { $0.id == drafts[i].id }) {
                    drafts[i].weeks = match.weeks
                }
            }
        } else {
            ScheduleImporter.applyWeekScope(weekScope, detectedWeek: selectedWeek,
                                            to: &drafts, overwriteExplicit: true)
        }
    }

    private var weekScopeFooter: String {
        let week = selectedWeek
        switch weekScope {
        case .autoDetected:
            return L.t("默认保留截图里每门课自己的周次（含「单周」「双周」）。若识别有误，可改选手动选项整表覆盖，或点「修改」逐门调整。")
        case .screenshotWeek:
            if let week {
                return L.t("本次导入的课程归入第 {0} 周。", week)
            }
            return L.t("未读到教学周。请先选一周，或在“周次归属”中指定重复规则。")
        case .oddWeeks:
            return L.t("把当前列表里全部课程改成单周（1、3、5…）。")
        case .evenWeeks:
            return L.t("把当前列表里全部课程改成双周（2、4、6…）。")
        case .everyWeek:
            return L.t("周次留空表示每周都上。")
        }
    }

    // MARK: - Actions

    private func run(_ extract: @escaping () async throws -> ExtractedDocument) {
        isProcessing = true
        Task {
            defer { showProgress = false; isProcessing = false }
            do {
                let document = try await extract()
                let result = await ScheduleImporter.parse(document)
                if result.drafts.isEmpty {
                    errorMessage = L.t("没有识别出可定位的课程。请保留星期和节次或时间表头，换一张清晰、完整的截图，或手动添加。")
                } else {
                    manualWeek = nil
                    drafts = result.previewDrafts
                    outcome = result
                    weekScope = result.initialWeekScope
                    // 已有课表时默认合并，避免冲掉另一半单/双周
                    replaceExisting = existing.isEmpty
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func requestSave() {
        let included = drafts.filter { $0.isIncluded }
        let incomplete = included.filter { !$0.canCommit || $0.needsReview }
        if !incomplete.isEmpty || outcome?.hasUnlabeledGridCells == true {
            showSaveReviewAlert = true
        } else {
            save()
        }
    }

    private func save() {
        // 关闭/取消不会走到这里；仅确认保存才写入。无节次/时间的项即使勾选也不写入。
        let majorName = major.trimmingCharacters(in: .whitespaces)
        do {
            try CourseImportStore.save(drafts, major: majorName, replacing: replaceExisting, in: context)
        } catch {
            errorMessage = L.t("课程未能保存，请重试。\\n{0}", error.localizedDescription)
            return
        }
        if !majorName.isEmpty { SharedSettings.defaults.set(majorName, forKey: SharedSettings.Key.defaultMajor) }
        Task { await AppCoordinator.shared.refreshAll() }
        dismiss()
    }
}

private struct DraftRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Binding var draft: CourseDraft
    let needsWeek: Bool
    let expanded: Bool
    let toggle: () -> Void

    var body: some View {
        HStack {
            Button {
                withAnimation(.easeOut(duration: 0.18)) { draft.isIncluded.toggle() }
            } label: {
                Image(systemName: draft.isIncluded ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .contentTransition(reduce ? .opacity : .symbolEffect(.replace))
                    .foregroundStyle(draft.isIncluded ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(draft.name).font(.headline)
                    if draft.needsReview {
                        Text(draft.reviewBadge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    }
                }
                Text("\(draft.periodText) · \(draft.timeText) · \(draft.classroom.isEmpty ? L.t("未设置教室") : draft.classroom)"
                     + (draft.teacher.isEmpty ? "" : " · \(draft.teacher)"))
                    .font(.caption).foregroundStyle(.secondary)
                Text(needsWeek ? L.t("教学周待选") : draft.weeks.isEmpty ? L.t("每周") : draft.weeks.map(String.init).joined(separator:", ")).font(.caption2).foregroundStyle(.tertiary)
            }
            Spacer()
            Button(expanded ? L.t("完成") : L.t("修改")) {
                withAnimation(reduce ? .easeOut(duration: 0.14) : .smooth(duration: 0.30)) { toggle() }
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
        .opacity(draft.isIncluded ? 1 : 0.5)
    }
}

private struct DraftFields: View {
    @Binding var draft: CourseDraft
    @State private var weekInput: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(L.t("课程名称"), text: $draft.name)
            TextField(L.t("教室"), text: $draft.classroom)
            TextField(L.t("教师"), text: $draft.teacher)
            Picker(L.t("星期"), selection: $draft.weekday) {
                ForEach(1...7, id: \.self) { Text(L.day($0)).tag($0) }
            }
            let lastPeriod = max(SharedSettings.periodSlots.last?.index ?? 1, draft.startPeriod, draft.endPeriod)
            Stepper(L.t("开始：第{0}节", max(draft.startPeriod, 1)), value: Binding(
                get: { max(draft.startPeriod, 1) },
                set: { draft.startPeriod = $0; recomputeTimes() }
            ), in: 1...lastPeriod)
            Stepper(L.t("结束：第{0}节", max(draft.endPeriod, draft.startPeriod, 1)), value: Binding(
                get: { max(draft.endPeriod, draft.startPeriod, 1) },
                set: { draft.endPeriod = $0; recomputeTimes() }
            ), in: max(draft.startPeriod, 1)...lastPeriod)
            TextField(L.t("周次（如 13 或 1,3,5，留空为每周）"), text: Binding(
                get: { weekInput ?? draft.weeks.map(String.init).joined(separator: ",") },
                set: { weekInput = $0; draft.weeks = WeeksParser.parse($0) }
            ))
            .onChange(of: draft.weeks) { _, weeks in
                if let weekInput, WeeksParser.parse(weekInput) != weeks { self.weekInput = nil }
            }
        }
        .opacity(draft.isIncluded ? 1 : 0.5)
    }

    private func recomputeTimes() {
        let slots = SharedSettings.periodSlots
        if draft.endPeriod < draft.startPeriod { draft.endPeriod = draft.startPeriod }
        if let s = PeriodTable.slot(draft.startPeriod, in: slots) { draft.startMinutes = s.startMinutes }
        if let e = PeriodTable.slot(draft.endPeriod, in: slots) { draft.endMinutes = e.endMinutes }
    }
}
