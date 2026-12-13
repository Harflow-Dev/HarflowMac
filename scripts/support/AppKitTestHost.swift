import AppKit
import Darwin
import Testing

// MARK: - ExceptionTerminationEvidence

/// Set immediately before the deliberate raise and read from the signal handler: an unrelated
/// SIGABRT or SIGTRAP during the self-test must not print the identity line. `sig_atomic_t`
/// is the type the C standard guarantees is safe to read and write from a signal handler.
private nonisolated(unsafe) var exceptionSelfTestDeliberatelyRaised: sig_atomic_t = 0

/// Post-raise evidence for the exception self-test. With `NSApplicationCrashOnExceptions`
/// registered, the ObjC exception handler terminates through a hardware trap and never runs
/// the uncaught-exception handler, so nothing else would print the identity: this bounded
/// signal handler writes the pre-encoded `APPKIT_EXCEPTION` line — the exact format of the
/// uncaught handler below, carrying the same constant exception name and self-test reason as
/// the raise in `runExceptionSelfTest` — to stderr with async-signal-safe `write`, then
/// restores the default disposition and re-raises, so the process still dies by signal. The
/// line is only written for the deliberate raise (the flag set immediately beforehand); an
/// unrelated trap still restores SIG_DFL and re-raises, but without the identity, so the
/// runner rejects it. The line is a compile-time literal because a signal handler may not
/// allocate or call into Swift runtime code; keep the name and reason in sync with
/// `runExceptionSelfTest`.
private func exceptionSelfTestTerminationHandler(_ signalNumber: CInt) {
    if exceptionSelfTestDeliberatelyRaised != 0 {
        let line: StaticString = "APPKIT_EXCEPTION name=NSInvalidArgumentException reason=AppKitTestHost exception self-test\n"
        _ = write(2, UnsafeRawPointer(line.utf8Start), line.utf8CodeUnitCount)
    }
    signal(signalNumber, SIG_DFL)
    raise(signalNumber)
}

// MARK: - Host defaults

/// The two settings that disable state restoration, applied through the volatile argument domain.
/// That domain outranks every persistent domain and is never written to disk, so the host leaves
/// no `dev.harflow.testhost.<id>.plist` behind in the real Preferences folder (the scratch HOME
/// does not redirect cfprefsd).
private let hostDefaultsOverrides: [(key: String, value: Bool)] = [
    ("ApplePersistenceIgnoreState", true),
    ("NSQuitAlwaysKeepsWindows", false)
]

/// Merges the overrides into the existing argument domain; never replaces it.
private func applyHostDefaultsOverrides() {
    let defaults = UserDefaults.standard
    var domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    for override in hostDefaultsOverrides {
        domain[override.key] = override.value
    }
    defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
}

/// The first effective value that differs from the override, or nil when all hold.
private func effectiveDefaultsProblem() -> String? {
    let defaults = UserDefaults.standard
    for override in hostDefaultsOverrides {
        let effective = defaults.object(forKey: override.key) as? Bool
        if effective != override.value {
            return "\(override.key) is \(effective.map(String.init(describing:)) ?? "unset"), expected \(override.value)"
        }
    }
    return nil
}

/// Verifies the NSUserDefaults layer at the end of a run: the effective overrides still hold and the
/// host's own persistent domain is empty or nil. Prints the single receipt line the runner requires
/// on stderr, or a distinct failure line, and returns whether the host may exit successfully. AppKit
/// reads that bypass NSUserDefaults are not covered by this check.
private func verifyHostDefaultsAtExit() -> Bool {
    func report(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }
    var clean = true
    if let problem = effectiveDefaultsProblem() {
        report("APPKIT_DEFAULTS effective=invalid \(problem)")
        clean = false
    }
    guard let identifier = Bundle.main.bundleIdentifier else {
        report("APPKIT_DEFAULTS persistent=unknown no bundle identifier")
        return false
    }
    if let domain = UserDefaults.standard.persistentDomain(forName: identifier), !domain.isEmpty {
        report("APPKIT_DEFAULTS persistent=non-empty keys=\(domain.keys.sorted().joined(separator: ","))")
        return false
    }
    guard clean else { return false }
    report("APPKIT_DEFAULTS persistent=empty")
    return true
}

