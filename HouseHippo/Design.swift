import SwiftUI
#if os(iOS)
import UIKit
#endif

// Shared field treatment: the label remains visible after typing, and focus is explicit.
struct HippoField: View {
    let label: String
    @Binding var text: String
    var prompt: String = "Enter a value"
    var autofocus = false
    var multiline = false
    @FocusState private var focused: Bool
    @Environment(\.hippoTheme) private var theme
    init(_ label: String, text: Binding<String>, prompt: String = "Enter a value", autofocus: Bool = false, multiline: Bool = false) {
        self.label = label; _text = text; self.prompt = prompt; self.autofocus = autofocus; self.multiline = multiline
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            TextField("", text: $text, prompt: Text(prompt), axis: multiline ? .vertical : .horizontal)
                .labelsHidden()
                .textFieldStyle(.plain).lineLimit(1...5)
                .padding(.horizontal, 11).padding(.vertical, 10)
                .frame(minHeight: 44)
                .background(.background, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(focused ? theme.controlAccent : Color.secondary.opacity(0.4), lineWidth: focused ? 2 : 1) }
                .focused($focused).accessibilityLabel(label)
                .onAppear { if autofocus { focused = true } }
        }.padding(.vertical, 2)
    }
}

struct HippoTextArea: View {
    let label: String
    @Binding var text: String
    var height: CGFloat = 110
    @FocusState private var focused: Bool
    @Environment(\.hippoTheme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .scrollContentBackground(.hidden)
                .padding(6).frame(minHeight: height, maxHeight: height)
                .background(.background, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(focused ? theme.controlAccent : Color.secondary.opacity(0.4), lineWidth: focused ? 2 : 1) }
                .focused($focused).accessibilityLabel(label)
        }.padding(.vertical, 2)
    }
}

struct HippoEmptyState: View {
    let title: String
    let icon: String
    let message: String
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint).frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12)
    }
}

/// A shared keyboard accessory for text fields, text editors, and number pads.
private struct HippoKeyboardDismissal: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                } label: {
                    Label("Done", systemImage: "keyboard.chevron.compact.down")
                }
                .accessibilityLabel("Dismiss keyboard")
            }
        }
        #else
        content
        #endif
    }
}

private struct HippoPageStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 44)
            #if os(iOS)
            .listSectionSpacing(12)
            .contentMargins(.top, 8, for: .scrollContent)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .hippoKeyboardDismissal()
            #endif
    }
}

private struct HippoFormStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.formStyle(.grouped)
            #if os(iOS)
            .listSectionSpacing(12)
            .contentMargins(.top, 8, for: .scrollContent)
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .hippoKeyboardDismissal()
            #endif
    }
}

