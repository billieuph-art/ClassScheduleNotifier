import SwiftUI

// Use the system's interruptible zoom for both navigation and presentation.
// Each screen owns its namespace. The target keeps the originating control's ID.
extension View {
    @ViewBuilder
    func motionSource<ID: Hashable>(_ id: ID, in space: Namespace.ID, radius: CGFloat = 20) -> some View {
        matchedTransitionSource(id: id, in: space) { source in
            source.clipShape(.rect(cornerRadius: radius))
        }
    }

    func motionDestination<ID: Hashable>(_ id: ID, in space: Namespace.ID) -> some View {
        modifier(MotionDestination(id: id, space: space))
    }
}

private struct MotionDestination<ID: Hashable>: ViewModifier {
    let id: ID
    let space: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduce

    @ViewBuilder func body(content: Content) -> some View {
        if reduce {
            content
        } else {
            content.navigationTransition(.zoom(sourceID: id, in: space))
        }
    }
}

struct CardPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduce

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduce ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(reduce ? .linear(duration: 0.1) : .snappy(duration: 0.24, extraBounce: 0.03),
                       value: configuration.isPressed)
    }
}

enum BackgroundTheme: String, CaseIterable, Identifiable {
    case aurora, lagoon, apricot, mint, iris, stone, custom
    var id: String { rawValue }
    static let key = "classioBackground"
    static let tintKey = "classioCustomHue"
    var title: String {
        switch self {
        case .aurora: L.t("极光")
        case .lagoon: L.t("海湾")
        case .apricot: L.t("杏霞")
        case .mint: L.t("薄荷")
        case .iris: L.t("鸢尾")
        case .stone: L.t("月岩")
        case .custom: L.t("自选颜色")
        }
    }

    func palette(dark: Bool, tint: String) -> [Color] {
        let stops: [String]
        switch self {
        case .aurora:
            stops = dark ? ["0B1A3A","24124A","3A0F2E","0D3B3A","111522","3A2A0D","0E2148","26164A","08333F"]
                         : ["C9E4FF","E3D7FF","FFE0EC","B8F1E0","F4F7FF","FFE9C7","D6E8FF","EAD9FF","CFF5FF"]
        case .lagoon:
            stops = dark ? ["053F52","0A2350","141C37","042E44","07142A","153858","101834","10365B","065054"]
                         : ["9EEDE7","B4D9FF","DADFFF","C6F0F9","EEF8FF","C9E9FF","D6E6FF","95DBFA","ADF8EC"]
        case .apricot:
            stops = dark ? ["452428","442039","321832","392015","211419","45202F","552718","341718","241125"]
                         : ["FFE2AC","FFC9B6","FFD4E1","FFF0D4","FFFAF4","FFDAD2","FFCA9E","FFE5BC","FFD3D6"]
        case .mint:
            stops = dark ? ["133D38","182D22","303B1D","0E302F","0B1E1B","172C1D","23391E","0F3028","06453D"]
                         : ["9FE1CB","D7F1CC","EAF5BE","C7F4E2","F3FBEF","E7F3CB","CCEFBC","BBF0D7","97DDC9"]
        case .iris:
            stops = dark ? ["332159","381C4D","421738","271B49","1C132D","261545","252058","361D45","492454"]
                         : ["BBB4FF","EAC7FF","FAD2E8","DEE1FF","F9F3FF","E5CCFF","BEC4FF","D6C5FF","F9CDEC"]
        case .stone:
            stops = dark ? ["242831","171920","30323B","171A1E","101113","22262B","252931","12171F","27282D"]
                         : ["D5D9DF","ECEEF4","DBE0E9","EBECEF","FAFAFC","EFF0F3","CBD2DA","E0E7EB","DADCE4"]
        case .custom:
            let chosen = Color(hex: tint)
            let base = Color(hex: dark ? "090C13" : "FFFFFF")
            return [0.48,0.27,0.40,0.30,0.08,0.22,0.16,0.38,0.54].map {
                base.mix(with: chosen, by: $0 * (dark ? 0.48 : 0.83))
            }
        }
        return stops.map(Color.init(hex:))
    }
}

struct GlassBackground: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.scenePhase) private var phase
    @AppStorage(BackgroundTheme.key) private var theme = BackgroundTheme.aurora
    @AppStorage(BackgroundTheme.tintKey) private var tint = "7295ED"
    @State private var visible = false

    var body: some View {
        let colors = theme.palette(dark: scheme == .dark, tint: tint)
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduce || phase != .active || !visible)) { context in
            let t = reduce ? 0 : Float(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60) / 60 * 2 * .pi)
            MeshGradient(width: 3, height: 3, points: [
                SIMD2<Float>(0,0), SIMD2(0.5,0), SIMD2(1,0),
                SIMD2(0,0.5), SIMD2(0.5 + 0.15 * sin(t),0.5 + 0.15 * cos(t)), SIMD2(1,0.5),
                SIMD2(0,1), SIMD2(0.5,1), SIMD2(1,1)
            ], colors: colors)
        }
        .id(theme)
        .transition(.opacity)
        .animation(.easeInOut(duration: reduce ? 0.16 : 0.42), value: theme)
        .ignoresSafeArea()
        // Draw the correct palette immediately. Don't start another per-frame
        // mesh timeline while UIKit is bringing this surface onto the screen.
        .task(id: reduce) {
            visible = false
            guard !reduce else { return }
            try? await Task.sleep(for: .milliseconds(520))
            guard !Task.isCancelled else { return }
            visible = true
        }
        .onDisappear { visible = false }
    }
}

/// Low-cost reading surface for form rows. The enclosing list keeps its
/// section corners; glass belongs to the controls floating above the text.
struct FormSurface: View {
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Color(uiColor: .secondarySystemGroupedBackground)
            .opacity(solid || contrast == .increased ? 1 : 0.72)
    }
}

struct CourseCard: View {
    let occurrence: ClassOccurrence
    var highlighted = false

    var body: some View {
        let course = occurrence.course
        HStack(spacing: 12) {
            VStack(spacing: 2) {
                Text(TimeFormat.string(course.startMinutes)).font(.headline.monospacedDigit())
                Text(TimeFormat.string(course.endMinutes)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(minWidth: 48, idealWidth: 56, maxWidth: 64)

            Capsule().fill(Color(hex: course.colorHex)).frame(width: 4)

            VStack(alignment: .leading, spacing: 4) {
                Text(course.name).font(.headline).lineLimit(2).minimumScaleFactor(0.75)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        metaLabels(course)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        metaLabels(course)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(.titleAndIcon)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if occurrence.isOngoing() {
                Text(L.t("上课中")).font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                    .glassEffect(.regular.tint(.green.opacity(0.5)), in: .capsule)
            }
        }
        .padding(14)
        .glassEffect(highlighted ? .regular.tint(Color(hex: course.colorHex).opacity(0.35)).interactive() : .regular.interactive(),
                     in: .rect(cornerRadius: 22))
    }

    @ViewBuilder
    private func metaLabels(_ course: CourseSnapshot) -> some View {
        Label(course.classroom.isEmpty ? L.t("未设置教室") : course.classroom, systemImage: "mappin.and.ellipse")
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        Label(course.periodText, systemImage: "number")
            .lineLimit(1)
    }
}

struct SectionHeader: View {
    let title: String
    var body: some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }
}
