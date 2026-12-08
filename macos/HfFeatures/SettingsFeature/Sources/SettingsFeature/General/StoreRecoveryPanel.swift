import HfUI
import SwiftUI

// MARK: - StoreRecoveryPanel

/// The Task store row. Inline exact-operation confirmation is cancelled when the Settings view disappears.
struct StoreRecoveryPanel: View {
    let model: StoreRecoveryPresentation
    let inspect: () -> Void
    let request: () -> Void
    let cancel: () -> Void
    let confirm: () -> Void
    let reveal: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.detailGap) {
            SettingsFormRow(title: model.title, glyph: model.glyph) { controls }
            if let message = model.message { messageText(message).textSelection(.enabled) }
            ForEach(model.rows, id: \.label) { detail($0.label, $0.value) }
            if model.showsArchivalWarning {
                messageText("Previous task history will be archived, not imported. "
                    + "Recovery checks cooperative ownership; close sessions using this store first. "
                    + "The backup is archival history, not an automatic restore.")
            }
            if model.showsInterruptedNote {
                messageText(StoreRecoveryPresentation.interruptedNote)
            }
        }
        .opacity(model.inspectEnabled ? 1 : 0.55)
        .accessibilityElement(children: .contain)
    }

    /// The message style: 13 pt, secondary colour, 20 pt lines.
    private func messageText(_ text: String) -> some View {
        Text(text)
            .font(.hf(.body))
            .lineSpacing(SettingsLayout.lineSpacing(SettingsLayout.messageLine, for: .body))
            .foregroundStyle(Color.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var controls: some View {
        HStack {
            if model.canInspect {
                Button("Inspect task store", action: inspect)
                    .disabled(!model.inspectEnabled)
                    .accessibilityIdentifier("state-recovery-inspect")
            }
            if let title = model.requestTitle {
                Button(title, action: request).accessibilityIdentifier("state-recovery-request")
            }
            if model.confirming {
                Button("Cancel", action: cancel).accessibilityIdentifier("state-recovery-cancel")
                Button(model.confirmationTitle, role: .destructive, action: confirm)
                    .accessibilityIdentifier("state-recovery-confirm")
            }
            if model.offersReveal {
                Button("Show backup in Finder", action: reveal).accessibilityIdentifier("state-recovery-reveal")
            }
        }
    }

    private func detail(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: SettingsLayout.detailLabelGap) {
            Text(label).font(.hf(.secondary)).foregroundStyle(Color.tertiaryText)
            Text(value)
                .font(.hf(.secondary, design: .monospaced))
                .foregroundStyle(Color.primaryText)
                .textSelection(.enabled)
        }
    }
}

#if DEBUG
#Preview("Task store inspection") {
    StoreRecoveryPanel(model: StoreRecoveryPresentation(state: .idle), inspect: {}, request: {}, cancel: {}, confirm: {}, reveal: {})
        .padding()
        .frame(width: 560)
}
#endif
