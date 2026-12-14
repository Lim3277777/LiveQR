import SwiftUI
import CoreImage

enum LiveLanguage: String, CaseIterable {
    case chinese = "zh-Hans", english = "en", japanese = "ja", korean = "ko"
    case spanish = "es", french = "fr", german = "de"

    var name: String {
        switch self {
        case .chinese: "简体中文"
        case .english: "English"
        case .japanese: "日本語"
        case .korean: "한국어"
        case .spanish: "Español"
        case .french: "Français"
        case .german: "Deutsch"
        }
    }
    var offersCaoLiao: Bool { self == .chinese }
    func provider(saved: String) -> String {
        offersCaoLiao && saved == "国内" ? "国内" : "国外"
    }

    static let key = "liveQRLanguage"
    static var current: Self {
        UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .chinese
    }
    private static let catalogs: [Self: Bundle] = {
        var result: [Self: Bundle] = [:]
        for language in allCases where language != .chinese {
            if let url = Bundle.main.url(forResource: language.rawValue, withExtension: "lproj"),
               let bundle = Bundle(url: url) { result[language] = bundle }
        }
        return result
    }()

    var locale: Locale { Locale(identifier: rawValue) }
    func callAsFunction(_ text: String) -> String {
        guard self != .chinese, !text.isEmpty else { return text }
        let value = Self.catalogs[self]?.localizedString(forKey: text, value: text, table: nil) ?? text
        if self != .english && value == text { return Self.english(text) }
        return value
    }
    func format(_ key: String, _ args: CVarArg...) -> String {
        String(format: self(key), locale: locale, arguments: args)
    }
}

private struct LanguageKey: EnvironmentKey {
    static let defaultValue = LiveLanguage.chinese
}
extension EnvironmentValues {
    var liveLanguage: LiveLanguage {
        get { self[LanguageKey.self] }
        set { self[LanguageKey.self] = newValue }
    }
}

enum LiveAppearance: String, CaseIterable {
    case system, light, dark
    static let key = "liveQRAppearance"
    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }
    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
    @MainActor func apply() {
        // Removing the app override lets AppKit track later changes on the Mac.
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

// Keep the transparent margin intact. Only the bundled logo is inverted.
@MainActor enum BrandIcon {
    private static let light = Bundle.main.url(forResource: "Brand", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }
    private static let dark: NSImage? = {
        guard let source = light,
              let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let inverted = CIImage(cgImage: cg).applyingFilter("CIColorInvert")
        guard let result = CIContext(options: [.useSoftwareRenderer: true])
            .createCGImage(inverted, from: inverted.extent) else { return nil }
        return NSImage(cgImage: result, size: source.size)
    }()

    static func image(dark useDark: Bool) -> NSImage? {
        useDark ? (dark ?? light) : light
    }
}

@MainActor final class DockIconController {
    static let key = "dockIconFollowsApp"
    private var observation: NSKeyValueObservation?

    func followApp(_ enabled: Bool) {
        guard enabled != (observation != nil) else { return }
        guard enabled else {
            observation?.invalidate()
            observation = nil
            // Restore the system icon, including future Finder style changes.
            NSApp.applicationIconImage = nil
            return
        }
        observation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in self?.refresh() }
        }
        refresh()
    }

    private func refresh() {
        // A queued appearance event may arrive after the override was disabled.
        guard observation != nil else { return }
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if let icon = BrandIcon.image(dark: dark) { NSApp.applicationIconImage = icon }
    }
}

struct DisplayControls: View {
    @Binding var appearance: LiveAppearance
    @Binding var language: LiveLanguage
    @State private var showing = false
    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: appearance.symbol)
                .frame(width: 20, height: 20)
                .liveHover()
        }
        .accessibilityLabel(language("外观与语言"))
        .accessibilityValue(language(appearance.title))
        .accessibilityIdentifier("displayOptions")
        .help(language("外观与语言"))
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            DisplayPanel(appearance: $appearance, language: $language)
        }
    }
}

