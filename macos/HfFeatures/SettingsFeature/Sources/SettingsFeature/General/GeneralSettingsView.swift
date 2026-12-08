//
//  GeneralSettingsView.swift
//  SettingsFeature
//
//  General settings: appearance, behaviour switches, Harflow runtime status and the task store,
//  as flat sections in a ScrollView (HarflowDesign `1b40c25`, `settings/general`).
//  Runtime selection is managed by the application; there is no tool-directory control.
//

import Foundation
import HfCommon
import HfRepository
import HfUI
import SwiftUI

// MARK: - GeneralSettingsViewModel

/// View model protocol for the General settings tab.
@MainActor
protocol GeneralSettingsViewModel: ViewModel {

    var runtimeSetupState: RuntimeSetupState { get }
    var recoveryPresentation: StoreRecoveryPresentation { get }
    func didTapInstallRuntime()
    func didTapInspectStore()
    func didTapRequestRecovery()
    func didTapCancelRecovery()
    func didTapConfirmRecovery()
    func didTapRevealBackup()
    var openWindowOnStart: Bool { get }
    var notifyOnFinish: Bool { get }
    var notifyOnNeedsYou: Bool { get }
    var appAppearance: AppAppearance { get }
    var notificationRow: NotificationRowPresentation? { get }
    var notificationSwitchesEnabled: Bool { get }
    func didTapOpenNotificationSettings()

    func didAppear()
    func didDisappear()
    func didToggleOpenWindowOnStart(_ isOn: Bool)
    func didToggleNotifyOnFinish(_ isOn: Bool)
    func didToggleNotifyOnNeedsYou(_ isOn: Bool)
    func didSelectAppearance(_ appearance: AppAppearance)
}

extension GeneralSettingsViewModel {
    var runtimeSetupState: RuntimeSetupState { .ready }
    var recoveryPresentation: StoreRecoveryPresentation { StoreRecoveryPresentation(state: .idle) }
    func didTapInstallRuntime() {}
    func didTapInspectStore() {}
    func didTapRequestRecovery() {}
    func didTapCancelRecovery() {}
    func didTapConfirmRecovery() {}
    func didTapRevealBackup() {}
    var notificationRow: NotificationRowPresentation? { nil }
    var notificationSwitchesEnabled: Bool { notificationRow?.switchesEnabled ?? true }
    func didTapOpenNotificationSettings() {}
}

// MARK: - GeneralSettingsView

struct GeneralSettingsView<VM: GeneralSettingsViewModel>: View {

    // MARK: - Environment

    @Environment(\.viewEvent) var viewEvent

    // MARK: - State

    @State var viewModel: VM

    // MARK: - Init

    init(_ viewModel: VM) {
        _viewModel = State(initialValue: viewModel)
    }

