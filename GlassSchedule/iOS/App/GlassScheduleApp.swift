import SwiftUI
import SwiftData

@main
struct GlassScheduleApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage(L.key) private var language = ""
    @Environment(\.scenePhase) private var scenePhase

    init() {
        SharedSettings.registerDefaults()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(\.locale, Locale(identifier:L.resolve(language)))
                .onChange(of:language,initial:true) { old, new in
                    UserDefaults(suiteName:AppGroup.id)?.set(new,forKey:L.key)
                    if old != new {
                        NotificationScheduler.shared.configure()
                        Task { await AppCoordinator.shared.refreshAll(classifyPhotos:false) }
                    }
                }
                .environmentObject(PhotoClassifier.shared)
        }
        .modelContainer(DataStore.shared.container)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task { await AppCoordinator.shared.refreshAll(classifyPhotos: SharedSettings.autoClassifyPhotos) }
            case .background:
                BackgroundScheduler.scheduleAll()
            default:
                break
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        SharedSettings.registerDefaults()
        NotificationScheduler.shared.configure()
        BackgroundScheduler.register()
        WatchSyncService.shared.activate()
        return true
    }
}

/// 每次课表或设置变化后统一刷新：提醒、实时活动、小组件、手表、照片归类。
@MainActor
final class AppCoordinator {
    static let shared = AppCoordinator()
    private let updates = ScheduleUpdateQueue()

    func refreshAll(classifyPhotos: Bool = false) async {
        let courses = DataStore.shared.snapshots()
        let payload = SchedulePayload(courses: courses,
                                      semesterStart: SharedSettings.semesterStart,
                                      slots: SharedSettings.periodSlots)
        SharedSettings.payload = payload
        WidgetRefresher.reload()
        WatchSyncService.shared.push(payload)
        let update = updates.replace {
            await NotificationScheduler.shared.reschedule(courses: courses)
            guard !Task.isCancelled else { return }
            await LiveActivityManager.shared.reconcile(courses: courses)
            if !Task.isCancelled && SharedSettings.autoLiveActivity {
                _ = await LiveActivityManager.shared.startIfUpcoming(courses: courses)
            }
        }
        await update.value
        if classifyPhotos {
            await PhotoClassifier.shared.classifyRecent(days: 14, requestAccessIfNeeded: false)
        }
    }
}