// MARK: - Window frame constraining

/// Replaces `NSWindow.constrainFrameRect(_:to:)` with an implementation that keeps the requested
/// size and constrains only the position. Shared CI runners have small displays, and hosted tests
/// specify exact window sizes; AppKit otherwise clamps a titled window to the screen on
/// `orderFront`. The size limit is display-dependent environment, not product behaviour under test.
/// The position stays constrained the way AppKit does it: given a screen, the frame moves so its
/// top edge is at or below the top of that screen's `visibleFrame` and its left edge at or right of
/// its left edge (the screen is the one the frame overlaps most), so the title bar and toolbar remain
/// on screen and any overflow falls below the bottom. The frame is never shrunk. AppKit applies it when a window is ordered front;
/// later moves and resizes (`setFrame(_:display:)`, `setContentSize(_:)`, SwiftUI-driven growth) do not
/// go through it and are corrected by the move/resize observer installed here. Subclasses that do not
/// override the method inherit this implementation.
@MainActor
private func disableWindowFrameConstraining() {
    guard let method = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.constrainFrameRect(_:to:))) else {
        fail("NSWindow.constrainFrameRect(_:to:) not found")
    }
    let sizePreserving: @convention(block) (AnyObject, NSRect, NSScreen?) -> NSRect = { _, frame, screen in
        keptOnScreen(frame, fallback: screen)
    }
    method_setImplementation(method, imp_implementationWithBlock(sizePreserving))
    installWindowFrameCorrection()
}

/// The frame moved, never resized, so its top edge is at or below the top of the visible frame of the
/// screen it overlaps most (as `NSWindow.screen` reports it) and its left edge at or right of that
/// screen's left edge. The fallback is used when the frame overlaps no screen, and is the main screen
/// for the AppKit callback; without any screen the frame is returned unchanged.
private func keptOnScreen(_ frame: NSRect, fallback: NSScreen?) -> NSRect {
    func overlap(_ candidate: NSScreen) -> CGFloat {
        let shared = candidate.frame.intersection(frame)
        return shared.isNull ? 0 : shared.width * shared.height
    }
    let overlapping = NSScreen.screens.max { overlap($0) < overlap($1) }.flatMap { overlap($0) > 0 ? $0 : nil }
    guard let screen = overlapping ?? fallback ?? NSScreen.screens.first else { return frame }
    let visible = screen.visibleFrame
    var constrained = frame
    constrained.origin.y = min(frame.origin.y, visible.maxY - frame.height)
    constrained.origin.x = max(frame.origin.x, visible.minX)
    return constrained
}

/// Later `setFrame(_:display:)`, `setContentSize(_:)` and SwiftUI-driven resizes (a toolbar growing the
/// window) bypass `constrainFrameRect`, and on a small display can leave a titled window entirely above
/// the screen, where its accessibility tree is empty. After every move or resize, a visible titled
/// window outside the position rule is moved back with `setFrameOrigin`; the size is never changed.
/// Untitled windows (popovers, menus, panels) and invisible windows are left alone.
@MainActor
private func installWindowFrameCorrection() {
    var correcting = false
    let correct: @Sendable (Notification) -> Void = { notification in
        MainActor.assumeIsolated {
            guard !correcting, let window = notification.object as? NSWindow,
                  window.isVisible, window.styleMask.contains(.titled)
            else { return }
            let frame = window.frame
            let kept = keptOnScreen(frame, fallback: NSScreen.main ?? NSScreen.screens.first)
            guard abs(kept.origin.x - frame.origin.x) > 0.5 || abs(kept.origin.y - frame.origin.y) > 0.5 else { return }
            correcting = true
            window.setFrameOrigin(kept.origin)
            correcting = false
        }
    }
    for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main, using: correct)
    }
}

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("AppKit test host: \(message)\n".utf8))
    exit(1)
}

// MARK: - AppKitTestHostDelegate

@MainActor
private final class AppKitTestHostDelegate: NSObject, NSApplicationDelegate {
    private var fixtureWindow: NSWindow?