extension View {
    func hippoKeyboardDismissal() -> some View { modifier(HippoKeyboardDismissal()) }
    @ViewBuilder func hippoPage(enabled: Bool = true) -> some View {
        if enabled { modifier(HippoPageStyle()) } else { self }
    }
    func hippoForm() -> some View { modifier(HippoFormStyle()) }
    @ViewBuilder func hippoInlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

// MARK: - Page layout shared with the dashboard
// These pieces reproduce the dashboard's look (tinted canvas, white rounded cards,
// section headers with count capsules, metric tiles, adaptive grids) so every page matches it.

enum HippoLayout {
    static let canvas = Color.primary.opacity(0.025)
    static let cornerRadius: CGFloat = 14
    static let cardMinimum: CGFloat = 260
}

// MARK: - Themes
// Each device keeps its own choice, like "Viewing as". Classic is the original look and stays the default.

enum HippoTheme: String, CaseIterable, Identifiable {
    case classic, soft, warm, forest, lavender
    var id: String { rawValue }
    static let storageKey = "househippo.theme"
    var name: String {
        switch self {
        case .classic: "Classic"
        case .soft: "Soft"
        case .warm: "Warm"
        case .forest: "Forest"
        case .lavender: "Lavender"
        }
    }
    /// The tint for buttons, icons and highlights. Classic keeps the system teal it has always used.
    var accent: Color {
        switch self {
        case .classic: .teal
        case .soft: Color(light: 0x3A8C93, dark: 0x6BB8BD)   // muted teal
        case .warm: Color(light: 0xAD5E55, dark: 0xD88A80)   // clay
        case .forest: Color(light: 0x3C8A5F, dark: 0x6DB58B) // green
        case .lavender: Color(light: 0x7652B0, dark: 0xA98BE0) // purple
        }
    }
    /// Focus outlines and Mac sidebar icons. Classic keeps the system accent it has always used (the Mac's
    /// own accent color, blue by default); other themes use their accent, which `.tint` alone can't reach there.
    var controlAccent: Color { self == .classic ? .accentColor : accent }
    /// Page and card surfaces; nil keeps the system colors Classic has always used. Text stays the system
    /// color: overriding it would also replace the tint on bordered and toolbar buttons.
    var palette: HippoPalette? {
        switch self {
        case .classic: nil
        case .soft: HippoPalette(canvas: Color(light: 0xEEF1F4, dark: 0x1C1F24),
                                 card: Color(light: 0xFAFBFC, dark: 0x272B32))
        case .warm: HippoPalette(canvas: Color(light: 0xF3EEE6, dark: 0x201D1A),
                                 card: Color(light: 0xFCFAF6, dark: 0x2C2824))
        case .forest: HippoPalette(canvas: Color(light: 0xEBF1EC, dark: 0x1A211E),
                                   card: Color(light: 0xF9FBF9, dark: 0x243029))
        case .lavender: HippoPalette(canvas: Color(light: 0xF1EEF6, dark: 0x1E1B24),
                                     card: Color(light: 0xFBFAFD, dark: 0x2A2632))
        }
    }
}

enum HippoAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    static let storageKey = "househippo.appearance"
    var name: String {
        switch self {
        case .system: "Match System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

struct HippoPalette {
    let canvas: Color
    let card: Color
}

private struct HippoThemeKey: EnvironmentKey {
    static let defaultValue = HippoTheme.classic
}

extension EnvironmentValues {
    var hippoTheme: HippoTheme {
        get { self[HippoThemeKey.self] }
        set { self[HippoThemeKey.self] = newValue }
    }
}

extension Color {
    /// A color that follows light and dark mode, from 0xRRGGBB values.
    init(light: UInt32, dark: UInt32) {
        func components(_ hex: UInt32) -> (CGFloat, CGFloat, CGFloat) {
            (CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255)
        }
        let (lr, lg, lb) = components(light), (dr, dg, db) = components(dark)
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(srgbRed: dr, green: dg, blue: db, alpha: 1)
                : NSColor(srgbRed: lr, green: lg, blue: lb, alpha: 1)
        })
        #else
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: dr, green: dg, blue: db, alpha: 1)
                : UIColor(red: lr, green: lg, blue: lb, alpha: 1)
        })
        #endif
    }
}

/// Applies the device's chosen theme and light/dark mode to everything below it, sheets included.
private struct HippoThemeRoot: ViewModifier {
    @AppStorage(HippoTheme.storageKey) private var themeID = HippoTheme.classic.rawValue
    @AppStorage(HippoAppearance.storageKey) private var appearanceID = HippoAppearance.system.rawValue
    func body(content: Content) -> some View {
        let theme = HippoTheme(rawValue: themeID) ?? .classic
        let appearance = HippoAppearance(rawValue: appearanceID) ?? .system
        // Cards draw with `.background`, so changing the background style re-colors every card and field.
        // Edit the environment rather than branching on the theme: an if/else here would give the whole app a
        // new identity when switching to or from Classic, resetting tabs and navigation back to the Dashboard.
        content
            .transformEnvironment(\.backgroundStyle) { style in
                if let palette = theme.palette { style = AnyShapeStyle(palette.card) }
            }
            .environment(\.hippoTheme, theme)
            .tint(theme.accent)
            .preferredColorScheme(appearance.scheme)
    }
}

