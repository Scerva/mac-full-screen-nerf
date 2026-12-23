import Cocoa
import ApplicationServices
import ServiceManagement

// MARK: - AppDelegate

class AppDelegate: NSObject, NSApplicationDelegate {

    var statusItem: NSStatusItem!
    var eventTap: CFMachPort?
    var runLoopSource: CFRunLoopSource?
    var enabled = true
    var animateEnabled = true

    // pid -> windowID -> previous frame
    var snapshots: [pid_t: [CGWindowID: CGRect]] = [:]

    // Active animation for a window (only one at a time per window)
    var animations: [CGWindowID: WindowAnimator] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        buildMenu()
        checkAccessibility()
    }

    // MARK: Menu

    func buildMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = makeMenuBarIcon()
        statusItem.button?.title = ""

        let menu = NSMenu()
        menu.addItem(withTitle: "GreeNerf", action: nil, keyEquivalent: "")
        menu.addItem(.separator())

        let toggle = NSMenuItem(title: "Enabled", action: #selector(toggleEnabled), keyEquivalent: "")
        toggle.state = .on
        toggle.target = self
        menu.addItem(toggle)

        let animate = NSMenuItem(title: "Animate Resize", action: #selector(toggleAnimate), keyEquivalent: "")
        animate.state = .on
        animate.target = self
        menu.addItem(animate)

        let login = NSMenuItem(title: "Launch at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        menu.addItem(login)

        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        statusItem.menu = menu
    }

    @objc func toggleEnabled(_ sender: NSMenuItem) {
        enabled.toggle()
        sender.state = enabled ? .on : .off
    }

    @objc func toggleAnimate(_ sender: NSMenuItem) {
        animateEnabled.toggle()
        sender.state = animateEnabled ? .on : .off
    }

    @objc func toggleLogin(_ sender: NSMenuItem) {
        let isEnabled = SMAppService.mainApp.status == .enabled
        do {
            if isEnabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSAlert(error: error).runModal()
        }
        sender.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
    }

    // MARK: Accessibility permission

    func checkAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeRetainedValue() as String: false] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if trusted {
            installEventTap()
        } else {
            showAccessibilityAlert()
        }
    }

    func showAccessibilityAlert() {
        let alert = NSAlert()
        alert.messageText = "Accessibility Access Required"
        alert.informativeText = """
GreeNerf intercepts clicks on the green window button to maximise windows \
instead of entering full-screen mode.

To allow this, click "Open System Settings", then enable GreeNerf under \
Privacy & Security → Accessibility. Relaunch the app afterwards.
"""
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Quit")
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
            NSWorkspace.shared.open(url)
        }
        NSApp.terminate(nil)
    }

    // MARK: Event tap

    func installEventTap() {
        let mask: CGEventMask =
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { proxy, type, event, refcon -> Unmanaged<CGEvent>? in
                let delegate = Unmanaged<AppDelegate>.fromOpaque(refcon!).takeUnretainedValue()
                return delegate.handleEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.installEventTap() }
            return
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil, queue: nil
        ) { [weak self] _ in self?.reenableTapIfNeeded() }

        Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.reenableTapIfNeeded()
            self?.purgeDeadSnapshots()
        }
    }

    func reenableTapIfNeeded() {
        guard let tap = eventTap else { return }
        if !CGEvent.tapIsEnabled(tap: tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    func purgeDeadSnapshots() {
        let livePIDs = Set(NSWorkspace.shared.runningApplications.map { $0.processIdentifier })
        snapshots.keys.filter { !livePIDs.contains($0) }.forEach { snapshots.removeValue(forKey: $0) }
    }

    // MARK: Event handling

    var pendingSwallow = false

    func handleEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        guard enabled else { return Unmanaged.passRetained(event) }

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passRetained(event)
        }

        if event.flags.contains(.maskAlternate) {
            pendingSwallow = false
            return Unmanaged.passRetained(event)
        }

        let location = event.location

        if type == .leftMouseDown {
            if isGreenButton(at: location) {
                pendingSwallow = true
                return nil
            } else {
                pendingSwallow = false
            }
        } else if type == .leftMouseUp {
            if pendingSwallow {
                pendingSwallow = false
                handleGreenButtonClick(at: location)
                return nil
            }
        }

        return Unmanaged.passRetained(event)
    }

    // MARK: AX hit-test

    func isGreenButton(at point: CGPoint) -> Bool {
        let element = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(element, 0.1)

        var hitElement: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(element, Float(point.x), Float(point.y), &hitElement)
        guard err == .success, let el = hitElement else { return false }

        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &subrole)
        if let sr = subrole as? String,
           sr == "AXFullScreenButton" || sr == "AXZoomButton" {
            if windowIsFullScreen(for: el) { return false }
            return true
        }
        return false
    }

    func windowIsFullScreen(for button: AXUIElement) -> Bool {
        var current: AXUIElement = button
        for _ in 0..<3 {
            var parent: CFTypeRef?
            if AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parent) == .success,
               let p = parent {
                current = (p as! AXUIElement)
            } else { break }
        }
        var val: CFTypeRef?
        if AXUIElementCopyAttributeValue(current, "AXFullScreen" as CFString, &val) == .success,
           let b = val as? Bool { return b }
        return false
    }

    // MARK: Maximise / restore

    func handleGreenButtonClick(at cgPoint: CGPoint) {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, 0.1)

        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(cgPoint.x), Float(cgPoint.y), &hitElement) == .success,
              let button = hitElement else { return }

        guard let window = windowAncestor(of: button) else { return }

        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)

        var windowIDRef: CFTypeRef?
        AXUIElementCopyAttributeValue(window, "_AXWindowID" as CFString, &windowIDRef)
        let windowID = (windowIDRef as? NSNumber).map { CGWindowID($0.intValue) } ?? 0

        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue)
        AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue)

        var currentOrigin = CGPoint.zero
        var currentSize = CGSize.zero
        if let pv = positionValue { AXValueGetValue(pv as! AXValue, .cgPoint, &currentOrigin) }
        if let sv = sizeValue     { AXValueGetValue(sv as! AXValue, .cgSize, &currentSize) }
        let currentFrame = CGRect(origin: currentOrigin, size: currentSize)

        guard let screen = screenForCGPoint(cgPoint) else { return }
        let visibleFrame = axFrameForScreen(screen)

        // Cancel any in-flight animation for this window
        animations[windowID]?.cancel()
        animations[windowID] = nil

        let targetFrame: CGRect
        if let saved = snapshots[pid]?[windowID] {
            snapshots[pid]!.removeValue(forKey: windowID)
            targetFrame = saved
        } else {
            if framesNearlyEqual(currentFrame, visibleFrame) { return }
            snapshots[pid, default: [:]][windowID] = currentFrame
            targetFrame = visibleFrame
        }

        if animateEnabled {
            let animator = WindowAnimator(window: window, from: currentFrame, to: targetFrame) { [weak self] in
                self?.animations[windowID] = nil
            }
            animations[windowID] = animator
            animator.start()
        } else {
            setWindow(window, frame: targetFrame)
        }
    }

    // MARK: Helpers

    func windowAncestor(of element: AXUIElement) -> AXUIElement? {
        var current = element
        for _ in 0..<10 {
            var roleRef: CFTypeRef?
            AXUIElementCopyAttributeValue(current, kAXRoleAttribute as CFString, &roleRef)
            if let role = roleRef as? String, role == kAXWindowRole as String {
                return current
            }
            var parentRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
               let p = parentRef {
                current = (p as! AXUIElement)
            } else {
                return nil
            }
        }
        return nil
    }

    func setWindow(_ window: AXUIElement, frame: CGRect) {
        var origin = frame.origin
        var size = frame.size
        if let pv = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, pv)
        }
        if let sv = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sv)
        }
    }

    // NSScreen.visibleFrame has y=0 at bottom of main screen.
    // AX position has y=0 at top of main screen.
    func axFrameForScreen(_ screen: NSScreen) -> CGRect {
        guard let mainScreen = NSScreen.screens.first else { return screen.visibleFrame }
        let mainH = mainScreen.frame.height
        let vf = screen.visibleFrame
        let axY = mainH - (vf.origin.y + vf.height)
        return CGRect(x: vf.origin.x, y: axY, width: vf.width, height: vf.height)
    }

    func screenForCGPoint(_ cgPoint: CGPoint) -> NSScreen? {
        guard let mainScreen = NSScreen.screens.first else { return nil }
        let mainH = mainScreen.frame.height
        let nsPoint = CGPoint(x: cgPoint.x, y: mainH - cgPoint.y)
        return NSScreen.screens.first { NSPointInRect(nsPoint, $0.frame) } ?? NSScreen.main
    }

    func framesNearlyEqual(_ a: CGRect, _ b: CGRect, threshold: CGFloat = 4) -> Bool {
        return abs(a.origin.x - b.origin.x) < threshold &&
               abs(a.origin.y - b.origin.y) < threshold &&
               abs(a.width  - b.width)  < threshold &&
               abs(a.height - b.height) < threshold
    }

    // MARK: Menu bar icon

    func makeMenuBarIcon() -> NSImage {
        let size: CGFloat = 18
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }

            // Draw in a 100-unit space then scale
            ctx.saveGState()
            let scale = size / 100.0
            ctx.scaleBy(x: scale, y: scale)
            // Flip Y (draw coords are y-up, our path is y-down)
            ctx.translateBy(x: 0, y: 100)
            ctx.scaleBy(x: 1, y: -1)

            let sw: CGFloat = 10  // stroke width in 100-unit space (scales to ~1.8pt)

            // Pinched circle, Option C, rotated 45° — same math as gen_icon.swift
            let cx: CGFloat = 50, cy: CGFloat = 50
            let c = CGFloat(0.70710678)
            func r(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: cx + (x-cx)*c - (y-cy)*c, y: cy + (x-cx)*c + (y-cy)*c)
            }
            let path = CGMutablePath()
            path.move(to: r(50,8))
            path.addCurve(to: r(90,50), control1: r(80,8),  control2: r(96,24))
            path.addCurve(to: r(50,92), control1: r(96,76), control2: r(80,92))
            path.addCurve(to: r(10,50), control1: r(20,92), control2: r(4,76))
            path.addCurve(to: r(50,8),  control1: r(4,24),  control2: r(20,8))
            path.closeSubpath()

            ctx.setLineWidth(sw)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.addPath(path)
            ctx.strokePath()

            // Diagonal line top-left → bottom-right
            ctx.move(to: CGPoint(x: 29, y: 29))
            ctx.addLine(to: CGPoint(x: 71, y: 71))
            ctx.strokePath()

            ctx.restoreGState()
            return true
        }
        // Template image: macOS recolours it for dark/light mode automatically
        image.isTemplate = true
        return image
    }
}