    func applicationDidFinishLaunching(_: Notification) {
        let arguments = CommandLine.arguments
        if arguments.count == 2, arguments[1] == "--activation-self-test" {
            runActivationSelfTest()
            return
        }
        if arguments.count == 2, arguments[1] == "--exception-self-test" {
            runExceptionSelfTest()
            return
        }
        guard arguments.count == 5 else {
            fail("expected bundle, Testing image, filter and event path")
        }
        guard dlopen(arguments[1], RTLD_NOW | RTLD_LOCAL) != nil else {
            fail(String(cString: dlerror()))
        }
        let testingImages = (0 ..< _dyld_image_count()).compactMap { index -> String? in
            guard let name = _dyld_get_image_name(index) else { return nil }
            let path = String(cString: name)
            return path.contains("/Testing.framework/") ? URL(fileURLWithPath: path).resolvingSymlinksInPath().path : nil
        }
        guard testingImages.count == 1,
              testingImages[0] == URL(fileURLWithPath: arguments[2]).resolvingSymlinksInPath().path
        else {
            fail("unexpected Testing images: \(testingImages)")
        }
        Task { @MainActor in
            var options = Testing.__CommandLineArguments_v0()
            options.parallel = false
            options.filter = [arguments[3]]
            options.eventStreamOutputPath = arguments[4]
            options.eventStreamSchemaVersion = "6.3.0"
            let code: CInt = await Testing.__swiftPMEntryPoint(passing: options)
            // After the entry point returns, on passing and failing runs alike: a leftover setting
            // fails the run even when every test passed.
            let defaultsClean = verifyHostDefaultsAtExit()
            fflush(nil)
            exit(code != 0 ? code : (defaultsClean ? 0 : 1))
        }
    }

    func applicationShouldSaveSecureApplicationState(_: NSApplication) -> Bool { false }

    func applicationShouldRestoreSecureApplicationState(_: NSApplication) -> Bool { false }

