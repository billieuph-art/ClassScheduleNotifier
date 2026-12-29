import Foundation
import CoreGraphics

/// OCR 去重、重复拼接折叠、伪课名校验（纯逻辑，便于单测）。
enum OCRCleanup {
    /// 课名续接词：OCR 常把「中国近现代史」与「纲要」拆开，后者不是教师。
    static let courseContinuations: Set<String> = [
        "纲要", "基础", "原理", "概论", "导论", "教程", "实务", "设计", "分析", "统计",
        "法治", "政策", "英语", "数学", "物理", "化学", "历史", "体育", "造价", "工程",
        "软件", "实践", "实训", "听说", "综合", "实验", "上", "下", "中", "I", "II", "III",
        "（上）", "(上)", "（下）", "(下)", "（综）", "（实验）",
    ]

    static func dedupeItems(_ items: [TextItem], iouThreshold: CGFloat = 0.45) -> [TextItem] {
        var result: [TextItem] = []
        for item in items.sorted(by: { $0.rect.area > $1.rect.area }) {
            let t = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { continue }
            let duplicate = result.contains { existing in
                existing.page == item.page
                    && existing.text == item.text
                    && (iou(existing.rect, item.rect) >= iouThreshold
                        || (abs(existing.rect.midX - item.rect.midX) < 0.02
                            && abs(existing.rect.midY - item.rect.midY) < 0.02))
            }
            if !duplicate { result.append(item) }
        }
        return result.sorted { $0.rect.minY < $1.rect.minY || ($0.rect.minY == $1.rect.minY && $0.rect.minX < $1.rect.minX) }
    }

    static func dedupeLines(_ lines: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in lines {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { continue }
            if seen.insert(t).inserted { result.append(t) }
        }
        return result
    }

    /// 「高等数学（上）×3」或「计算机楼 205 计算机楼 205」→ 单份。
    static func collapseRepeatedPhrase(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 4 else { return t }

        // 「A A」空格分隔的整段重复
        let spaced = t.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        if spaced.count >= 2, spaced.count % 2 == 0 {
            let half = spaced.count / 2
            let a = spaced.prefix(half).joined(separator: " ")
            let b = spaced.suffix(half).joined(separator: " ")
            if a == b, a.count >= 2 { return a }
        }

        for len in 2...(t.count / 2) where t.count % len == 0 {
            let unit = String(t.prefix(len))
            let n = t.count / len
            if n >= 2, String(repeating: unit, count: n) == t { return unit }
        }

        for len in stride(from: min(t.count / 2, 24), through: 2, by: -1) {
            let unit = String(t.prefix(len))
            guard unit.count >= 2 else { continue }
            var rest = t
            var hits = 0
            while rest.hasPrefix(unit) {
                rest = String(rest.dropFirst(unit.count))
                hits += 1
            }
            if hits >= 2, rest.isEmpty || isWeekOrRoomFragment(rest) {
                return unit
            }
        }
        return t
    }

    static func looksLikeMergedCourses(_ name: String) -> Bool {
        let t = collapseRepeatedPhrase(name)
        if t.count < 10 { return false }
        let parenPairs = t.filter { $0 == "（" || $0 == "(" }.count
        // The two halves of a bilingual title may repeat the same course level.
        if parenPairs >= 2 {
            let translation = #"^[\p{Han}\s]+[(（]([一二三四五六七八九十0-9]+)[)）]\s*\p{Latin}[^()（）]*[(（]\1[)）]$"#
            // A translated language qualifier can appear twice in one title.
            // Keep the rejection for unrelated pairs and mismatched levels.
            let languagePair = #"(?i)^\p{Latin}[\p{Latin} .-]*\s*\((?:erst|zweit|dritt|fremd)sprache\)\s+\p{Latin}[\p{Latin} .-]*\s*\((?:1st|2nd|3rd|first|second|third|foreign) language\)$"#
            let scriptPair = #"^[A-Z]{2,8}\s*\([A-Za-z]{2,3}\)\s*[\p{Han} ]+\s*\([\p{Han}]{1,3}[文語语]\)$"#
            if ![translation, languagePair, scriptPair].contains(where: {
                t.range(of: $0, options: .regularExpression) != nil
            }) { return true }
        }
        let markers = ["大学", "高等", "线性", "程序", "思想", "中国", "形势", "离散", "数据", "概率", "体育", "英语", "物理", "数学"]
        let hits = markers.filter { t.contains($0) }.count
        if hits >= 3 && t.count >= 12 { return true }
        if hits >= 2 && t.count >= 16 { return true }
        return false
    }

