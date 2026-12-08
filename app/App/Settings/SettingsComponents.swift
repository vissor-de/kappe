// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

// Shared building blocks for the Settings window.
// Reference: design/screens/Settings-*-light.png / -dark.png and foundation-Foundation.png.

/// Page container: Background colour, design margins (28 top, 32 sides and bottom), sections 28 apart.
/// No ScrollView, so the window can size itself to each tab.
struct SettingsPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionGap) {
            content
        }
        .padding(.top, SettingsMetrics.pageTop)
        .padding([.horizontal, .bottom], Theme.Space.s32)
        .frame(width: SettingsWindow.width, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minHeight: SettingsWindow.minHeight, alignment: .top)
        .background(Theme.bg)
    }
}

/// Settings values from the designs (Settings-*-light.dc.html) that the tokens don't name.
enum SettingsMetrics {
    static let pageTop: CGFloat = 28
    static let sectionGap: CGFloat = 28
    /// Section header to its card.
    static let headerGap: CGFloat = 10
    /// Title to subtitle, in section headers and rows.
    static let subtitleGap: CGFloat = 2
    static let rowPadding = EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16)
    /// Row text to its control.
    static let rowGap: CGFloat = 16
}

/// 13 / 600 section title, 12 / 16 subtitles (row and section), Geist line heights exact.
extension View {
    func settingsSectionTitle() -> some View { font(.custom("Geist-SemiBold", fixedSize: 13)) }
    func settingsSubtitle() -> some View {
        font(.custom("Geist-Regular", fixedSize: 12)).lineSpacing(Theme.lineSpacing(16, size: 12))
    }
}

enum SettingsWindow {
    /// design/tokens.json window.settings.w
    static let width: CGFloat = 760
    /// Minimum size from Phase 1 step 1.
    static let minHeight: CGFloat = 360
}

/// Section: headline title, optional Ink 2 subtitle, then a bordered card of rows.
struct SettingsSection<Content: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.headerGap) {
            VStack(alignment: .leading, spacing: SettingsMetrics.subtitleGap) {
                Text(title)
                    .settingsSectionTitle()
                    .foregroundStyle(Theme.ink)
                if let subtitle {
                    Text(subtitle)
                        .settingsSubtitle()
                        .foregroundStyle(Theme.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, Theme.Space.s4)

            SettingsCard { content }
        }
    }
}

/// White (Window colour) card with a 1 pt Line border around its rows (outside them, as in the designs).
/// Rows are separated by Line dividers; put `SettingsDivider()` between rows, never after the last one.
struct SettingsCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        VStack(spacing: 0) { content }
            .padding(1)
            .background(shape.fill(Theme.win))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// A row's 1 pt bottom border: drawn over the last point of the row above, so a row and its border
/// together are the row's height (52 pt), as in the designs.
struct SettingsDivider: View {
    var body: some View {
        Rectangle().fill(Theme.line).frame(height: 1).padding(.top, -1)
    }
}

/// One row: title (and optional Ink 2 subtitle) on the left, a control on the right.
/// Settings rows: 10 pt above and below, at least 52 pt. Onboarding's cards use 12 pt and no minimum.
struct SettingsRow<Trailing: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    let title: String
    var subtitle: String?
    var verticalPadding: CGFloat = 10
    var minHeight: CGFloat? = Theme.Control.listRowHeight
    @ViewBuilder var trailing: Trailing

    init(_ title: String, subtitle: String? = nil, verticalPadding: CGFloat = 10,
         minHeight: CGFloat? = Theme.Control.listRowHeight, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.verticalPadding = verticalPadding
        self.minHeight = minHeight
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: SettingsMetrics.rowGap) {
            VStack(alignment: .leading, spacing: SettingsMetrics.subtitleGap) {
                // Disabled: Ink 3, as disabled buttons.
                Text(title)
                    .textStyle(.body)
                    .foregroundStyle(isEnabled ? Theme.ink : Theme.ink3)
                if let subtitle {
                    Text(subtitle)
                        .settingsSubtitle()
                        .foregroundStyle(isEnabled ? Theme.ink2 : Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, SettingsMetrics.rowPadding.leading)
        .padding(.vertical, verticalPadding)
        .frame(minHeight: minHeight)
    }
}

extension SettingsRow where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil) {
        self.init(title, subtitle: subtitle) { EmptyView() }
    }
}

/// Row with a Kappe toggle on the right.
struct SettingsToggleRow: View {
    let title: String
    var subtitle: String?
    var verticalPadding: CGFloat = 10
    var minHeight: CGFloat? = Theme.Control.listRowHeight
    @Binding var isOn: Bool

    init(_ title: String, subtitle: String? = nil, verticalPadding: CGFloat = 10,
         minHeight: CGFloat? = Theme.Control.listRowHeight, isOn: Binding<Bool>) {
        self.title = title
        self.subtitle = subtitle
        self.verticalPadding = verticalPadding
        self.minHeight = minHeight
        _isOn = isOn
    }

