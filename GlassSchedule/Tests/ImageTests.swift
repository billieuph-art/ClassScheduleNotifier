import AppKit

@main struct ImageTests {
    static func main() async throws {
        var failures = 0
        // Each pair transposes the axes. Check all fields, not just the draft count.
        for style in 0..<8 {
            let across = style % 2 == 0
            let w = across ? 238 : 350, h = across ? 288 : 207
            let width = 184 + w * 7, height = 100 + h * 7
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            func draw(_ text: String, _ x: Int, _ y: Int) {
                let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 30), .foregroundColor: NSColor.black]
                let size = text.size(withAttributes: attrs)
                text.draw(at: NSPoint(x: CGFloat(x) - size.width/2, y: CGFloat(height-y) - size.height/2), withAttributes: attrs)
            }
            var expected = Set<String>()
            let names = ["建筑工程|计量与计价","大学英语","高等数学","工程项目|管理","建筑材料","建设工程|造价管理","工程力学"]
            let teachers = ["王芳","李明","刘洋","张伟","李华","陈明","王强"]
            let slots = PeriodTable.defaultSlots
            for i in 0..<7 {
                let day = (style < 2 ? "周" : "星期") + String(Array("一二三四五六日")[i])
                let period = "第\(2*i+1)-\(2*i+2)节"
                draw(across ? day : period, 174+w*i+w/2, 46)
                draw(across ? period : day, 84, 90+h*i+h/2)
                for j in 0..<7 {
                    let d = across ? j : i, p = across ? i : j
                    let title = names[(d+p+style)%7].components(separatedBy: "|")
                    let teacher = teachers[(2*d+p)%7]
                    let room = "A\((d+1)*100+p+1)"
                    var lines = title + ["教师："+teacher, (style < 2 ? "" : "教室：")+room]
                    if style == 4 || style == 5 {
                        lines = title + ["@ " + room, "教师：" + teacher]
                    } else if style >= 6 {
                        lines = title + [teacher + "老师", room]
                    }
                    let x = 174+w*j, y = 90+h*i
                    NSColor(calibratedWhite: (i+j)%2 == 0 ? 0.94 : 0.98, alpha: 1).setFill()
                    NSRect(x: x+3, y: height-y-h+3, width: w-6, height: h-6).fill()
                    for (k,line) in lines.enumerated() { draw(line,x+w/2,y+h/2+(2*k-lines.count+1)*23) }
                    expected.insert("\(d+1) \(2*p+1)-\(2*p+2) \(slots[2*p].startMinutes)-\(slots[2*p+1].endMinutes) \(title.joined()) \(teacher) \(room)")
                }
            }
            NSGraphicsContext.current = nil
            let png = bitmap.representation(using: .png, properties: [:])!
            if let dir = ProcessInfo.processInfo.environment["GRID_IMAGES"] {
                try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("grid-\(style).png"))
            }
            let document = try await TextExtractor.extract(cgImage: NSBitmapImageRep(data: png)!.cgImage!)
            let result = await ScheduleImporter.parse(document)
            let actual = result.drafts.map { "\($0.weekday) \($0.startPeriod)-\($0.endPeriod) \($0.startMinutes)-\($0.endMinutes) \($0.name) \($0.teacher) \($0.classroom)" }
            let missing = expected.subtracting(actual)
            print("style \(style): \(expected.count-missing.count)/49, returned \(actual.count)")
            if !missing.isEmpty || actual.count != expected.count {
                failures += 1
                print("missing", missing.sorted().prefix(5), "extra", Set(actual).subtracting(expected).sorted().prefix(5))
                print(TextExtractor.layoutDescription(document.items))
            }
            fflush(stdout)
        }
        if !(try await weeklyCards()) { failures += 1 }
        if failures > 0 { exit(1) }
    }

    // Seven paired classes on every day exceed the historical 48-card limit.
    static func weeklyCards() async throws -> Bool {
        let width = 1320, height = 2450
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        func draw(_ value: String, _ x: Int, _ y: Int, white: Bool = false) {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 36, weight: .medium),
                .foregroundColor: white ? NSColor.white : NSColor.black]
            let size = value.size(withAttributes: attrs)
            value.draw(at: NSPoint(x: CGFloat(x)-size.width/2, y: CGFloat(height-y)-size.height/2), withAttributes: attrs)
        }
        NSColor.systemBlue.setFill()
        NSRect(x: 0, y: height-118, width: width, height: 118).fill()
        draw("第9周 (本周)", 208, 64, white: true)
        let names = ["工程项|目管理", "工程经|济学", "大学英|语", "建筑材|料", "高等数|学", "工程力|学", "大学物|理"]
        var expected = Set<String>()
        for p in 0..<14 { draw(String(p+1), 54, 230+p*155+77) }
        for (d, label) in ["周一","周二","今天","周四","周五","周六","周日"].enumerated() {
            let x = 112 + d * 170
            draw(label, x+85, 169)
            for i in 0..<7 {
                let y = 230 + i * 310
                let lines = names[(d+i)%7].components(separatedBy: "|")
                let room = String((d+1)*1000+201+i)
                let fill = NSColor(calibratedHue: CGFloat((d+i)%7)/7, saturation: 0.52, brightness: 0.87, alpha: 1)
                fill.setFill()
                NSRect(x: x+5, y: height-y-302, width: 160, height: 294).fill()
                draw(lines[0], x+85, y+85, white: true)
                draw(lines[1], x+85, y+155, white: true)
                draw("@"+room, x+85, y+225, white: true)
                expected.insert("\(d+1)/\(2*i+1)-\(2*i+2) \(lines.joined())@\(room)")
            }
        }
        NSGraphicsContext.current = nil
        let png = bitmap.representation(using: .png, properties: [:])!
        if let dir = ProcessInfo.processInfo.environment["GRID_IMAGES"] {
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("weekly.png"))
        }
        let document = try await TextExtractor.extract(cgImage: NSBitmapImageRep(data: png)!.cgImage!)
        let result = await ScheduleImporter.parse(document)
        let drafts = result.previewDrafts
        let actual = drafts.map { "\($0.weekday)/\($0.startPeriod)-\($0.endPeriod) \($0.name)@\($0.classroom)" }
        let missing = expected.subtracting(actual)
        print("weekly cards: \(49-missing.count)/49, detected \(result.printedCardCount), returned \(actual.count)")
        guard result.printedCardCount == 49, actual.count == 49, missing.isEmpty,
              !result.hasUnlabeledGridCells, result.initialWeekScope == .screenshotWeek,
              drafts.allSatisfy({ draft in
                  draft.isIncluded && draft.canCommit && draft.weeks == [9] && draft.teacher.isEmpty &&
                  draft.startMinutes == PeriodTable.slot(draft.startPeriod, in: PeriodTable.defaultSlots)?.startMinutes &&
                  draft.endMinutes == PeriodTable.slot(draft.endPeriod, in: PeriodTable.defaultSlots)?.endMinutes
              }) else {
            print("missing", missing.sorted().prefix(12), "extra", Set(actual).subtracting(expected).sorted().prefix(12))
            for card in document.printedCards { print("card", card.rect, card.lines) }
            return false
        }
        return true
    }
}