    // MARK: - View Body

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SettingsLayout.sectionGap) {
                SettingsSection(GeneralSettingsGroup.appearance.title) {
                    SettingsFormRow(title: "Theme", hint: "Also in the sidebar footer.") {
                        SlidingSegmentedControl(
                            options: AppearanceOption.segments,
                            selection: Binding(get: { viewModel.appAppearance }, set: { viewModel.didSelectAppearance($0) }),
                            textStyle: .secondary,
                            labelWeight: .medium
                        )
                        .accessibilityLabel("Theme")
                    }
                }
                SettingsSection(GeneralSettingsGroup.behaviour.title) {
                    SettingsFormRow(title: "Open the window when a task starts", hidesTitleFromAccessibility: true) {
                        switchControl("Open the window when a task starts", isOn: viewModel.openWindowOnStart,
                                      set: viewModel.didToggleOpenWindowOnStart)
                    }
                    Divider()
                    SettingsFormRow(title: "Notify when a task finishes", hidesTitleFromAccessibility: true) {
                        switchControl("Notify when a task finishes", isOn: viewModel.notifyOnFinish,
                                      set: viewModel.didToggleNotifyOnFinish)
                            .disabled(!viewModel.notificationSwitchesEnabled)
                    }
                    Divider()
                    SettingsFormRow(title: "Notify when a request needs you", hidesTitleFromAccessibility: true) {
                        switchControl("Notify when a request needs you", isOn: viewModel.notifyOnNeedsYou,
                                      set: viewModel.didToggleNotifyOnNeedsYou)
                            .disabled(!viewModel.notificationSwitchesEnabled)
                    }
                    if let row = viewModel.notificationRow {
                        Divider()
                        notificationRow(row)
                    }
                }
                SettingsSection(GeneralSettingsGroup.runtime.title) {
                    runtimeRow(RuntimeRowPresentation(state: viewModel.runtimeSetupState))
                }
                SettingsSection(GeneralSettingsGroup.taskStore.title) {
                    StoreRecoveryPanel(model: viewModel.recoveryPresentation,
                                       inspect: viewModel.didTapInspectStore, request: viewModel.didTapRequestRecovery,
                                       cancel: viewModel.didTapCancelRecovery, confirm: viewModel.didTapConfirmRecovery,
                                       reveal: viewModel.didTapRevealBackup)
                }
            }
            .padding(.horizontal, SettingsLayout.pageHorizontal)
            .padding(.top, SettingsLayout.pageTop)
            .padding(.bottom, SettingsLayout.pageBottom)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // Bounded scope (§6.7): this ScrollView's own native scroll view; the window's outer
        // scrollers are untouched.
        .scrollChromeScope()
        .onAppear { viewModel.didAppear() }
        .onDisappear { viewModel.didDisappear() }
        .publishViewEvent(from: viewModel, to: viewEvent)
    }

    /// A switch whose label is its accessible name; the visible label is the row's own text.
    private func switchControl(_ label: String, isOn: Bool, set: @escaping (Bool) -> Void) -> some View {
        Toggle(label, isOn: Binding(get: { isOn }, set: set))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .accessibilityLabel(label)
    }

    private func notificationRow(_ row: NotificationRowPresentation) -> some View {
        SettingsFormRow(title: row.title, hint: row.detail, hintSelectable: true) {
            if let action = row.actionTitle {
                Button(action) { viewModel.didTapOpenNotificationSettings() }.accessibilityIdentifier("settings-notifications-action")
            }
        }
    }

    private func runtimeRow(_ row: RuntimeRowPresentation) -> some View {
        SettingsStatusRow(glyph: row.glyph, title: row.title, detail: row.detail) {
            if let action = row.actionTitle {
                Button(action) { viewModel.didTapInstallRuntime() }.accessibilityIdentifier("settings-runtime-action")
            }
        }
    }

}

// MARK: - SettingsLayout

/// Measurements of the design's `settings/general` state (1 CSS px = 1 pt). The horizontal page
/// padding is narrowed from the design's 32 to 20 for the 560 pt Settings column.
enum SettingsLayout {
    static let pageHorizontal: CGFloat = 20
    static let pageTop: CGFloat = 24
    static let pageBottom: CGFloat = 48
    static let sectionGap: CGFloat = 32
    static let headingGap: CGFloat = 12
    static let rowMinHeight: CGFloat = 40
    static let glyphGap: CGFloat = 8
    static let trailingGap: CGFloat = 12
    static let hintLine: CGFloat = 16
    static let messageLine: CGFloat = 20
    static let detailGap: CGFloat = 12
    static let detailLabelGap: CGFloat = 4

    /// Extra line spacing that makes lines of `style` text `lineHeight` pt tall (the system line
    /// height is about 1.2 times the point size).
    static func lineSpacing(_ lineHeight: CGFloat, for style: HfTextStyle) -> CGFloat {
        lineHeight - style.pointSize * 1.2
    }
}

// MARK: - SettingsSection

/// A flat settings section: a faint heading above its rows, with no card background.
struct SettingsSection<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.headingGap) {
            Text(title)
                .font(.hf(.body, weight: .medium))
                .foregroundStyle(Color.tertiaryText)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) { content }
        }
    }
}

// MARK: - SettingsFormRow

