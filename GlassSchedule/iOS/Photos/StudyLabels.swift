import Foundation
#if os(iOS)
import NaturalLanguage
import SwiftUI
import Translation

extension Binding where Value == String {
    /// A change of locale must never rename the folder in the store.
    @MainActor var displayedMajor: Binding<String> {
        Binding(get: { StudyLabels.major(wrappedValue) }, set: { value in
            if value != StudyLabels.major(wrappedValue) { wrappedValue = value }
        })
    }
}
#endif

/// Display names are never used as SwiftData keys, album titles or file paths.
/// Short academic terms and course levels are often ambiguous to language detection.
enum StudyLabels {
    private static let glossary: [[String]] = [
        // Order follows L.languages. Each spelling can be the original input.
        ["我的专业","我的專業","My major","専攻","내 전공","Ma filière","Mi carrera","Bölümüm"],
        ["未分类专业","未分類專業","Unassigned major","専攻未設定","미지정 전공","Filière non précisée","Sin carrera asignada","Bölüm belirtilmedi"],
        ["水利工程","水利工程","Water Resources Engineering","水利工学","수리공학","Génie hydraulique","Ingeniería hidráulica","Su Kaynakları Mühendisliği"],
        ["工程造价","工程造價","Construction Cost Estimation","建設積算","건설 공사비 산정","Estimation des coûts de construction","Presupuestos de construcción","İnşaat Maliyet Hesabı"],
        ["水利工程造价","水利工程造價","Water Project Cost Estimation","水利工事積算","수리 공사비 산정","Estimation du coût des travaux hydrauliques","Presupuestos de obras hidráulicas","Su Yapılarında Maliyet Hesabı"],
        ["水利造价软件应用","水利造價軟體應用","Cost Estimating Software for Water Projects","水利工事積算ソフトの活用","수리 공사비 산정 소프트웨어 활용","Logiciels de chiffrage des travaux hydrauliques","Software de presupuestos de obras hidráulicas","Su Yapılarında Maliyet Yazılımları"],
        ["建设工程项目管理","建設工程專案管理","Construction Project Management","建設プロジェクト管理","건설 프로젝트 관리","Gestion de projets de construction","Gestión de proyectos de construcción","İnşaat Proje Yönetimi"],
        ["工程制图","工程製圖","Engineering Drawing","機械製図","공학 제도","Dessin technique","Dibujo técnico","Teknik Resim"],
        ["数学","數學","Mathematics","数学","수학","Mathématiques","Matemáticas","Matematik"],
        ["高等数学","高等數學","Advanced Mathematics","高等数学","고등 수학","Mathématiques supérieures","Matemáticas avanzadas","Yüksek Matematik"],
        ["线性代数","線性代數","Linear Algebra","線形代数","선형대수학","Algèbre linéaire","Álgebra lineal","Lineer Cebir"],
        ["物理","物理","Physics","物理学","물리학","Physique","Física","Fizik"],
        ["大学物理","大學物理","College Physics","大学物理学","대학물리학","Physique universitaire","Física universitaria","Üniversite Fiziği"],
        ["化学","化學","Chemistry","化学","화학","Chimie","Química","Kimya"],
        ["生物学","生物學","Biology","生物学","생물학","Biologie","Biología","Biyoloji"],
        ["历史","歷史","History","歴史","역사","Histoire","Historia","Tarih"],
        ["英语","英語","English","英語","영어","Anglais","Inglés","İngilizce"],
        ["大学英语","大學英語","College English","大学英語","대학 영어","Anglais universitaire","Inglés universitario","Üniversite İngilizcesi"],
        ["中国近现代史纲要","中國近現代史綱要","Modern Chinese History","中国近現代史概論","중국 근현대사 개론","Histoire de la Chine moderne","Historia de la China moderna","Modern Çin Tarihi"],
        ["大学体育","大學體育","College Physical Education","大学体育","대학 체육","Éducation physique universitaire","Educación física universitaria","Üniversite Beden Eğitimi"],
        ["计算机科学","電腦科學","Computer Science","計算機科学","컴퓨터 과학","Informatique","Ciencias de la computación","Bilgisayar Bilimi"],
        ["程序设计基础","程式設計基礎","Programming Fundamentals","プログラミング基礎","프로그래밍 기초","Bases de la programmation","Fundamentos de programación","Programlamanın Temelleri"],
        ["数据结构","資料結構","Data Structures","データ構造","자료 구조","Structures de données","Estructuras de datos","Veri Yapıları"]
    ]

