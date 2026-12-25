import Photos
import SwiftData
import SwiftUI

struct MaterialsView: View {
    @Namespace private var motion
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Query(sort: [SortDescriptor(\Course.name)]) private var courses: [Course]
    @EnvironmentObject private var classifier: PhotoClassifier

    private var majors: [(String, [Course])] {
        Dictionary(grouping: courses) { $0.majorFolderName }
            .map { ($0.key, uniqueByName($0.value)) }
            .sorted { $0.0 < $1.0 }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    classifyCard
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                }
                ForEach(majors, id: \.0) { major, list in
                    Section {
                        ForEach(list) { course in
                            NavigationLink {
                                CourseMaterialsView(courseName: course.name, major: major)
                                    .motionDestination(course.id, in: motion)
                            } label: {
                                HStack {
                                    Circle().fill(Color(hex: course.colorHex)).frame(width: 10, height: 10)
                                    Text(L.t("{0} · 复习资料", course.name))
                                    Spacer()
                                    Text("\(materialCount(named: course.name))").foregroundStyle(.secondary)
                                        .contentTransition(reduce ? .opacity : .numericText())
                                }
                            }
                            .motionSource(course.id, in: motion, radius: 16)
                        }
                    } header: {
                        Label(major, systemImage: "folder")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(GlassBackground())
            .navigationTitle(L.t("复习资料"))
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L.t("在“文件”中打开"), systemImage: "folder") { openFilesApp() }
                }
            }
        }
    }

    private var classifyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L.t("自动归类上课照片"), systemImage: "apple.intelligence").font(.headline)
            Text(L.t("授权后按拍摄时间匹配课程，在“照片”中按专业建文件夹、按课程建相簿。可在设置中关闭自动归类与文件副本。"))
                .font(.subheadline).foregroundStyle(.secondary)
            if classifier.isRunning {
                ProgressView(value: classifier.progress) { Text(classifier.status).font(.caption) }
            } else if let summary = classifier.lastSummary {
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button(L.t("归类最近 7 天")) {
                    Task { await classifier.classifyRecent(days: 7, requestAccessIfNeeded: true) }
                }
                .buttonStyle(.glassProminent)
                Button(L.t("整个学期")) {
                    Task { await classifier.classifyRecent(days: 200, requestAccessIfNeeded: true) }
                }
                .buttonStyle(.glass)
            }
            .disabled(classifier.isRunning)
        }
        .padding(18)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
        .padding(.vertical, 4)
        .animation(reduce ? .easeOut(duration: 0.14) : .smooth(duration: 0.3), value: classifier.isRunning)
    }

    /// 同一门课一周多次上课时只显示一次。
    private func uniqueByName(_ list: [Course]) -> [Course] {
        var seen = Set<String>()
        return list.filter { seen.insert($0.name).inserted }
    }

    private func materialCount(named name: String) -> Int {
        courses.filter { $0.name == name }.reduce(0) { $0 + $1.materials.count }
    }

    private func openFilesApp() {
        try? FileManager.default.createDirectory(at: MaterialFileStore.rootURL, withIntermediateDirectories: true)
        if let url = URL(string: "shareddocuments://" + MaterialFileStore.rootURL.path) {
            UIApplication.shared.open(url)
        }
    }
}

struct CourseMaterialsView: View {
    @Namespace private var motion
    let courseName: String
    let major: String

    @Query private var materials: [StudyMaterial]

    init(courseName: String, major: String) {
        self.courseName = courseName
        self.major = major
        _materials = Query(filter: #Predicate<StudyMaterial> { $0.course?.name == courseName },
                           sort: [SortDescriptor(\StudyMaterial.capturedAt, order: .reverse)])
    }

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 8)]

    var body: some View {
        ScrollView {
            if materials.isEmpty {
                ContentUnavailableView(L.t("暂无资料"), systemImage: "photo.on.rectangle",
                                       description: Text(L.t("上课时拍下板书或 PPT，回到 App 后会自动归类到这里。")))
                    .padding(.top, 60)
            } else {
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(materials) { material in
                        MaterialTile(material: material, motion: motion)
                    }
                }
                .padding()
            }
        }
        .background(GlassBackground())
        .navigationTitle(courseName)
    }
}

private struct MaterialTile: View {
    let material: StudyMaterial
    let motion: Namespace.ID
    @State private var preview: UIImage?
    @State private var photoSize: CGSize?