    private func runActivationSelfTest() {
        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 320, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isRestorable = false
        fixtureWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline, !(NSApp.isActive && window.isKeyWindow) {
                try? await Task.sleep(for: .milliseconds(20))
            }
            print("APPKIT_ACTIVATION active=\(NSApp.isActive) key=\(window.isKeyWindow)")
            let activated = NSApp.isActive && window.isKeyWindow
            let unconstrained = verifyWindowFrameIsUnconstrained()
            print("APPKIT_KEYBOARD fullKeyboardAccess=\(NSApp.isFullKeyboardAccessEnabled)")
            let defaultsClean = verifyHostDefaultsAtExit()
            fflush(nil)
            exit(activated && unconstrained && defaultsClean ? 0 : 1)
        }
    }

    /// Proves a titled window larger than the main screen keeps its requested content size after
    /// `orderFront` while its top edge stays within the screen's visible frame, and prints the `APPKIT_WINDOW_UNCONSTRAINED` receipt.
    /// `topOnScreen` also requires the above-screen move and resize probes to be corrected.
    private func verifyWindowFrameIsUnconstrained() -> Bool {
        // The window is created at the origin, so size it from the screen at the origin (the primary one).
        let screen = NSScreen.screens.first?.frame.size ?? NSSize(width: 1024, height: 768)
        let requested = NSSize(width: screen.width + 300, height: screen.height + 200)
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: 0, y: 0), size: requested),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        let actual = window.contentView?.bounds.size ?? .zero
        let ok = actual == requested
        var topOnScreen = window.screen.map { window.frame.maxY <= $0.visibleFrame.maxY + 0.5 } ?? false
        window.close()
        topOnScreen = topOnScreen && verifyAboveScreenWindowIsCorrected()
        func text(_ size: NSSize) -> String { "\(Int(size.width))x\(Int(size.height))" }
        print("APPKIT_WINDOW_UNCONSTRAINED ok=\(ok) topOnScreen=\(topOnScreen) requested=\(text(requested)) actual=\(text(actual))")
        return ok && topOnScreen
    }

    /// Proves a visible titled window moved or resized so it lies completely above every display is
    /// brought back by the move/resize observer, and that the correction never changes its size.
    private func verifyAboveScreenWindowIsCorrected() -> Bool {
        guard let first = NSScreen.screens.first else { return false }
        let top = NSScreen.screens.map(\.visibleFrame.maxY).max() ?? first.visibleFrame.maxY
        let probe = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        probe.isRestorable = false
        probe.isReleasedWhenClosed = false
        defer { probe.close() }
        probe.orderFront(nil)
        func onScreen() -> Bool {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            guard let screen = probe.screen else { return false }
            return probe.frame.maxY <= screen.visibleFrame.maxY + 0.5
        }
        probe.setFrameOrigin(NSPoint(x: first.visibleFrame.minX, y: top + 12))
        let moved = onScreen()
        let requested = probe.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 480, height: 300)).size
        var frame = probe.frame
        frame.size = requested
        frame.origin.y = top + 12
        probe.setFrame(frame, display: false)
        let resized = onScreen() && probe.frame.size == requested
        return moved && resized
    }

    /// An ObjC exception raised inside a main-actor Task must terminate the host abnormally
    /// with the post-raise identity on stderr — and with no crash dialog. The system crash
    /// reporter raises its "quit unexpectedly" dialog (owned by UserNotificationCenter) for an
    /// app that owned the foreground, and while that dialog is up it owns the foreground, so
    /// every later hosted test fails its key-and-active precondition (the run 4-6 harness
    /// failure). Dropping to the prohibited activation policy first means the app never owned
    /// the foreground, so no dialog is raised; the crash log is still written and the process
    /// still dies by the same trap.
    ///
    /// The registered `NSApplicationCrashOnExceptions` default makes the event loop's exception
    /// handler terminate through a trap instead of swallowing the raise and corrupting the
    /// Swift Testing executor state (the #45 host crash signature) — and because the trap
    /// bypasses the uncaught-exception handler, the bounded signal handler installed here
    /// prints the identity line itself. The pre-raise breadcrumb deliberately carries no
    /// reason: only the post-raise `APPKIT_EXCEPTION` line (uncaught handler or signal
    /// handler) or AppKit's terminating text proves the exception actually unwound. The
    /// watchdog uses a distinct exit code (3) so a swallowed exception can never masquerade
    /// as a crash.
    private func runExceptionSelfTest() {
        let reason = "AppKitTestHost exception self-test"
        NSApp.setActivationPolicy(.prohibited)
        for signalNumber in [SIGTRAP, SIGILL, SIGABRT, SIGBUS] {
            signal(signalNumber, exceptionSelfTestTerminationHandler)
        }
        NSSetUncaughtExceptionHandler { exception in
            FileHandle.standardError.write(Data(
                "APPKIT_EXCEPTION name=\(exception.name.rawValue) reason=\(exception.reason ?? "")\n".utf8
            ))
            fflush(nil)
        }
        FileHandle.standardError.write(Data("APPKIT_EXCEPTION_RAISING\n".utf8))
        fflush(nil)
        Task { @MainActor in
            exceptionSelfTestDeliberatelyRaised = 1
            NSException(name: NSExceptionName.invalidArgumentException, reason: reason).raise()
        }
        Task { @MainActor in
            // The raise must terminate the process; a swallowed exception fails deterministically.
            try? await Task.sleep(for: .seconds(10))
            FileHandle.standardError.write(Data("AppKit test host: exception self-test did not terminate\n".utf8))
            fflush(nil)
            exit(3)
        }
    }
}

// MARK: - AppKitTestHost

@main
private struct AppKitTestHost {
    @MainActor
    static func main() {
        // Registered before NSApplication.shared: any ObjC exception the event loop catches in
        // a hosted test terminates the process immediately with its own backtrace instead of
        // corrupting the async executor state and crashing later elsewhere.
        UserDefaults.standard.register(defaults: ["NSApplicationCrashOnExceptions": true])
        applyHostDefaultsOverrides()
        if let problem = effectiveDefaultsProblem() {
            fail("effective defaults differ from the host overrides: \(problem)")
        }
        let application = NSApplication.shared
        disableWindowFrameConstraining()
        application.setActivationPolicy(.regular)
        let delegate = AppKitTestHostDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
