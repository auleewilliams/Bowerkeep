import SwiftUI

/// A pushed detail or full-screen task temporarily owns the bottom safe area.
struct LibraryTabsHidden: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let hidden = nextValue()
        value = value || hidden
    }
}

enum LibraryTab: String, CaseIterable {
    case scan, collection, decks, value

    var label: String { rawValue.capitalized }

    func colorScheme(tabsHidden: Bool) -> ColorScheme {
        // The summary replaces the dark camera and its tabs with light paper.
        self == .scan && !tabsHidden ? .dark : .light
    }

    var symbol: String {
        switch self {
        case .scan: "viewfinder"
        case .collection: "square.stack"
        case .decks: "rectangle.stack"
        case .value: "dollarsign.circle"
        }
    }
}

/// Removing Scan from the view hierarchy stops the preview and cancels capture.
/// The app owns the scan model, so changing tabs does not start another session.
struct LibraryTabs<Scan: View, Collection: View, Decks: View, Value: View>: View {
    @Binding var tab: LibraryTab
    @ViewBuilder let scan: () -> Scan
    @ViewBuilder let collection: () -> Collection
    @ViewBuilder let decks: () -> Decks
    @ViewBuilder let value: () -> Value
    @State private var hideTabs = false

    private var scanning: Bool { tab == .scan }

    var body: some View {
        // Give each navigation stack its own bounds so that its bottom
        // actions never share touch targets with the tabs.
        VStack(spacing: 0) {
            Group {
                switch tab {
                case .scan: scan()
                case .collection: collection()
                case .decks: decks()
                case .value: value()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onPreferenceChange(LibraryTabsHidden.self) { [visibility = $hideTabs] hidden in
                visibility.wrappedValue = hidden
            }
            if !hideTabs {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(LibraryTab.allCases, id: \.self) { section in
                        item(section)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .overlay(alignment: .top) {
                    (scanning ? Paper.cream.opacity(0.12) : Paper.rule).frame(height: 1)
                }
                .background(scanning ? Paper.night : Paper.raised)
            }
        }
        .preferredColorScheme(tab.colorScheme(tabsHidden: hideTabs))
    }

    private func item(_ section: LibraryTab) -> some View {
        let selected = section == tab
        let active = scanning ? Paper.brass : Paper.forest
        let inactive = scanning ? Paper.cream.opacity(0.68) : Paper.muted
        return Button { tab = section } label: {
            VStack(spacing: 5) {
                Image(systemName: section.symbol)
                    .font(.system(size: 20, weight: selected ? .semibold : .regular))
                    .frame(width: 24, height: 22)
                Text(section.label)
                    .font(.caption2.weight(.semibold))
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(selected ? active : inactive)
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(section.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("tab." + section.rawValue)
    }
}