// MARK: - WindowAnimator

final class WindowAnimator {
    private let window: AXUIElement
    private let from: CGRect
    private let to: CGRect
    private let duration: TimeInterval = 0.22
    private var timer: Timer?
    private var startTime: CFTimeInterval = 0
    private let completion: () -> Void

    init(window: AXUIElement, from: CGRect, to: CGRect, completion: @escaping () -> Void) {
        self.window = window
        self.from = from
        self.to = to
        self.completion = completion
    }

    func start() {
        startTime = CACurrentMediaTime()
        // ~60 fps via a RunLoop timer; CVDisplayLink would need manual retain juggling
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] t in
            self?.tick(t)
        }
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
    }

    private func tick(_ timer: Timer) {
        let elapsed = CACurrentMediaTime() - startTime
        let t = min(elapsed / duration, 1.0)
        let eased = easeInOut(CGFloat(t))

        setWindowFrame(CGRect(
            x:      lerp(from.origin.x, to.origin.x, eased),
            y:      lerp(from.origin.y, to.origin.y, eased),
            width:  lerp(from.width,    to.width,    eased),
            height: lerp(from.height,   to.height,   eased)
        ))

        if t >= 1.0 {
            timer.invalidate()
            self.timer = nil
            completion()
        }
    }

    private func setWindowFrame(_ frame: CGRect) {
        var origin = frame.origin
        var size = frame.size
        if let pv = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, pv)
        }
        if let sv = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sv)
        }
    }

    private func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat { a + (b - a) * t }

    // Cubic ease-in-out
    private func easeInOut(_ t: CGFloat) -> CGFloat {
        t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }
}