/// The Appearance page: theme and light/dark mode for this device. In More on iPhone and iPad, and in Settings on the Mac.
struct HippoAppearanceSettings: View {
    @AppStorage(HippoTheme.storageKey) private var themeID = HippoTheme.classic.rawValue
    @AppStorage(HippoAppearance.storageKey) private var appearanceID = HippoAppearance.system.rawValue
    var body: some View {
        Form {
            Section {
                Picker("Theme", selection: $themeID) {
                    ForEach(HippoTheme.allCases) { theme in
                        HStack(spacing: 12) {
                            HippoThemeSwatch(theme: theme)
                            Text(theme.name)
                        }.tag(theme.rawValue)
                    }
                }.pickerStyle(.inline).labelsHidden()
            } header: { Text("Theme") } footer: {
                Text("Classic is the original look. Soft, Warm, Forest, and Lavender use gentler, tinted surfaces instead of pure black in dark mode.")
            }
            Section {
                Picker("Mode", selection: $appearanceID) {
                    ForEach(HippoAppearance.allCases) { Text($0.name).tag($0.rawValue) }
                }.pickerStyle(.inline).labelsHidden()
            } header: { Text("Mode") } footer: {
                Text("These choices are saved on this device only, so everyone in the household can pick their own.")
            }
        }
        .hippoForm()
        .navigationTitle("Appearance")
        .accessibilityIdentifier("appearance-settings")
    }
}

/// A small preview of a theme's page, card and accent colors in the current light or dark mode.
private struct HippoThemeSwatch: View {
    let theme: HippoTheme
    var body: some View {
        let canvas: Color, card: Color
        if let palette = theme.palette {
            canvas = palette.canvas; card = palette.card
        } else {
            #if os(macOS)
            canvas = Color(nsColor: .windowBackgroundColor); card = Color(nsColor: .textBackgroundColor)
            #else
            canvas = Color(uiColor: .systemBackground); card = Color(uiColor: .systemBackground)
            #endif
        }
        return RoundedRectangle(cornerRadius: 6).fill(canvas)
            .overlay(alignment: .topLeading) {
                Circle().fill(theme.accent).frame(width: 7, height: 7).padding(4)
            }
            .overlay(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 3).fill(card)
                    .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(Color.primary.opacity(0.12)) }
                    .frame(width: 18, height: 12).padding(4)
            }
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)) }
            .frame(width: 34, height: 24)
            .accessibilityHidden(true)
    }
}

/// The page canvas color for the current theme.
private struct HippoCanvasBackground: ViewModifier {
    @Environment(\.hippoTheme) private var theme
    func body(content: Content) -> some View {
        content.background(theme.palette?.canvas ?? HippoLayout.canvas)
    }
}

extension View {
    func hippoThemeRoot() -> some View { modifier(HippoThemeRoot()) }
    func hippoCanvasBackground() -> some View { modifier(HippoCanvasBackground()) }
}

/// The scrolling canvas every main page sits on. Matches the dashboard's background and padding.
struct HippoCanvas<Content: View>: View {
    var spacing: CGFloat = 22
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) { content }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .hippoCanvasBackground()
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
    }
}

/// Page heading: a one-line summary plus compact filters. On the Mac the page title is shown here in
/// the dashboard's rounded type; on iPhone and iPad the navigation bar's large title shows it instead.
struct HippoPageHeader<Controls: View>: View {
    let title: String
    var summary: Text?
    @ViewBuilder var controls: Controls
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: 20) {
                heading
                Spacer(minLength: 0)
                HStack(spacing: 10) { controls }.fixedSize()
            }
            VStack(alignment: .leading, spacing: 12) {
                heading
                VStack(alignment: .leading, spacing: 8) { controls }
            }
        }
    }
    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            #if os(macOS)
            Text(title).font(.system(.largeTitle, design: .rounded).bold())
            #endif
            if let summary { summary.foregroundStyle(.secondary) }
        }
    }
}

extension HippoPageHeader where Controls == EmptyView {
    init(title: String, summary: Text? = nil) { self.init(title: title, summary: summary) { EmptyView() } }
}