    static func sanitizeCourseName(_ raw: String) -> String {
        var t = collapseRepeatedPhrase(raw)
        // 去掉「1水利工」「3水利工」这类节次数字前缀
        t = t.replacingOccurrences(of: #"^\d{1,2}(?=[\p{Han}])"#, with: "", options: .regularExpression)
        let separateWords = t.range(of: #"[\p{Latin}\p{Hangul}]"#, options: .regularExpression) != nil
        t = t.replacingOccurrences(of: #"\s+"#, with: separateWords ? " " : "", options: .regularExpression)
        // “士/土” differ by the length of one stroke; only correct the
        // unambiguous construction term, not occurrences in names/rooms.
        return t.replacingOccurrences(of: "混凝士", with: "混凝土")

    }

    static func sanitizeClassroom(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        t = collapseRepeatedPhrase(t)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        // 再压一次「计算机楼 205 计算机楼 205」
        t = collapseRepeatedPhrase(t)
        return t
    }

    static func sanitizeTeacher(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        t = collapseRepeatedPhrase(t)
        if courseContinuations.contains(t) { return "" }
        let stripped = t.replacingOccurrences(of: "老师|教授", with: "", options: .regularExpression)
        if stripped.count >= 2 { return stripped }
        return t
    }

    static func isShortSubject(_ text: String) -> Bool {
        // Compact academic titles share the length of an East Asian name.
        // Keep the person filter for unrelated text and protect academic terminology.
        // A final 史 alone is ambiguous. Match complete discipline names.
        switch text {
        case "设计史", "設計史", "艺术史", "藝術史", "芸術史", "美术史", "美術史",
             "音乐史", "音樂史", "音楽史", "文学史", "文學史", "世界史":
            return true
        default:
            break
        }
        if text.range(of: #"^(?:[\p{Han}]{2}[学學]|微?[積积]分|微分|[幾几]何|代[數数]|[統统][計计]|[數数][論论]|[美音]術|[法心物地]理)$"#,
                      options: .regularExpression) != nil {
            return true
        }
        return ["語文","语文","班會","班会","家政","童軍","童军","公民","輔導","辅导","数学","數學","国語","國語","英語","物理","化学","化學","生物","歴史","歷史","地理","音楽","音樂","美術","体育","體育","理科","社会","情報","経済","法学","수학","영어","과학","물리","국어","화학","음악","미술","역사","체육","채플","PE","EF","IT","AI"].contains(text)
    }

    /// 过滤孤立的人名，保留常见的短课名。
    static func looksLikePersonNameOnly(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "老师|教授", with: "", options: .regularExpression)
        guard t.range(of: #"^[\p{Han}]{2,3}$"#, options: .regularExpression) != nil else { return false }
        if courseContinuations.contains(t) || isShortSubject(t) || t.hasSuffix("語文") || t.hasSuffix("语文") { return false }
        let courseHints = ["大学", "高等", "数学", "英语", "物理", "体育", "程序", "线性", "思想", "中国",
                           "形势", "数据", "概率", "离散", "计算", "创新", "实验", "造价", "水利",
                           "软件", "自习", "课程", "工程", "历史", "道德", "法治", "代数",
                           "信号", "数字", "电路", "机械", "管理", "网络", "结构", "系统", "控制",
                           "材料", "测量", "会计", "遥感", "测绘", "制图", "营销", "处理", "制造",
                           "自动", "信息", "通信", "电子", "建筑", "施工", "监理"]
        if courseHints.contains(where: { t.contains($0) }) { return false }
        return true
    }

    /// 明确是教师/角色行（不是课名续接）。
    static func isClearTeacherLabel(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasSuffix("老师") || t.hasSuffix("教授") { return true }
        if t == "辅导员" || t == "体育组" || t == "指导教师组" || t.contains("教研室") { return true }
        return false
    }

    static func isBogusCourseName(_ raw: String) -> Bool {
        let t = collapseRepeatedPhrase(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if t.isEmpty { return true }
        if ScheduleJunk.isNonCourseText(t) { return true }
        if looksLikeMergedCourses(t) { return true }

        // 纯数字 / 节次序号
        if t.range(of: #"^\d{1,3}$"#, options: .regularExpression) != nil { return true }
        // 日期垃圾：11/2311/24… 或大量斜杠数字
        if t.filter({ $0 == "/" }).count >= 2 { return true }
        if t.range(of: #"\d{1,2}/\d{2}"#, options: .regularExpression) != nil, t.count <= 40 {
            let digits = t.filter(\.isNumber).count
            if digits >= 6 { return true }
        }
        // 几乎全是数字和斜杠
        let nonNoise = t.filter { !$0.isNumber && $0 != "/" && $0 != "-" && !$0.isWhitespace }
        if nonNoise.count <= 1, t.count >= 4 { return true }

        if t.range(of: #"^第?\s*\d{1,2}\s*([-－—~～]\s*\d{1,2})?\s*节"#, options: .regularExpression) != nil {
            return true
        }
        // Explicit field labels and strings made only of room codes are
        // metadata, even if multiple OCR tokens were joined into one line.
        if t.range(of: #"^(?:任课教师|任課教師|教师|教師|老师|老師|授课|授課|教室|地点|地點)\s*[:：]"#,
                   options: .regularExpression) != nil { return true }
        if t.range(of: #"^(?:[A-Za-z]-?\d{2,5}\s*)+$"#,
                   options: .regularExpression) != nil { return true }
        if isWeekOnlyName(t) { return true }
        if isRoomOnlyName(t) { return true }
        if isTeacherStack(t) { return true }
        // 纯人名绝不能当课名
        if looksLikePersonNameOnly(t) { return true }
        // 过短残片
        if t.count <= 2, !isShortSubject(t), !["体育", "自习"].contains(t) { return true }
        // 超星竖排常见半截课名（无头无尾），不得进确认页
        let halfFragments: Set<String> = [
            "水利工", "程造价", "水利造", "价软件", "程造价软件",
            "水利工水利工水利造", "程造价程造价软件",
        ]
        if halfFragments.contains(t) { return true }
        // 「X X X」重复粘连：同一词缀出现 ≥2 次且总长偏短
        if t.count >= 6, t.count <= 18 {
            for unitLen in 2...4 {
                let unit = String(t.prefix(unitLen))
                if unit.count < 2 { continue }
                var hits = 0
                var rest = t
                while rest.hasPrefix(unit) {
                    rest = String(rest.dropFirst(unit.count))
                    hits += 1
                }
                if hits >= 2, !rest.isEmpty, rest.count <= unitLen + 2 { return true }
            }
        }
        return false
    }

    static func isWeekOnlyName(_ t: String) -> Bool {
        var rest = t.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        let pattern = #"(?:[\(（]?\s*(?:单|双|每)?\s*周\s*[\)）]?|(?:第)?\d{1,2}(?:\s*[-－—~～至到]\s*\d{1,2})?\s*周(?:\s*[\(（]\s*(?:单|双)\s*周?\s*[\)）])?)"#
        var guardCount = 0
        while guardCount < 8, let r = rest.range(of: pattern, options: .regularExpression) {
            rest.removeSubrange(r)
            guardCount += 1
        }
        rest = rest.replacingOccurrences(of: #"[（()）\s\-－—]"#, with: "", options: .regularExpression)
        return rest.isEmpty
    }

    static func isRoomOnlyName(_ t: String) -> Bool {
        let collapsed = collapseRepeatedPhrase(t).replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        if collapsed.range(of: #"^(?:[东南西北]?[\p{Han}]{0,8}?(?:楼|馆|教(?!育)|室|区|院|中心|机房)[\p{Han}A-Za-z0-9\-－—]*\d{0,5}[A-Za-z0-9\-－—]*|体育馆|操场)$"#, options: .regularExpression) != nil {
            return true
        }
        if collapseRepeatedPhrase(collapsed) != collapsed {
            return isRoomOnlyName(collapseRepeatedPhrase(collapsed))
        }
        return false
    }

    /// 人名拼接，例如「王芳陈伟孙丽」「李明李明」。
    /// 不能把所有偶数长度的汉字都当成教师：那会丢掉「水利工程造价」「数字信号处理」这类课名。
    static func isTeacherStack(_ t: String) -> Bool {
        let compact = t.replacingOccurrences(of: #"\s+|老师|教授"#, with: "", options: .regularExpression)
        guard compact.count >= 4, compact.count <= 18 else { return false }
        if compact.range(of: #"^[\p{Han}]+$"#, options: .regularExpression) == nil { return false }
        let courseHints = ["大学", "高等", "数学", "英语", "物理", "体育", "程序", "线性", "思想", "中国", "形势", "数据", "概率", "离散", "计算", "创新", "实验"]
        if courseHints.contains(where: { compact.contains($0) }) { return false }
        if compact.count % 2 == 0 {
            let half = compact.count / 2
            if half >= 2, String(compact.prefix(half)) == String(compact.suffix(half)) { return true }
        }
        // 「王芳陈伟孙丽」：按 2 字切开，且每一段都像人名。仅「能被 2 整除」不够。
        guard compact.count % 2 == 0, compact.count >= 6 else { return false }
        var index = compact.startIndex
        var people = 0
        while index < compact.endIndex {
            guard let next = compact.index(index, offsetBy: 2, limitedBy: compact.endIndex) else { return false }
            let token = String(compact[index..<next])
            // A two-character Han token alone is not evidence of a person.
            // Require surname evidence in every putative name; otherwise
            // six-character subjects and unfamiliar disciplines get rejected.
            guard let surname = token.first, commonSurnames.contains(surname),
                  looksLikePersonNameOnly(token) else { return false }
            people += 1
            index = next
        }
        return people >= 3
    }

    private static let commonSurnames = Set(
        "王李张張刘劉陈陳杨楊黄黃赵趙周吴吳徐孙孫马馬朱郑鄭胡郭何高林罗羅梁宋谢謝唐许許韩韓邓鄧曹彭曾萧蕭肖田董袁潘于蒋蔣蔡余杜叶葉程苏蘇魏吕呂丁任沈姚卢盧姜崔钟鍾谭譚陆陸汪范金石廖贾賈夏韦韋付方白邹鄒孟熊秦邱江尹薛闫閆段雷侯龙龍史陶黎贺賀顾顧毛郝龚龔邵万萬钱錢戴严嚴莫孔向汤湯"
    )

    private static func isWeekOrRoomFragment(_ t: String) -> Bool {
        isWeekOnlyName(t) || isRoomOnlyName(t) || t.isEmpty
    }

    private static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return 0 }
        let u = a.area + b.area - inter.area
        guard u > 0 else { return 0 }
        return inter.area / u
    }
}

private extension CGRect {
    var area: CGFloat { max(0, width) * max(0, height) }
}
