# Classio

Classio 是面向 iPhone 的课程表、课程提醒与复习资料管理应用。本仓库名为 ClassScheduleNotifier，当前开发工程位于 `GlassSchedule/`。

## 当前版本

- 版本：2.1（Build 41），以 [`GlassSchedule/project.yml`](GlassSchedule/project.yml) 为准。
- 最低系统：iOS 26.0；开发环境：Xcode 26、XcodeGen，Swift 5 语言模式。
- 构建目标：`GlassSchedule`（主应用）与 `GlassScheduleWidgets`（WidgetKit / Live Activities 扩展）。不包含独立 watchOS 应用。

## 当前功能

以下功能由当前工程文档记录，实际效果仍需按设备和输入样本验证：

- 多语课表截图 OCR、文字及 ICS 导入，支持人工确认和编辑。
- 课程节次、时间、周次及单双周处理；支持手动调整。
- 课前本地通知、周课表、小组件与实时活动（锁屏及兼容设备的灵动岛）。
- 按课程归类复习照片、文字识别及原文摘录；八种界面语言。

识别结果可能受图片质量、版式和系统能力影响。保存前请核对课程、教师、教室、时间和周次。独立 Apple Watch 应用仅为未来可选方向，尚未实现为当前构建目标，也没有承诺交付日期。

## 安装

从 [GitHub Releases](https://github.com/billieuph-art/ClassScheduleNotifier/releases) 选择所需版本并核对资产及构建号。以下为工程文档记录的侧载包名称，并非对当前发行资产的可用性确认：

- `GlassSchedule-sideload-lite.ipa`：仅主应用。
- `GlassSchedule-sideload.ipa`：主应用及小组件、实时活动扩展；需为两个目标正确签名并配置同一 App Group。

两个 IPA 均需自行重签。签名及安装限制详见[工程文档](GlassSchedule/README.md)。

## 开发与发布

```sh
cd GlassSchedule
xcodegen generate
open GlassSchedule.xcodeproj
```

选择 GlassSchedule 方案。签名、测试、版本递增、发行及历史更新记录统一维护在 [GlassSchedule/README.md](GlassSchedule/README.md)。正式发行才递增次版本号及构建号；按当前规则下一版本为 2.2（Build 42），并非已发布版本。