/// The dashboard's board heading: icon, bold title, count capsule, optional trailing control.
struct HippoSectionHeader<Trailing: View>: View {
    let title: String
    var icon: String?
    var count: Int?
    /// nil uses the theme's accent.
    var accent: Color?
    @ViewBuilder var trailing: Trailing
    @Environment(\.hippoTheme) private var theme
    private var color: Color { accent ?? theme.accent }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { label; Spacer(minLength: 8); trailing }
            VStack(alignment: .leading, spacing: 8) { label; trailing }
        }
    }
    private var label: some View {
        HStack(spacing: 8) {
            if let icon { Image(systemName: icon).foregroundStyle(color) }
            Text(title).font(.title3.bold())
            if let count {
                Text(count, format: .number).font(.caption.bold())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(color.opacity(0.1), in: Capsule())
            }
        }.accessibilityElement(children: .combine)
    }
}

extension HippoSectionHeader where Trailing == EmptyView {
    init(_ title: String, icon: String? = nil, count: Int? = nil, accent: Color? = nil) {
        self.init(title: title, icon: icon, count: count, accent: accent) { EmptyView() }
    }
}

/// Small uppercase label for groups inside a board, such as Overdue or Tomorrow.
struct HippoGroupLabel: View {
    let title: String
    var color: Color = .secondary
    init(_ title: String, color: Color = .secondary) { self.title = title; self.color = color }
    var body: some View {
        Text(title.uppercased()).font(.caption2.weight(.bold)).tracking(0.6).foregroundStyle(color)
            .padding(.top, 6).accessibilityAddTraits(.isHeader)
    }
}

/// The dashboard's metric tile.
struct HippoMetric: View {
    let title: String
    let value: Int
    let icon: String
    let color: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon).foregroundStyle(color)
            Text(value, format: .number).font(.system(.title, design: .rounded).bold()).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            .background(color.opacity(0.08), in: RoundedRectangle(cornerRadius: HippoLayout.cornerRadius))
            .accessibilityElement(children: .combine)
    }
}

/// Adaptive card grid; adds columns as the window widens, like the dashboard boards.
struct HippoGrid<Content: View>: View {
    var minimum: CGFloat = HippoLayout.cardMinimum
    var spacing: CGFloat = 12
    @ViewBuilder var content: Content
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: spacing, alignment: .top)], alignment: .leading, spacing: spacing) { content }
    }
}

private struct HippoCardStyle: ViewModifier {
    var border: Color
    var lineWidth: CGFloat
    func body(content: Content) -> some View {
        content
            .background(.background, in: RoundedRectangle(cornerRadius: HippoLayout.cornerRadius))
            .overlay { RoundedRectangle(cornerRadius: HippoLayout.cornerRadius).strokeBorder(border, lineWidth: lineWidth) }
            .contentShape(RoundedRectangle(cornerRadius: HippoLayout.cornerRadius))
    }
}

/// An empty or informational message shown on a card.
struct HippoNotice: View {
    let text: String
    var icon: String = "checkmark.circle"
    /// nil uses the theme's accent.
    var accent: Color?
    @Environment(\.hippoTheme) private var theme
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(accent ?? theme.accent)
            Text(text).font(.callout).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }.padding(16).hippoCard()
    }
}

extension View {
    /// White rounded card with the dashboard's hairline border.
    func hippoCard(border: Color = Color.primary.opacity(0.08), lineWidth: CGFloat = 1) -> some View {
        modifier(HippoCardStyle(border: border, lineWidth: lineWidth))
    }
    /// Navigation styling for canvas pages: large titles on iPhone and iPad.
    func hippoCanvasPage(_ title: String) -> some View {
        navigationTitle(title)
        #if os(iOS)
            .navigationBarTitleDisplayMode(.large)
            .hippoKeyboardDismissal()
        #endif
    }
}


extension View {
    /// Mac sheets need an explicit usable canvas; iPhone sheets follow the system width.
    @ViewBuilder func hippoFinanceSheet(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        self.frame(minWidth: width, idealWidth: width, maxWidth: width + 120,
                   minHeight: 480, idealHeight: height, maxHeight: height + 100)
        #else
        self
        #endif
    }
}
