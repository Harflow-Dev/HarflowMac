//
//  MessageBoxView.swift
//  MainWindowFeature
//
//  Ported from the app target's `TaskDetailView.swift` (`MessageBox`). The submit decision (which
//  action is eligible, and whether the field clears) lives in `TaskDetailVM.submitMessage(_:)` —
//  this component only owns its own text field, per the screen shape's "components may hold local
//  @State" allowance. A caller that must keep the draft across navigation passes `text`, an external binding
//  (the standalone task's `TaskDraftStore`); without it the draft stays in local @State, as before.
//

import HfUI
import MonitorCore
import SwiftUI

// MARK: - MessageBoxDisabledReason

/// Why the composer cannot take a message right now, and the copy that explains it (settled plan
/// D7). Kept apart from the view so each reason is a plain, testable mapping.
enum MessageBoxDisabledReason: Equatable {
    /// The run was not started with live input, so nothing can be queued into it.
    case notLiveInput
    /// A person took the session over in Terminal, which now owns the conversation.
    case takenOver
    /// The workflow run owning this lane was cancelled; the engine settles anything sent into it as undeliverable.
    case runCancelled
    case runCompleted
    case runCancelling
    /// A finished task with no session id to resume.
    case noSession
    /// Running with live input but not accepting messages for another reason.
    case other

    /// The disabled field's text.
    var text: String {
        switch self {
        case .notLiveInput: "Messages are off — this task wasn't started with live input"
        case .takenOver: "Messages are off — you took this task over in Terminal"
        case .runCancelled: "Messages are off — this run was cancelled"
        case .runCompleted: "Messages are off — this run is complete"
        case .runCancelling: "Messages are off — this run is cancelling"
        case .noSession: "This task has no session to continue."
        case .other: "Messages are unavailable right now."
        }
    }

    /// Whether the field shows a lock icon: the "Messages are off" reasons.
    var showsLock: Bool { self == .notLiveInput || self == .takenOver || self == .runCancelled || self == .runCompleted || self == .runCancelling }

    /// The reason a task cannot take Send or Continue. Taken over wins over not-live-input, since it
    /// is the more specific explanation for a run a person is now driving.
    static func reason(for task: TaskInfo) -> MessageBoxDisabledReason {
        if task.status.isRunning {
            if task.takenOver { return .takenOver }
            return task.liveInput ? .other : .notLiveInput
        }
        return .noSession
    }
}

// MARK: - MessageBoxModel

/// Presentation data for the message box: whether Send/Continue is eligible right now, and the
/// exact copy for each state.
struct MessageBoxModel {
    let canSend: Bool
    let canContinue: Bool
    let isBusy: Bool
    let label: String
    let hint: String
    let placeholder: String
    let buttonLabel: String
    /// Show the lock icon and `placeholder` in place of the text field.
    var isLocked = false
    var isStopping = false
    var showsSendNow = true
    /// Optional task-level Stop action, rendered only by the transcript composer.
    var stopAction: (@MainActor () -> Void)?

    /// Allows retaining an editable draft while submission waits for current status authority.
    var allowsDraftEditing = false
    /// Current standalone running state, independent of messaging capability.
    var isRunning = false
    /// Standalone Stop can return focus only after its own cancelled sheet dismisses.
    var stopWithFocusAction: (@MainActor (@escaping @MainActor () -> Void) -> Void)?
    /// The field's accessibility label when it differs from the placeholder ("Message Codex"). `nil` keeps the placeholder.
    var fieldAccessibilityLabel: String?
    /// The send button's accessibility label when it differs from `buttonLabel` ("Send to Codex").
    var sendAccessibilityLabel: String?
    var canEditDraft: Bool { canSend || canContinue || allowsDraftEditing }

    /// The printed hint under an enabled composer: the guaranteed shortcut, after the model's hint when it has one.
    var printedHint: String { hint.isEmpty ? "⌘↩ to send" : hint + " · ⌘↩ to send" }

    static let disabled = MessageBoxModel(
        canSend: false, canContinue: false, isBusy: false,
        label: "Messages", hint: "", placeholder: MessageBoxDisabledReason.noSession.text, buttonLabel: "Continue"
    )
}

