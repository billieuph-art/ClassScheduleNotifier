import SwiftUI

/// An empty selection can mean every week, but incomplete input must never
/// be presented as a valid rule in the list or either editor.
struct WeekSelectionSummary: View {
    let text: String
    let invalid: Bool

    var body: some View {
        Text(invalid ? L.t("请检查周次") : text)
            .foregroundStyle(invalid ? Color.red : Color.secondary)
    }
}

/// Both the confirmation list and the saved-course editor edit the exact
/// occurrence set. A separate bound preserves the last unselected week.
struct WeekSelectionEditor: View {
    @Binding var weeks: [Int]
    @Binding var bounds: ClosedRange<Int>?
    @Binding var invalidInput: String?
    var onEdit: () -> Void = {}
    @State private var typed: String?
    @Environment(\.accessibilityReduceMotion) private var reduce

    private var range: ClosedRange<Int> { WeeksParser.selectionRange(weeks, printed: bounds) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            WeekSelectionSummary(text: WeeksParser.display(weeks, range: bounds), invalid: invalidInput != nil)
                .font(.subheadline.weight(.medium))
                .accessibilityIdentifier("selectedWeeks")
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 10) {
                    parityButton(odd: true)
                    parityButton(odd: false)
                }
            }
            TextField(L.t("周次（如 13 或 1,3,5，留空为每周）"), text: Binding(
                get: { invalidInput ?? typed ?? weeks.map(String.init).joined(separator: ",") },
                set: { update($0) }
            ), axis: .vertical)
            .lineLimit(1...4)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .accessibilityIdentifier("customWeeks")
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 12))
            if invalidInput != nil {
                Text(L.t("请填写 1 到 30 之间的周次，例如 1-8 或 1,3,5。"))
                    .font(.footnote).foregroundStyle(.red)
            } else {
                Text(L.t("周次留空表示每周都上。"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onChange(of: weeks) { _, value in
            if let typed, International.weekSelection(typed)?.weeks != value { self.typed = nil }
        }
    }

    private func parityButton(odd: Bool) -> some View {
        let choices = WeeksParser.alternating(odd: odd, in: range)
        let active = invalidInput == nil && bounds != nil && !choices.isEmpty && weeks == choices
        return Button {
            ClassioTouch.selection()
            let selection = range
            onEdit()
            withAnimation(reduce ? nil : .snappy(duration: 0.24)) {
                invalidInput = nil
                typed = nil
                bounds = selection
                weeks = active ? Array(selection) : choices
            }
        } label: {
            HStack(spacing: 5) {
                if active { Image(systemName: "checkmark").font(.caption.bold()) }
                Text(L.t(odd ? "单周" : "双周"))
            }
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(active ? Color.white : Color.accentColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: 44)
            .glassEffect(active ? .regular.tint(.accentColor).interactive() : .regular.interactive(), in: .capsule)
            .contentShape(Capsule())
        }
        .buttonStyle(CardPress())
        // Never replace an unfinished or out-of-range entry with the default semester.
        .disabled(invalidInput != nil || choices.isEmpty)
        .accessibilityIdentifier(odd ? "oddWeeks" : "evenWeeks")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func update(_ input: String) {
        onEdit()
        guard let result = International.weekSelection(input) else {
            typed = nil
            invalidInput = input
            return
        }
        typed = input
        invalidInput = nil
        bounds = result.range
        weeks = result.weeks
    }
}

struct PeriodAdjustment: View {
    let title: String
    let identifier: String
    let value: Int
    let limits: ClosedRange<Int>
    let change: (Int) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(title).monospacedDigit()
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                adjust(-1)
                Divider().frame(height: 24)
                adjust(1)
            }
            .glassEffect(.regular, in: .capsule)
        }
        .frame(minHeight: 48)
    }

    private func adjust(_ delta: Int) -> some View {
        let enabled = limits.contains(value + delta)
        return Button {
            ClassioTouch.selection()
            change(value + delta)
        } label: {
            Image(systemName: delta > 0 ? "plus" : "minus")
                .font(.body.weight(.medium))
                .frame(width: 50, height: 46)
                .contentShape(.rect)
        }
        .buttonStyle(CardPress())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.32)
        .accessibilityLabel(title + " " + L.t(delta > 0 ? "增加一节" : "减少一节"))
        .accessibilityIdentifier(identifier + (delta > 0 ? "More" : "Less"))
    }
}