/// A form row: a flexible leading label column and the control as its sibling, centred against the
/// whole column. The column holds the optional glyph and the title on one line, and the hint
/// directly below, starting at the column's leading edge (under the glyph). The hint wraps inside
/// the column, never under the control.
struct SettingsFormRow<Control: View>: View {
    let title: String
    let hint: String?
    let glyph: RowGlyph?
    let hintSelectable: Bool
    /// Hides the visible title from VoiceOver when the control already carries the same name.
    let hidesTitleFromAccessibility: Bool
    let control: Control

    init(
        title: String,
        hint: String? = nil,
        glyph: RowGlyph? = nil,
        hintSelectable: Bool = false,
        hidesTitleFromAccessibility: Bool = false,
        @ViewBuilder control: () -> Control
    ) {
        self.title = title
        self.hint = hint
        self.glyph = glyph
        self.hintSelectable = hintSelectable
        self.hidesTitleFromAccessibility = hidesTitleFromAccessibility
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: SettingsLayout.trailingGap) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center, spacing: SettingsLayout.glyphGap) {
                    if let glyph { RowGlyphView(glyph: glyph) }
                    Text(title)
                        .font(.hf(.body))
                        .foregroundStyle(Color.primaryText)
                        .accessibilityHidden(hidesTitleFromAccessibility)
                }
                if let hint {
                    if hintSelectable {
                        hintText(hint).textSelection(.enabled)
                    } else {
                        hintText(hint)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .frame(minHeight: SettingsLayout.rowMinHeight)
        .accessibilityElement(children: .contain)
    }

    private func hintText(_ hint: String) -> some View {
        Text(hint)
            .font(.hf(.secondary))
            .lineSpacing(SettingsLayout.lineSpacing(SettingsLayout.hintLine, for: .secondary))
            .foregroundStyle(Color.tertiaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - SettingsStatusRow

/// A status row: a `SettingsFormRow` with a glyph before the title and the detail as its hint. The
/// action is centred against the whole title and detail block.
struct SettingsStatusRow<Action: View>: View {
    let glyph: RowGlyph?
    let title: String
    let detail: String
    let action: Action

    init(glyph: RowGlyph?, title: String, detail: String, @ViewBuilder action: () -> Action) {
        self.glyph = glyph
        self.title = title
        self.detail = detail
        self.action = action()
    }

    var body: some View {
        SettingsFormRow(title: title, hint: detail, glyph: glyph, hintSelectable: true) { action }
    }
}

#if DEBUG
#Preview("General - light") {
    GeneralSettingsView(GeneralSettingsViewModelMock()).preferredColorScheme(.light)
}

#Preview("General - denied") {
    GeneralSettingsView(GeneralSettingsViewModelMock(notificationRow: NotificationRowPresentation(state: .denied)))
}

#Preview("General - runtime not ready") {
    GeneralSettingsView(GeneralSettingsViewModelMock(
        runtimeSetupState: .installationRequired(installedVersion: nil, requiredVersion: "1.0.0"),
        recoveryPresentation: StoreRecoveryPresentation(state: .idle, runtimeReady: false)
    ))
}

#Preview("General - incompatible store") {
    GeneralSettingsView(GeneralSettingsViewModelMock(
        recoveryPresentation: StoreRecoveryPresentation(state: .incompatible(
            .structuredRefusal(code: "state_incompatible", message: "Incompatible store.", data: [:])
        ))
    ))
}

#Preview("General - dark") {
    GeneralSettingsView(GeneralSettingsViewModelMock()).preferredColorScheme(.dark)
}

#Preview("Settings section") {
    SettingsSection("Behaviour") {
        SettingsFormRow(title: "Row with hint", hint: "A hint below the title.") { Button("Action") {} }
    }
    .padding(20)
    .frame(width: 560)
}

#Preview("Settings form row") {
    SettingsFormRow(title: "Theme", hint: "Also in the sidebar footer.") {
        Toggle("Theme", isOn: .constant(true)).toggleStyle(.switch).controlSize(.small).labelsHidden()
    }
    .padding(20)
    .frame(width: 560)
}

#Preview("Settings status row") {
    SettingsStatusRow(glyph: .done, title: "Ready", detail: "A long detail that wraps inside the label column beside the button.") {
        Button("Update") {}
    }
    .padding(20)
    .frame(width: 560)
}
#endif