struct DisplayPanel: View {
    @Binding var appearance: LiveAppearance
    @Binding var language: LiveLanguage
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(DockIconController.key) private var followsApp = false
    @Namespace private var selection
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(language("外观")).font(.headline)
            HStack(spacing: 4) {
                ForEach(LiveAppearance.allCases, id: \.self) { mode in
                    let selected = appearance == mode
                    Button {
                        appearance = mode
                    } label: {
                        VStack(spacing: 6) {
                            Image(systemName: mode.symbol).font(.system(size: 19, weight: .medium))
                                .frame(height: 23)
                            Text(language(mode.title)).font(.callout.weight(.medium)).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity).frame(height: 64)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .fill(.primary.opacity(0.11))
                                    .matchedGeometryEffect(id: "appearance", in: selection)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(MotionStyle())
                    .accessibilityIdentifier("appearance." + mode.rawValue)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.29, bounce: 0.16), value: appearance)
            Divider().padding(.vertical, 2)
            HStack {
                Label(language("Dock 图标"), systemImage: "dock.rectangle").font(.headline)
                Spacer()
                Menu {
                    Picker(language("Dock 图标"), selection: $followsApp) {
                        Text(language("与访达一致")).tag(false)
                        Text(language("跟随应用")).tag(true)
                    }
                    .pickerStyle(.inline)
                    if #available(macOS 26, *),
                       let url = URL(string: "x-apple.systempreferences:com.apple.Appearance-Settings.extension") {
                        Divider()
                        Link(language("系统图标设置…"), destination: url)
                    }
                } label: {
                    Text(language(followsApp ? "跟随应用" : "与访达一致")).frame(maxWidth: .infinity, alignment: .leading)
                }
                .controlSize(.large).frame(width: 164, alignment: .trailing)
                .accessibilityLabel(language("Dock 图标"))
                .accessibilityValue(language(followsApp ? "跟随应用" : "与访达一致"))
                .accessibilityIdentifier("dockIconMode")
            }
            HStack {
                Label(language("语言"), systemImage: "globe").font(.headline)
                Spacer()
                Menu {
                    Picker(language("语言"), selection: $language) {
                        ForEach(LiveLanguage.allCases, id: \.self) { option in
                            Text(verbatim: option.name).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text(verbatim: language.name).frame(maxWidth: .infinity, alignment: .leading)
                }
                .controlSize(.large).frame(width: 164, alignment: .trailing)
                .accessibilityLabel(language("语言"))
                .accessibilityValue(language.name)
                .accessibilityIdentifier("language")
            }
        }
        .padding(18).frame(width: 336)
    }
}

struct ProviderPicker: View {
    @Binding var selection: String
    @Namespace private var slider
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        HStack(spacing: 2) {
            // Preserve the region values used by earlier versions on disk.
            ForEach(["国内", "国外"], id: \.self) { key in
                let selected = selection == key
                Button { selection = key } label: {
                    Text(verbatim: key == "国内" ? "草料" : "Cloudflare")
                        .font(.callout.weight(.medium)).lineLimit(1)
                        .foregroundStyle(selected ? .primary : .secondary)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .background {
                            if selected {
                                Capsule().fill(.clear)
                                    .liveGlass(in: Capsule(), opaque: opaque)
                                    .matchedGeometryEffect(id: "provider", in: slider)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(MotionStyle())
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(key == "国内" ? "provider.caoliao" : "provider.cloudflare")
            }
        }
        .padding(3).background(.primary.opacity(0.065), in: Capsule())
        .padding(.horizontal, 12).padding(.vertical, 8)
        .animation(reduced ? nil : .spring(duration: 0.28, bounce: 0.13), value: selection)
    }
}

private struct MotionModifier: ViewModifier {
    let pressed: Bool
    let strength: CGFloat
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovering = false
    func body(content: Content) -> some View {
        content
            .scaleEffect(reduced || !enabled ? 1 : (pressed ? 0.95 : (hovering ? 1 + strength : 1)))
            .animation(reduced ? nil : .spring(duration: pressed ? 0.14 : 0.32, bounce: pressed ? 0 : 0.23),
                       value: (pressed ? 2 : (hovering ? 1 : 0)))
            .onHover { hovering = $0 }
    }
}

extension View {
    func liveHover(strength: CGFloat = 0.08) -> some View {
        modifier(MotionModifier(pressed: false, strength: strength))
    }
    @ViewBuilder func liveGlass<S: InsettableShape>(in shape: S, opaque: Bool) -> some View {
        if opaque {
            background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(.secondary.opacity(0.32)))
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                glassEffect(.regular.interactive(), in: shape)
            } else {
                background(.regularMaterial, in: shape).overlay(shape.strokeBorder(.secondary.opacity(0.2)))
            }
            #else
            background(.regularMaterial, in: shape).overlay(shape.strokeBorder(.secondary.opacity(0.2)))
            #endif
        }
    }
}

struct MotionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(MotionModifier(pressed: configuration.isPressed, strength: 0.035))
    }
}

struct LiveAction: ButtonStyle {
    var primary = false
    var large = false
    var expanded = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .font(large ? .body.weight(.semibold) : .body.weight(.medium))
            .padding(.horizontal, large ? 20 : 15)
            .frame(maxWidth: expanded ? .infinity : nil, minHeight: large ? 40 : 34).contentShape(Capsule())
        Group {
            if primary {
                label.foregroundStyle(scheme == .dark ? Color.black : .white)
                    .background(scheme == .dark ? Color.white : .black, in: Capsule())
            } else {
                label.foregroundStyle(.primary).liveGlass(in: Capsule(), opaque: opaque)
            }
        }
        .opacity(enabled ? 1 : 0.42)
        .modifier(MotionModifier(pressed: configuration.isPressed, strength: 0.028))
    }
}

/// Give actions one material context. If labels would wrap, flow to a second line.
struct LiveActions<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var opaque
    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { content() }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 8) { content() }
        }.buttonStyle(LiveAction())
    }
    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !opaque {
            GlassEffectContainer(spacing: 8) { actions }
        } else { actions }
        #else
        actions
        #endif
    }
}