    var body: some View {
        NavigationLink {
            MaterialDetailView(material: material, preview: preview, photoSize: photoSize)
                .motionDestination(material.assetLocalIdentifier, in: motion)
        } label: {
            AssetThumbnail(localIdentifier: material.assetLocalIdentifier, image: $preview,
                           onSize: { photoSize = $0 })
                .frame(height: 104)
                .clipShape(.rect(cornerRadius: 12))
                .overlay(alignment: .bottomLeading) {
                    Text(L.t("第{0}周", material.week))
                        .font(.caption2.bold())
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .glassEffect(.regular, in: .capsule)
                        .padding(4)
                }
        }
        .buttonStyle(CardPress())
        .accessibilityIdentifier("materialTile")
        .motionSource(material.assetLocalIdentifier, in: motion, radius: 12)
    }
}

struct MaterialDetailView: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    let material: StudyMaterial
    let preview: UIImage?
    let photoSize: CGSize?
    @State private var fullImage: UIImage?
    @State private var transcript: String?
    @State private var reading = false
    @State private var transcriptExpanded = false
    private enum Anchor { case transcript }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                content
            }
            .onChange(of: transcriptExpanded) { _, expanded in
                // The disclosure can start just above the floating tab bar.
                guard expanded else { return }
                withAnimation(reduce ? nil : .smooth(duration: 0.34)) {
                    scroll.scrollTo(Anchor.transcript, anchor: .top)
                }
            }
        }
        .background(GlassBackground())
        .task(id:reading) {
            guard reading else {return}
            defer {reading=false}
            guard let asset=PhotoLibraryService.asset(id:material.assetLocalIdentifier),
                  let image=await PhotoLibraryService.image(for:asset,maxDimension:2560) else {transcript="";return}
            transcript=await MaterialAnalyzer.transcription(image)
        }
        .navigationTitle(L.t("资料详情"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            AssetThumbnail(localIdentifier: material.assetLocalIdentifier, image: $fullImage,
                           preview: preview, targetSize: 1_400, contentMode: .fit, photoSize: photoSize)
                .clipShape(.rect(cornerRadius: 20))
            VStack(alignment: .leading, spacing: 8) {
                Text(material.title).font(.title3.bold())
                Text(material.capturedAt, format: .dateTime.year().month().day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
                if !material.summary.isEmpty { Text(material.summary).textSelection(.enabled) }
                if reading {
                    ProgressView()
                } else if let transcript, !transcript.isEmpty {
                    DisclosureGroup(L.t("识别原文"), isExpanded: $transcriptExpanded) {
                        Text(transcript).textSelection(.enabled)
                    }
                    .id(Anchor.transcript)
                } else {
                    if transcript != nil { Text(L.t("未读到文字，请检查照片权限或清晰度。")).font(.caption) }
                    Button(L.t("查看识别原文")) { reading=true }
                }
                if !material.keywords.isEmpty {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:120))]) {
                        ForEach(material.keywords, id: \.self) { keyword in
                            Text(keyword).font(.caption)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .glassEffect(.regular, in: .capsule)
                        }
                    }
                }
            }
            .animation(reduce ? .easeOut(duration: 0.14) : .smooth(duration: 0.3), value: reading)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
        }
        .padding()
    }
}

private struct AssetThumbnail: View {
    let localIdentifier: String
    @Binding var image: UIImage?
    var preview: UIImage? = nil
    var targetSize: CGFloat = 300
    var contentMode: ContentMode = .fill
    var photoSize: CGSize? = nil
    var onSize: ((CGSize) -> Void)? = nil
    @State private var unavailable = false

    var body: some View {
        Group {
            if let display = image ?? preview {
                // Keep the same image geometry during zoom and the high-resolution swap.
                Image(uiImage: display)
                    .resizable()
                    .aspectRatio(photoSize ?? (preview ?? display).size, contentMode: contentMode)
                    .id(image != nil)
                    .transition(.opacity)
            } else {
                // A tap can arrive while the grid is still downloading an iCloud photo.
                if let photoSize {
                    placeholder.aspectRatio(photoSize, contentMode: .fit)
                } else {
                    placeholder
                }
            }
        }
        .frame(maxWidth: .infinity)
        .clipped()
        .task(id: localIdentifier) {
            guard image == nil else { return }
            unavailable = false
            guard let asset = PhotoLibraryService.asset(id: localIdentifier) else {
                unavailable = true
                return
            }
            if asset.pixelWidth > 0 && asset.pixelHeight > 0 {
                onSize?(CGSize(width: asset.pixelWidth, height: asset.pixelHeight))
            }
            guard let loaded = await PhotoLibraryService.image(for: asset, maxDimension: targetSize) else {
                if !Task.isCancelled { unavailable = true }
                return
            }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) { image = loaded }
        }
    }

    private var placeholder: some View {
        Rectangle().fill(.quaternary).overlay {
            if unavailable { Image(systemName: "photo.badge.exclamationmark") }
            else { ProgressView() }
        }
    }
}
