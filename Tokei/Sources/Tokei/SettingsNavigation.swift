import SwiftUI

enum SettingsCategory: String, Identifiable, CaseIterable {
    case general, cards, menu, privacy, data
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return L("通用")
        case .cards: return L("卡片")
        case .menu: return L("菜单栏")
        case .privacy: return L("隐私与额度")
        case .data: return L("数据与同步")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .cards: return "square.grid.2x2"
        case .menu: return "menubar.rectangle"
        case .privacy: return "lock.shield"
        case .data: return "arrow.triangle.2.circlepath"
        }
    }
}

struct SettingsNavigation: View {
    @Binding var selection: SettingsCategory
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 3) {
            ForEach(SettingsCategory.allCases) { category in
                let selected = selection == category
                Button {
                    selection = category
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: category.symbol)
                            .font(.system(size: Theme.fontSize(11), weight: .medium))
                            .accessibilityHidden(true)
                        Text(category.title)
                            .font(.system(size: Theme.fontSize(11.5), weight: .semibold))
                            .lineLimit(2).minimumScaleFactor(0.86)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(selected ? Theme.claude : Theme.tSecondary)
                    .frame(minWidth: 52, maxWidth: .infinity, minHeight: 34)
                    .background {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Theme.claude.opacity(selected ? 0.14 : 0))
                            .overlay {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(Theme.claude.opacity(selected ? 0.18 : 0), lineWidth: 0.8)
                            }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings-category-" + category.id)
                .accessibilityLabel(category.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.black.opacity(0.16)))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selection)
    }
}

struct CardPreference: Identifiable {
    let id: String
    let name: String
    let tint: Color
    let isOn: Binding<Bool>

    init(_ id: String, _ name: String, _ tint: Color, _ isOn: Binding<Bool>) {
        self.id = id
        self.name = name
        self.tint = tint
        self.isOn = isOn
    }

    func matches(_ query: String) -> Bool {
        query.isEmpty || name.localizedCaseInsensitiveContains(query) || id.localizedCaseInsensitiveContains(query)
    }
}

struct CardPreferenceSearch: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.tTertiary)
                .accessibilityHidden(true)
            TextField(L("搜索工具"), text: $text)
                .textFieldStyle(.plain)
                .accessibilityLabel(L("搜索工具"))
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.tSecondary)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("清除搜索"))
            }
        }
        .font(.system(size: Theme.fontSize(11.5)))
        .frame(minHeight: 32)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.16)))
    }
}