// MARK: - MessageBoxTrailingMode

enum MessageBoxTrailingMode: Equatable {
    case send, stop, stopping

    var title: String {
        switch self {
        case .send: "Send"
        case .stop: "Stop task"
        case .stopping: "Stopping…"
        }
    }
}

// MARK: - MessageBoxStyle

/// The composer's presentation. `.standard` is the glass capsule every surface had before the task screen's
/// metrics and the default everywhere; `.transcript` applies `TaskScreenStyle.Composer` and `ComposerWrapper`
/// and is requested only by the standalone task and Group mounts of the task detail.
enum MessageBoxStyle: Equatable {
    case standard
    case transcript
    /// The Parallel lane's composer (`.hd-composer` in `.hd-lane__foot`): the transcript surface in one row of a
    /// field and a 28 pt send button, padding 8/8/8/12. It never draws Send now, a printed hint, Stop, the wrapper
    /// padding or the 696 cap; lanes queue only.
    case lane

    /// The transcript composer's "Send now" size (13 pt); not part of `TaskScreenStyle.Composer`.
    static let sendNowSize: CGFloat = 13
    /// The transcript composer's printed hint size (12 pt); not part of `TaskScreenStyle.Composer`.
    static let hintSize: CGFloat = 12
}

// MARK: - UndimmedButtonStyle

/// Returns the label as is. `.plain` dims a disabled button, which would blend the transcript send button's
/// disabled fill with the page; the transcript chooses every state's colours itself.
private struct UndimmedButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.7 : 1)
    }
}

// MARK: - MessageBoxView

/// "Message this task" while a live-input run is going; "Continue" (a resume) once it settled.
/// The redesign's composer (§3/§6.2). `.standard` is a rounded-18 Liquid Glass capsule with a circular
/// 32 pt `accentFill` send button; `.transcript` is the task screen's `.hd-composer` (an opaque surface with
/// a border, two shadow layers and a `TaskScreenStyle` send button). The submit decision and every guard stay
/// with the VM; this component still owns only its own text field. The printed hint is the guaranteed ⌘↩
/// shortcut the send button already declares — it must not imply a new key behavior.
///
/// The draft lives in local @State unless the caller passes `text`: then every read and write (typing, both submit
/// paths, the clear after an admitted send) goes through that binding and nothing is kept locally.
struct MessageBoxView: View {
    let model: MessageBoxModel
    var onSubmitNow: ((String) -> Bool)?
    var isCompact = false
    var compactWrapper = false
    var wrapperTopInset: CGFloat?
    /// `.standard` only: one inset for every side of the wrapper (the horizontal, top and bottom defaults otherwise). A
    /// `wrapperTopInset` still wins for the top, and `selectedTaskInspector` still draws no bottom inset.
    var wrapperInset: CGFloat?
    /// `.standard` only: a full-width divider above the wrapper's inset.
    var showsTopDivider = false
    /// `.standard` only: the padding between the glass box and its controls (12 on every side by default, 16 horizontal
    /// when not compact).
    var boxInsets: EdgeInsets?
    var selectedTaskInspector = false
    var style: MessageBoxStyle = .standard
    var isStandalone = false
    /// An external home for the draft; `nil` keeps it in local state.
    var text: Binding<String>?
    /// Typed callers finish only after receipt acceptance. Legacy callers retain Bool semantics.
    var onSubmitCompletion: ((String, Bool, @escaping (Bool) -> Void) -> Void)?
    var captureDraftClear: (() -> (() -> Void))?
    let onSubmit: (String) -> Bool
    @State private var localText = ""
    @State private var localEditRevision: UInt64 = 0
    @State private var isHoveringSend = false
    @FocusState private var fieldFocused: Bool
    @FocusState private var trailingFocused: Bool
    @State private var stopFocus = MessageBoxStopFocusHost()
    private var isEnabled: Bool { model.canSend || model.canContinue }
    private var draft: Binding<String> {
        text ?? Binding(get: { localText }, set: { value in
            guard value != localText else { return }
            localEditRevision &+= 1
            localText = value
        })
    }