    private static func key(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping.lowercased()
            .split(whereSeparator: \.isWhitespace).joined()
    }

    private static let terms: [String: [String]] = {
        var result = [String: [String]]()
        for row in glossary where row.count == L.languages.count {
            for term in row { result[key(term)] = row }
        }
        return result
    }()

    static func major(_ raw: String, language: String = L.current) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value == "我的专业" || value == "未分类专业" else { return raw }
        return title(value, language: language) ?? raw
    }

    static func title(_ raw: String, language: String) -> String? {
        guard let index = L.languages.firstIndex(of: language) else { return nil }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let row = terms[key(name)] { return row[index] }
        // Only separate a suffix from a known subject. Never infer the level
        // from a dash or equals sign that OCR may have read as punctuation.
        let levels = ["一":"I","二":"II","三":"III","四":"IV","五":"V","六":"VI"]
        let width = name.reversed().prefix { $0.isNumber || "一二三四五六=-–—ⅠⅡⅢⅣⅤⅥ".contains($0) }.count
        if width > 0, let row = terms[key(String(name.dropLast(width)))] {
            let suffix = String(name.suffix(width))
            let eastAsian = language.hasPrefix("zh") || language == "ja"
            return row[index] + (eastAsian ? suffix : " " + (levels[suffix] ?? suffix))
        }
        if language.hasPrefix("zh"), name.range(of: #"\p{Han}"#, options: .regularExpression) != nil,
           name.range(of: #"[\p{Kana}\p{Hiragana}\p{Hangul}]"#, options: .regularExpression) == nil {
            return name.applyingTransform(StringTransform(language == "zh-Hant" ? "Hans-Hant" : "Hant-Hans"), reverse: false)
        }
        return nil
    }

    #if os(iOS)
    /// Use only already installed language pairs. Unrecognized identifiers and
    /// unavailable languages keep their exact source spelling, without a prompt.
    static func deviceTitle(_ raw: String, language: String) async -> String? {
        guard !Task.isCancelled, raw.filter(\.isLetter).count >= 2,
              raw.range(of: #"^[A-Z0-9_.\- ]+$"#, options: .regularExpression) == nil,
              let detected = NLLanguageRecognizer.dominantLanguage(for: raw) else { return nil }
        let source = Locale.Language(identifier: detected.rawValue)
        let target = Locale.Language(identifier: language)
        guard source.languageCode != target.languageCode,
              await LanguageAvailability().status(from: source, to: target) == .installed,
              !Task.isCancelled else { return nil }
        let session = TranslationSession(installedSource: source, target: target)
        guard let result = try? await session.translate(raw), !Task.isCancelled else { return nil }
        let title = result.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }
    #endif
}

/// Keep facts in the classifier, not messages rendered in a previous locale.
enum PhotoSortMessage: Equatable {
    case searching
    case analyzing(String, week: Int, count: Int)
    case permissionRequired
    case finished(added: Int, skipped: Int)

    func text(courseTitle: (String) -> String = { $0 }) -> String {
        switch self {
        case .searching: return L.t("正在查找上课期间拍摄的照片…")
        case .analyzing(let name, let week, let count):
            return L.t("正在分析「{0}」第{1}周的 {2} 张照片…", courseTitle(name), week, count)
        case .permissionRequired: return L.t("未获得照片访问权限。可在系统设置中允许访问所选照片。")
        case .finished(let added, let skipped):
            if added == 0 && skipped == 0 { return L.t("没有发现新的上课照片") }
            return L.t("新归类 {0} 张照片", added) + (skipped > 0 ? L.t("，跳过 {0} 张非学习资料", skipped) : "")
        }
    }
}
