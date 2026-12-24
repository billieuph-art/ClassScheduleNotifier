# Classio 2.0 · Build 40

适用于 iOS 26 或更高版本的 iPhone。可在 [GitHub 正式发行页](https://github.com/billieuph-art/ClassScheduleNotifier/releases/tag/classio-2.0-40) 下载。两个 IPA 均需自行重签，任选一个即可。

- **GlassSchedule-sideload-lite.ipa** 只含主程序，适合无法为扩展签名的用户。
- **GlassSchedule-sideload.ipa** 还含小组件和实时活动扩展。签名时请保留扩展并为两个目标正确配置同一 App Group。共享数据依赖签名权限。

## Build 40 外观与动效

- 点击课表右上角的加号，添加页从加号展开至全屏。点击课程卡片打开编辑页，关闭时收回到对应位置。
- 切换周次时，课表按翻页方向滑动。优化了今天、明天、课表导入、复习资料和设置页面的过渡。开启系统“减弱动态效果”后，动画会简化。
- 在“设置 → 背景配色”中选择六种预设或自选颜色。背景随系统切换明暗，保留原有课程颜色。
- 浅色和深色图标统一使用日历与时钟图案。要让图标跟随系统，请长按主屏幕空白处，选择“编辑 → 自定义 → 深色 → 自动”。

## Build 39 课表识别更新

- 改进土耳其语与英语双语清单的识别，分别提取课程代码、课名、教师、星期、时间和地点。
- 根据中文节次区分课程和午餐等活动，改进繁中与英文混排的课名识别。
- 用同页文字核对日英课名的等级数字，减少西班牙语和意大利语课名末尾多读字母的情况。
- 支持意大利语星期表头和分行显示的起止时间。应用界面仍支持八种语言。

## Build 38 课表导入修复

- 改进星期列与时钟轴的配对，识别双语标题、底部教师对照表和有底色的跨天课格。
- 西语分组或分段格缺少明确安排时，提示人工核对。缺少教室和教师的课程仍需手动勾选。
- 修复部分韩语短课名出现在预览中，勾选后却未保存的问题。
- 可在 Tests/run_school_ios.sh 中查看模拟器测试方法。测试读取 PNG 文件，在临时内存数据库核对导入，不能代替真机验证。

## Build 37 的更新

- 界面可跟随系统，也可在设置中手动选择简体中文、繁體中文、English、日本語、한국어、Français、Español 或 Türkçe。识别课表时可同时处理多种语言。
- 支持更多带网格的课表，改进中文数字节次、跨行双语标题、法语教师图例、西语小数逗号时间和合并时段课程。多班课表建议先截出目标班级，保留完整星期和时间轴。
- 保存前请核对节次、上课时间、周次、教师和教室。缺少教师和教室的课程默认不勾选。只有节次时，请检查学校的作息设置。
- 相册复习资料支持多语文字识别和原文摘录。具体结果受图片质量、系统识别能力和版式影响。

## 从源代码构建

使用 Xcode 26，在当前目录运行 `xcodegen generate`，打开生成的 GlassSchedule.xcodeproj，选择 GlassSchedule 方案。两个目标的版本由 project.yml 统一管理。

## 签名前检查

1. 在 Xcode 的 Apple Accounts 中添加获授权的发行团队。在 Signing & Capabilities 中为主应用和扩展选同一个团队，使用自动签名。
2. 确认团队可注册主应用 com.billieuphart.glassschedule 和扩展 com.billieuphart.glassschedule.widgets。为两者配置 App Groups，指向 group.com.billieuphart.glassschedule。
3. 若标识不可用，请在 project.yml、Signing 下的两个 entitlements 文件、Shared/Core/SharedSettings.swift、Shared/Core/Language.swift 和 iOS/Services/BackgroundScheduler.swift 中同步替换相关标识。检查新的标识与 App Store Connect 记录一致。变更项目配置后重新生成工程。
4. 检查账号协议、证书和描述文件。选择通用 iOS 设备，使用 Product → Archive，完成后验证签名归档，再通过 Distribute App → App Store Connect 上传。
5. 在实际设备上测试小组件能否读取主应用的课表，特别检查拒绝照片权限、部分授权、锁屏提醒、后台刷新和实时活动。当前无签名归档只能验证构建和包结构。

## 相对 Build 32 的其他变化

- 保留 2.0 版本，新增八种界面语言、多语 OCR 和原文摘录，构建号增至 38。现有的完整版小组件和实时活动扩展继续随包构建。本项目不包含独立的 Watch 应用。
- 移除侧载专用设置、文案和无服务端使用的远程通知注册。课前提醒使用本地通知。
- 为主应用和扩展声明共同的 App Group。通过共享偏好传递课表快照和语言选择。数据库、照片资料索引和普通偏好留在主应用。
- “设置”可离线查看隐私政策并联系支持。首次启动时不再请求整库照片权限，使用归类功能时请求访问。后台任务尊重自动归类开关。
- iOS/Views/ClassioPrivacyView.swift 内含八种语言的隐私说明，支持网站目前使用简体中文。公开网页前请复核实际运营流程，变更后同步应用文案。不要将审核专用的姓名或电话写入公开页面。

## Build 36 的公开学校课表修复

- 从图像中的横线、竖线、星期和钟点匹配课程。补读跨格文字和反复出现但识别不一致的姓名，保留中英与日英组合。加入按周次拆分同格课程的处理。
- 对分组、半节课和不确定的课格保留复核提示。原图缺教师或教室时仍沿用预览页的确认规则。只有节次时应用会使用已设置的作息，导入前请先核对所在学校的时间。
- 修复针对单张图片输入。没有更换 PDF 文本解析或复习资料归纳引擎。多班课表请先截出目标班级并保留完整星期和时段轴。

## Build 35 的课表修复

- 从图片中的文字与布局选择补读语言，保留混排课表的原文。必要时分开核对标签和教师姓名，对日语短课名、法语末尾误字及土耳其语变音符号做局部复读。
- 依据同一页重复的行结构区分无标签日程中的课程、教师与地点。保留短课名和周次区间。
- 在 Build 35 包的合成样本上运行下方命令，比较 56 张图片的导入预览。测试仅使用本机 Vision 与规则解析。每张图用原测试指定的界面语言跑 OCR，再切换八种语言分别解析同一份识别结果。测试程序只把图像交给识别逻辑，参考字段用于对照。

~~~sh
CLASSIO_ALL_UI=1 bash Tests/run_replay.sh ../复测样本 ../本次结果
~~~

运行前请确认当前目录是 GlassSchedule，复测样本目录需自行提供同名的 PNG 与参考 JSON。默认处理全部图片，也可以在命令末尾追加一个或多个不带扩展名的样本名。输出目录请与输入目录分开。

## 本地复测

在本目录运行以下命令。图像回归依赖 macOS 上的 Vision 和 Xcode，模拟器检查还需要 iOS 26 运行环境。

```sh
bash Tests/run_live_ocr_candidate_tests.sh
bash Tests/run_snapshot_tests.sh
bash Tests/run_image_tests.sh
bash Tests/run_international.sh
bash Tests/run_snapshot_tests.sh ios
```

[注册 App Group](https://developer.apple.com/help/account/identifiers/register-an-app-group/) · [上传构建](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)
