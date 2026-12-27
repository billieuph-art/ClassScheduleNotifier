import SwiftUI

struct RootView: View {
    @State private var selection = 0
    @Environment(\.locale) private var locale
    @AppStorage("hasOnboarded", store: SharedSettings.defaults) private var hasOnboarded = false

    var body: some View {
        TabView(selection:$selection.tactile()) {
            Tab(L.t("今天"), systemImage: "sun.max", value: 0) { TodayView() }
            Tab(L.t("课表"), systemImage: "calendar", value: 1) { WeekView() }
            Tab(L.t("复习资料"), systemImage: "photo.stack", value: 2) { MaterialsView() }
            Tab(L.t("设置"), systemImage: "gearshape", value: 3) { SettingsView() }
        }
        .id(locale.identifier)
        .tabBarMinimizeBehavior(.onScrollDown)
        .sheet(isPresented: Binding(get: { !hasOnboarded }, set: { if !$0 { hasOnboarded = true } })) {
            OnboardingView { hasOnboarded = true }
                .interactiveDismissDisabled()
        }
    }
}

struct OnboardingView: View {
    var onFinish: () -> Void
    @State private var working = false
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        ZStack {
            GlassBackground()
            ScrollView {
            VStack(spacing: 24) {
                Spacer()
                Image(systemName: "calendar.badge.clock")
                    .font(.system(size: 64))
                    .padding(28)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .scaleEffect(appeared || reduce ? 1 : 0.86)
                    .animation(.spring(duration: 0.52, bounce: 0.18), value: appeared)
                Text("Classio").font(.largeTitle.bold())
                GlassEffectContainer(spacing: 12) {
                    VStack(alignment: .leading, spacing: 12) {
                        feature(0, "doc.viewfinder", L.t("截图或 PDF 一键导入课表"), L.t("在本机识别课程、教室与节次"))
                        feature(1, "bell.badge", L.t("上课前 20 分钟提醒"), L.t("实时活动在锁屏与灵动岛倒计时"))
                        feature(2, "photo.stack", L.t("上课照片自动归档"), L.t("授权后按专业与课程整理复习资料"))
                        feature(3, "iphone.gen3", L.t("锁屏实时活动"), L.t("上课倒计时显示在灵动岛"))
                    }
                }
                Spacer()
                Button {
                    ClassioTouch.action()
                    working = true
                    Task {
                        await NotificationScheduler.shared.requestAuthorization()
                        working = false
                        onFinish()
                    }
                } label: {
                    Text(working ? L.t("请稍候…") : L.t("开始使用")).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .disabled(working)
            }
            .padding(24)
            }
        }
        .onAppear { appeared = true }
    }

    private func feature(_ index: Int, _ symbol: String, _ title: String, _ subtitle: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title2).frame(width: 36)
            VStack(alignment: .leading) {
                Text(title).font(.headline)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .opacity(appeared ? 1 : 0)
        .offset(y: appeared || reduce ? 0 : 16)
        .animation(reduce ? .easeOut(duration: 0.14) : .smooth(duration: 0.38).delay(Double(index) * 0.055), value: appeared)
    }
}
