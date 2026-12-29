import SwiftUI

/// Kept in the app so the policy remains accessible offline.
struct ClassioPrivacyView: View {
    private let sections: [(String, String)] = [
        (L.t("你选择导入的内容"), L.t("你可以选择课表截图、文件或粘贴文字。Classio 在本机识别课程名、教师、教室、星期、节次和周次，供你核对后保存。单独导入截图通过系统选择器完成，无需授权读取整个相册。你也可以手动添加课程。")),
        (L.t("课程与提醒"), L.t("课表、偏好和资料索引保存在设备上。为显示下一节课，主应用向自己的小组件提供课表快照和界面语言偏好。若开启通知或实时活动，课程名称、时间和教室等信息可能出现在锁屏上。你可以在系统设置中调整通知预览，关闭通知或实时活动。")),
        (L.t("复习资料与照片权限"), L.t("点选照片归类功能时，Classio 会请求读写照片的权限。它会按上课时段和容差查找你授权的照片，读取拍摄时间和图像，用于识别板书、课件等学习资料，并尝试创建相簿。允许访问部分照片时，归类范围受限。拒绝授权不影响查看课表或手动添加课程。")),
        (L.t("自动归类与文件副本"), L.t("获得照片授权后，默认开启的自动归类功能可在打开应用或系统允许后台刷新时处理近期照片。开启“同时保存到‘文件’App”后，应用还会保存图片副本和复习笔记。你可以在 Classio 的“设置”中关闭这两项功能，也可以在 iPhone 设置中更改照片权限。")),
        (L.t("本机处理和系统服务"), L.t("Classio 使用系统文字识别和本地规则。在支持的设备上，你可以选择用 Apple 智能的设备端模型辅助识别和整理。Classio 不把课表或照片上传给开发者，不包含广告或第三方跟踪 SDK，也不出售个人信息。系统可能从 iCloud 下载照片，或按你的系统设置同步照片和备份数据。这些服务由 Apple 提供。")),
        (L.t("保留和删除"), L.t("在“课表”中编辑或删除单门课程，或在“设置”中使用“清空全部课程”清除课表和关联资料索引。此操作不会删除系统照片、相簿或导出的文件。请在“照片”和“文件”中单独管理这些内容。删除应用会移除设备上的应用本地数据，系统备份需通过相应的系统设置管理。")),
        (L.t("联系与反馈"), L.t("你可以通过 billieuph@gmail.com 询问隐私问题、申请删除你主动提交的反馈或获取帮助。联系时我们会收到你提供的邮箱和邮件内容，仅用于处理反馈，在问题解决且无需继续保留时删除。请不要发送密码、验证码、学号或未遮挡的私人课表。")),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Classio \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") · 2026-12-20")
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(sections.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(sections[index].0).font(.headline).accessibilityAddTraits(.isHeader)
                        Text(sections[index].1).lineSpacing(4)
                    }
                    .glassStage(min(index, 3))
                }
                Link(L.t("联系技术支持"), destination: URL(string: "mailto:billieuph@gmail.com")!)
                    .buttonStyle(.glass)
            }
            .glassEntrance()
            .textSelection(.enabled)
            .padding()
        }
        .background(GlassBackground())
        .navigationTitle(L.t("隐私政策"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