    var body: some View {
        SettingsRow(title, subtitle: subtitle, verticalPadding: verticalPadding, minHeight: minHeight) {
            Toggle(title, isOn: $isOn)
                .toggleStyle(KappeToggleStyle())
                .labelsHidden()
        }
    }
}

// MARK: - Controls

/// Toggle from the foundation: 36 x 22, Primary track when on, Surface 2 when off.
/// Disabled: the Surface 2 track either way (as disabled buttons), the knob still shows the value.
struct KappeToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        KappeToggle(configuration: configuration)
    }
}

private struct KappeToggle: View {
    @Environment(\.isEnabled) private var isEnabled
    let configuration: ToggleStyleConfiguration

    var body: some View {
        let size = (w: CGFloat(36), h: CGFloat(22))   // design/tokens.json control.toggle
        let inset: CGFloat = 2
        let knob = size.h - inset * 2
        Button {
            configuration.isOn.toggle()
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn && isEnabled ? Theme.acc : Theme.s2)
                Circle()
                    .fill(configuration.isOn && isEnabled ? Theme.accInk : Theme.win)
                    .frame(width: knob, height: knob)
                    .padding(inset)
            }
            .frame(width: size.w, height: size.h)
            .animation(.easeOut(duration: 0.15), value: configuration.isOn)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

/// Segmented control from the foundation and Settings-claude: Surface 2 track (3 pt inset, 2 pt gaps,
/// radius 9), 26 pt segments (12 pt sides, radius 6, 12 / 500), the selected one in the Window colour.
struct SegmentedPicker<Value: Hashable>: View {
    let options: [(value: Value, label: String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let selected = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.label)
                        .font(.custom("Geist-Medium", fixedSize: 12))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(selected ? Theme.ink : Theme.ink2)
                        .padding(.horizontal, Theme.Space.s12)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.Radius.segment, style: .continuous)
                                .fill(selected ? Theme.win : .clear)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Theme.s2)
        )
    }
}

/// Key combination cap from Settings-shortcuts.png: 28 pt high, 12 pt sides, 7 pt radius,
/// Surface fill, Line border, 13 pt medium with 0.04 em tracking.
struct KeyCap: View {
    let keys: String
    var muted = false
    var border: Color = Theme.line

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Text(keys)
            .font(.custom("Geist-Medium", fixedSize: 13))
            .tracking(0.04 * 13)
            .foregroundStyle(muted ? Theme.ink2 : Theme.ink)
            .padding(.horizontal, Theme.Space.s12)
            .frame(height: 28)
            .background(shape.fill(Theme.s1))
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .contentShape(shape)
    }
}

/// 8 pt status dot (design: Ready / Connected green, waiting orange).
struct StatusDot: View {
    let color: Color
    var body: some View {
        Circle().fill(color).frame(width: Theme.Space.s8, height: Theme.Space.s8)
    }
}

/// Large card at the top of the Claude and Intelligence tabs: Surface fill, Line border, card radius;
/// 15 / 600 title, 12 / 17 Ink 2 message (`titleGap` apart: 4 on Intelligence, 3 on Claude).
struct HeroCard<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    let title: String
    var titleDot: Color?
    let message: String
    var titleGap: CGFloat = Theme.Space.s4
    @ViewBuilder var trailing: Trailing

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        HStack(spacing: Theme.Space.s16) {
            leading
            VStack(alignment: .leading, spacing: titleGap) {
                HStack(spacing: Theme.Space.s8) {
                    if let titleDot { StatusDot(color: titleDot) }
                    Text(title)
                        .textStyle(.headline)
                        .foregroundStyle(Theme.ink)
                }
                Text(message)
                    .font(.custom("Geist-Regular", fixedSize: 12))
                    .lineSpacing(Theme.lineSpacing(17, size: 12))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Space.s16)
            trailing
        }
        .padding(Theme.Space.s20)
        .background(shape.fill(Theme.s1))
        .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
    }
}

extension HeroCard where Trailing == EmptyView {
    init(title: String, titleDot: Color? = nil, message: String, titleGap: CGFloat = Theme.Space.s4,
         @ViewBuilder leading: () -> Leading) {
        self.init(leading: leading, title: title, titleDot: titleDot, message: message, titleGap: titleGap,
                  trailing: { EmptyView() })
    }
}

extension HeroCard {
    init(title: String, titleDot: Color? = nil, message: String,
         @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.init(leading: leading, title: title, titleDot: titleDot, message: message, trailing: trailing)
    }
}

/// Label with an optional leading Tabler icon, for buttons.
struct IconLabel: View {
    let title: String
    var icon: String?

    var body: some View {
        HStack(spacing: Theme.Space.s8) {
            if let icon { Icon(icon) }
            Text(title).lineLimit(1).fixedSize()
        }
    }
}

enum SystemSettingsLink {
    /// System Settings › Keyboard. Keyboard Shortcuts › Screenshots is one click from there.
    static let keyboard = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!
    /// System Settings › Apple Intelligence & Siri.
    static let appleIntelligence = URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!

    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}