    var body: some View {
        switch style {
        case .standard: standardBody
        case .transcript: transcriptBody
        case .lane: laneBody
        }
    }

    // MARK: Lane

    /// `.hd-composer` in a lane: padding `space-2 space-2 space-2 space-3`, one row, the field at least 24 pt tall
    /// (40 pt when locked) and a 28 pt send button, so the row is 44 pt (56 pt locked).
    private var laneBody: some View {
        HStack(spacing: TaskScreenStyle.Composer.gap) {
            laneField
            laneSendButton
        }
        .padding(.top, TaskScreenStyle.Scale.space2)
        .padding(.trailing, TaskScreenStyle.Scale.space2)
        .padding(.bottom, TaskScreenStyle.Scale.space2)
        .padding(.leading, TaskScreenStyle.Scale.space3)
        .background { TranscriptComposerSurface() }
    }

    static let laneSendSize: CGFloat = 28
    static let laneFieldMinHeight: CGFloat = 24
    static let laneLockedFieldMinHeight: CGFloat = 40

    @ViewBuilder private var laneField: some View {
        let composer = TaskScreenStyle.Composer.self
        if model.isLocked, !standaloneStopping {
            HStack(spacing: HfRadius.Metrics.spacing8) {
                Image(systemName: "lock.fill")
                    .foregroundStyle(TaskScreenStyle.Colors.textTertiary.color)
                    .accessibilityHidden(true)
                Text(model.placeholder)
            }
            .font(TaskScreenStyle.sans(size: composer.inputText.size))
            .foregroundStyle(TaskScreenStyle.Colors.textSecondary.color)
            .frame(maxWidth: .infinity, minHeight: Self.laneLockedFieldMinHeight, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            TextField("", text: draft, axis: .vertical)
                .focused($fieldFocused)
                .scrollChromeScope()
                .accessibilityLabel(model.fieldAccessibilityLabel ?? model.placeholder)
                .lineLimit(1 ... 6)
                .textFieldStyle(.plain)
                .font(TaskScreenStyle.sans(size: composer.inputText.size))
                .overlay(alignment: .leading) {
                    if draft.wrappedValue.isEmpty {
                        Text(model.placeholder)
                            .font(TaskScreenStyle.sans(size: composer.inputText.size))
                            .foregroundStyle(composer.placeholderColor.color)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .foregroundStyle(composer.inputColor.color)
                .disabled(!model.canEditDraft || standaloneStopping)
                .onSubmit(submit)
                .frame(minHeight: Self.laneFieldMinHeight)
        }
    }

    /// The 28 pt send circle; ⌘↩ binds only while the field is focused.
    @ViewBuilder private var laneSendButton: some View {
        let composer = TaskScreenStyle.Composer.self
        let fill = canSubmit ? (isHoveringSend ? composer.sendHoverFill : composer.sendFill) : composer.sendDisabledFill
        let button = Button(action: submit) {
            Image(systemName: "arrow.up")
                .font(.hf(.body, weight: .bold))
                .foregroundStyle((canSubmit ? composer.sendForeground : composer.sendDisabledForeground).color)
                .frame(width: Self.laneSendSize, height: Self.laneSendSize)
                .background(Circle().fill(fill.color))
                .contentShape(Circle())
        }
        .buttonStyle(UndimmedButtonStyle())
        .disabled(!canSubmit)
        .onHover { isHoveringSend = $0 }
        .help("\(model.buttonLabel) (⌘↩)")
        .accessibilityLabel(model.sendAccessibilityLabel ?? model.buttonLabel)
        if fieldFocused { button.keyboardShortcut(.return, modifiers: .command) } else { button }
    }

    @ViewBuilder private var standardBody: some View {
        let wrapped = VStack(alignment: .leading, spacing: HfRadius.Metrics.spacing8) {
            controls
            .padding(boxInsets ?? EdgeInsets(
                top: HfRadius.Metrics.spacing12, leading: isCompact ? HfRadius.Metrics.spacing12 : HfRadius.Metrics.spacing16,
                bottom: HfRadius.Metrics.spacing12, trailing: isCompact ? HfRadius.Metrics.spacing12 : HfRadius.Metrics.spacing16))
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: HfRadius.Metrics.composerCornerRadius))
            if isEnabled, !selectedTaskInspector {
                Text(model.printedHint)
                    .font(.hf(.caption))
                    .foregroundStyle(Color.tertiaryText)
                    .padding(.leading, HfRadius.Metrics.spacing16)
            }
        }
        .padding(.horizontal, wrapperInset ?? (isCompact ? HfRadius.Metrics.spacing8 : HfRadius.Metrics.spacing24))
        .padding(.top, wrapperTopInset ?? wrapperInset
            ?? (compactWrapper ? WorkflowCompactMetrics.compactWrapperTop : WorkflowCompactMetrics.regularWrapperTop))
        .padding(.bottom, selectedTaskInspector ? 0
            : (wrapperInset ?? (compactWrapper ? WorkflowCompactMetrics.compactWrapperBottom : WorkflowCompactMetrics.regularWrapperBottom)))
        if showsTopDivider {
            VStack(spacing: HfRadius.Metrics.zero) {
                Divider()
                wrapped
            }
        } else {
            wrapped
        }
    }

    /// `.hd-composer` inside its task-screen wrapper. The wrapper is clear so the page background shows.
    private var transcriptBody: some View {
        let composer = TaskScreenStyle.Composer.self
        let wrapper = TaskScreenStyle.ComposerWrapper.self
        return VStack(alignment: .leading, spacing: HfRadius.Metrics.spacing8) {
            controls
                .padding(.top, composer.paddingTop)
                .padding(.trailing, composer.paddingTrailing)
                .padding(.bottom, composer.paddingBottom)
                .padding(.leading, composer.paddingLeading)
                .background { TranscriptComposerSurface() }
            if isEnabled, !isStandalone || hasDraft, !standaloneStopping {
                TranscriptComposerHint(text: model.printedHint)
            }
        }
        .padding(.horizontal, wrapper.paddingHorizontal)
        .padding(.top, wrapperTopInset ?? wrapper.paddingTop)
        .padding(.bottom, wrapper.paddingBottom)
        .frame(maxWidth: wrapper.maxWidth)
        .frame(maxWidth: .infinity)
    }

    private var hasDraft: Bool { !draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var standaloneStopping: Bool { isStandalone && model.isStopping }
    private var usesStandaloneSlot: Bool { isStandalone && style == .transcript && (model.isRunning || model.isStopping) }
    var trailingMode: MessageBoxTrailingMode {
        guard usesStandaloneSlot else { return .send }
        if model.isStopping { return .stopping }
        if hasDraft, model.canEditDraft, !model.isLocked { return .send }
        if model.stopAction != nil { return .stop }
        return .send
    }

    private var canSubmit: Bool { isEnabled && !model.isBusy && hasDraft && !standaloneStopping }
    private var trailingEnabled: Bool { trailingMode == .stop ? !model.isBusy : trailingMode == .send && canSubmit }

    @ViewBuilder private var controls: some View {
        if isCompact {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: HfRadius.Metrics.spacing10) {
                    field.frame(minWidth: 120)
                    actions
                }
                VStack(alignment: .leading, spacing: HfRadius.Metrics.spacing8) {
                    field
                    HStack(spacing: HfRadius.Metrics.spacing10) {
                        Spacer(minLength: 0)
                        actions
                    }
                }
            }
        } else {
            HStack(spacing: HfRadius.Metrics.spacing10) {
                field
                actions
            }
        }
    }

    /// Standard splices the buttons into the caller's row; the transcript groups them `Composer.barGap` apart.
    @ViewBuilder private var actions: some View {
        switch style {
        case .standard: actionButtons
        case .transcript, .lane:
            HStack(spacing: TaskScreenStyle.Composer.barGap) { actionButtons }
        }
    }

    @ViewBuilder private var actionButtons: some View {
        if style == .transcript, !usesStandaloneSlot, let stopAction = model.stopAction {
            Button(action: stopAction) { Label(model.isStopping ? "Stopping…" : "Stop", systemImage: "stop.fill") }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isBusy || model.isStopping)
                .accessibilityIdentifier("task-composer.stop")
        }
        if model.showsSendNow, !standaloneStopping, !isStandalone || hasDraft, let onSubmitNow,
           !selectedTaskInspector || !draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sendNowButton(onSubmitNow)
        }
        sendButton.keyboardShortcut((!isCompact || fieldFocused) && trailingMode == .send ? KeyboardShortcut(.return, modifiers: .command) : nil)
    }

    @ViewBuilder
    private func sendNowButton(_ onSubmitNow: @escaping (String) -> Bool) -> some View {
        switch style {
        case .standard:
            Button("Send now") { submit(now: true, legacy: onSubmitNow) }
                .buttonStyle(.plain)
                .foregroundStyle(sendNowColor)
                .disabled(!canSubmit)
                .help("Ask for immediate delivery; an engine refusal keeps the message queued")
        case .transcript, .lane:
            Button("Send now") { submit(now: true, legacy: onSubmitNow) }
                .buttonStyle(UndimmedButtonStyle())
                .font(TaskScreenStyle.sans(size: MessageBoxStyle.sendNowSize))
                .foregroundStyle(sendNowColor)
                .disabled(!canSubmit)
                .help("Ask for immediate delivery; an engine refusal keeps the message queued")
        }
    }

    private var sendNowColor: Color {
        switch style {
        case .standard: canSubmit ? Color.primaryText : Color.tertiaryText
        case .transcript, .lane: (canSubmit ? TaskScreenStyle.Colors.text : TaskScreenStyle.Colors.textTertiary).color
        }
    }

    /// The send button: a circular `accentFill` button (§6.2) in the standard style, a `Composer.send*` circle in
    /// the transcript style. `buttonLabel` ("Send"/"Continue") is its tooltip and accessibility label in both, and
    /// the printed ⌘↩ hint matches the shortcut it declares.
    @ViewBuilder private var sendButton: some View {
        switch style {
        case .standard: standardSendButton
        case .transcript, .lane: transcriptSendButton
        }
    }

    private var transcriptSendButton: some View {
        let composer = TaskScreenStyle.Composer.self
        let fill = trailingEnabled
            ? (isHoveringSend ? composer.sendHoverFill : composer.sendFill)
            : composer.sendDisabledFill
        return Button(action: performTrailingAction) {
            Image(systemName: trailingMode == .send ? "arrow.up" : "stop.fill")
                .font(.hf(.body, weight: .bold))
                .foregroundStyle((trailingEnabled ? composer.sendForeground : composer.sendDisabledForeground).color)
                .frame(width: composer.sendSize, height: composer.sendSize)
                .background(Circle().fill(fill.color))
                .contentShape(Circle())
        }
        .buttonStyle(UndimmedButtonStyle())
        .disabled(!trailingEnabled)
        .focused($trailingFocused)
        .onHover { isHoveringSend = $0 }
        .help(trailingMode == .send ? "\(model.buttonLabel) (⌘↩)" : trailingMode.title)
        .accessibilityLabel(trailingMode == .send ? model.buttonLabel : trailingMode.title)
        .accessibilityIdentifier("task-composer.trailing-action")
        .background {
            if isStandalone {
                MessageBoxStopFocusAnchor(host: stopFocus, eligible: usesStandaloneSlot && trailingMode == .stop && trailingEnabled)
            }
        }
    }

    private func performTrailingAction() {
        guard trailingEnabled else { return }
        if trailingMode == .stop {
            if let stop = model.stopWithFocusAction {
                let restore = stopFocus.captureReturn()
                stop {
                    if restore() { trailingFocused = true }
                }
            } else { model.stopAction?() }
        } else { submit() }
    }

    private var standardSendButton: some View {
        Button(action: submit) {
            Image(systemName: "arrow.up")
                .font(.hf(.body, weight: .bold))
                .foregroundStyle(Color.onAccent)
                .frame(
                    width: HfRadius.Metrics.composerSendButtonSize,
                    height: HfRadius.Metrics.composerSendButtonSize
                )
                .background(Circle().fill(canSubmit ? Color.accentFill : Color.secondaryText.opacity(0.35)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!canSubmit)
        .help("\(model.buttonLabel) (⌘↩)")
        .accessibilityLabel(model.buttonLabel)
    }

    @ViewBuilder
    private var field: some View {
        switch style {
        case .standard: standardField
        case .transcript, .lane: transcriptField
        }
    }

    @ViewBuilder
    private var transcriptField: some View {
        let composer = TaskScreenStyle.Composer.self
        if model.isLocked, !standaloneStopping {
            HStack(spacing: HfRadius.Metrics.spacing8) {
                Image(systemName: "lock.fill").accessibilityHidden(true)
                Text(model.placeholder)
            }
            .font(TaskScreenStyle.sans(size: composer.inputText.size))
            .lineSpacing(TaskScreenStyle.lineSpacing(composer.inputText))
            .foregroundStyle(TaskScreenStyle.Colors.textSecondary.color)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, composer.inputPaddingVertical)
            .frame(minHeight: composer.inputMinHeight)
            .accessibilityElement(children: .combine)
        } else {
            // macOS ignores a `prompt:` foreground colour, so the placeholder is an overlay in
            // `Composer.placeholderColor`. The title is empty; VoiceOver gets the placeholder as the label.
            // No `.lineSpacing`: it has no effect on a vertical-axis `TextField` (measured 17 pt per line,
            // not the design's 22), a recorded deviation pending an editor swap.
            TextField("", text: draft, axis: .vertical)
                .focused($fieldFocused)
                .scrollChromeScope()
                .accessibilityLabel(model.placeholder)
                .accessibilityHint(model.hint)
                .lineLimit(1 ... 6)
                .textFieldStyle(.plain)
                .font(TaskScreenStyle.sans(size: composer.inputText.size))
                .overlay(alignment: .topLeading) {
                    if draft.wrappedValue.isEmpty {
                        Text(model.placeholder)
                            .font(TaskScreenStyle.sans(size: composer.inputText.size))
                            .foregroundStyle(composer.placeholderColor.color)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            .foregroundStyle(composer.inputColor.color)
            .disabled(!model.canEditDraft || standaloneStopping)
            .onSubmit(submit)
            .padding(.vertical, composer.inputPaddingVertical)
            .frame(minHeight: composer.inputMinHeight)
        }
    }

    @ViewBuilder
    private var standardField: some View {
        if model.isLocked, !standaloneStopping {
            HStack(spacing: HfRadius.Metrics.spacing8) {
                Image(systemName: "lock.fill").accessibilityHidden(true)
                Text(model.placeholder)
            }
            .font(.hf(.body))
            .foregroundStyle(Color.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, HfRadius.Metrics.spacing4)
            .accessibilityElement(children: .combine)
        } else {
            TextField(model.placeholder, text: draft, axis: .vertical)
                .focused($fieldFocused)
                // Bounded scope (§6.2): the multiline composer's own dedicated scroll view, when
                // one exists, carries thin overlay chrome; a field with none stays a quiet no-op,
                // and the shared field editor is never targeted. The outer pane is untouched.
                .scrollChromeScope()
                .accessibilityHint(model.hint)
                .lineLimit(1 ... 6)
                .textFieldStyle(.plain)
                .disabled(!model.canEditDraft || standaloneStopping)
                .onSubmit(submit)
                .padding(.vertical, HfRadius.Metrics.spacing4)
        }
    }

    private func submit() {
        submit(now: false, legacy: onSubmit)
    }

    private func submit(now: Bool, legacy: (String) -> Bool) {
        guard canSubmit else { return }
        guard let onSubmitCompletion else {
            if legacy(draft.wrappedValue) { draft.wrappedValue = "" }
            return
        }
        let revision = localEditRevision
        let clear = captureDraftClear?() ?? {
            guard text == nil, localEditRevision == revision else { return }
            localEditRevision &+= 1
            localText = ""
        }
        onSubmitCompletion(draft.wrappedValue, now) { accepted in
            if accepted { clear() }
        }
    }
}
