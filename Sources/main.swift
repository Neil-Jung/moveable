// Moveable — 현재 선택된(포커스된) 창을 키보드로 부드럽게 이동·크기 조절하는 메뉴바 앱.
//   ⌃ Control + ⌥ Option + ⇧ Shift + 방향키 : 창 이동
//   ⌥ Option + ⇧ Shift + 방향키            : 창 크기 조절 (왼쪽 위 꼭지점 고정)
//   ⌃ Control + ⌥ Option + 키              : 화면 배치
//       방향키 = 상하좌우 절반, D/F/G = 왼쪽·가운데·오른쪽 1/3,
//       U/I/J/K = 왼쪽 위·오른쪽 위·왼쪽 아래·오른쪽 아래 1/4, 1~4 = 왼쪽부터 세로 1/4

import AppKit
import ApplicationServices
import ServiceManagement

// MARK: - 상태 로그 (~/Library/Logs/Moveable.log)

func statusLog(_ msg: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Moveable.log")
    let line = "\(Date()) \(msg)\n"
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
    } else {
        try? line.write(to: url, atomically: true, encoding: .utf8)
    }
}

// MARK: - 설정

enum Prefs {
    static let speedKey = "speedPixelsPerSecond"
    static let resizeKey = "resizeEnabled"
    static let snapKey = "snapEnabled"
    static let speedOptions: [(String, Double)] = [
        ("느리게 (400 px/s)", 400),
        ("보통 (800 px/s)", 800),
        ("빠르게 (1400 px/s)", 1400),
        ("아주 빠르게 (2200 px/s)", 2200),
    ]
    static var speed: Double {
        get {
            let v = UserDefaults.standard.double(forKey: speedKey)
            return v > 0 ? v : 800
        }
        set { UserDefaults.standard.set(newValue, forKey: speedKey) }
    }
    /// ⌥⇧ + 방향키 크기 조절 사용 여부 (기본 켜짐)
    static var resizeEnabled: Bool {
        get { UserDefaults.standard.object(forKey: resizeKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: resizeKey) }
    }
    /// ⌃⌥ + 키 화면 배치 사용 여부 (기본 켜짐)
    static var snapEnabled: Bool {
        get { UserDefaults.standard.object(forKey: snapKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: snapKey) }
    }
}

// MARK: - 키 코드 / 모드

enum ArrowKey: Int64 {
    case left = 123, right = 124, down = 125, up = 126

    var vector: CGVector {
        switch self {
        case .left: return CGVector(dx: -1, dy: 0)
        case .right: return CGVector(dx: 1, dy: 0)
        case .up: return CGVector(dx: 0, dy: -1)    // AX 좌표계는 위쪽이 y 감소
        case .down: return CGVector(dx: 0, dy: 1)
        }
    }
}

enum Mode {
    case move     // ⌃⌥⇧
    case resize   // ⌥⇧

    var flags: CGEventFlags {
        switch self {
        case .move: return [.maskControl, .maskAlternate, .maskShift]
        case .resize: return [.maskAlternate, .maskShift]
        }
    }
}

let relevantFlags: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
let snapFlags: CGEventFlags = [.maskControl, .maskAlternate]

// MARK: - 화면 배치

/// 화면(메뉴 막대·Dock 제외)에서 차지할 영역. 0~1 비율, 왼쪽 위 기준.
enum SnapLayout {
    static func forKeyCode(_ code: Int64) -> CGRect? {
        let third = 1.0 / 3.0
        switch code {
        case 123: return CGRect(x: 0, y: 0, width: 0.5, height: 1)        // ← 왼쪽 절반
        case 124: return CGRect(x: 0.5, y: 0, width: 0.5, height: 1)      // → 오른쪽 절반
        case 126: return CGRect(x: 0, y: 0, width: 1, height: 0.5)        // ↑ 위쪽 절반
        case 125: return CGRect(x: 0, y: 0.5, width: 1, height: 0.5)      // ↓ 아래쪽 절반
        case 2:   return CGRect(x: 0, y: 0, width: third, height: 1)      // D 왼쪽 1/3
        case 3:   return CGRect(x: third, y: 0, width: third, height: 1)  // F 가운데 1/3
        case 5:   return CGRect(x: 2 * third, y: 0, width: third, height: 1) // G 오른쪽 1/3
        case 32:  return CGRect(x: 0, y: 0, width: 0.5, height: 0.5)      // U 왼쪽 위
        case 34:  return CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)    // I 오른쪽 위
        case 38:  return CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)    // J 왼쪽 아래
        case 40:  return CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)  // K 오른쪽 아래
        case 18:  return CGRect(x: 0, y: 0, width: 0.25, height: 1)       // 1
        case 19:  return CGRect(x: 0.25, y: 0, width: 0.25, height: 1)    // 2
        case 20:  return CGRect(x: 0.5, y: 0, width: 0.25, height: 1)     // 3
        case 21:  return CGRect(x: 0.75, y: 0, width: 0.25, height: 1)    // 4
        default:  return nil
        }
    }
}

enum WindowSnapper {
    /// AX 좌표계(왼쪽 위 원점, y 아래로 증가)로 바꾼 화면 영역
    private static func axRect(_ r: NSRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? r.maxY
        return CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    static func snap(_ fraction: CGRect) {
        guard let (app, win) = WindowMover.focusedWindow(),
              let pos = WindowMover.point(of: win, kAXPositionAttribute),
              let size = WindowMover.size(of: win) else { return }

        // 창 가운데가 있는 화면 기준
        let center = CGPoint(x: pos.x + size.width / 2, y: pos.y + size.height / 2)
        guard let screen = NSScreen.screens.first(where: { axRect($0.frame).contains(center) })
                ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let area = axRect(screen.visibleFrame)

        // 경계를 반올림해서 이웃한 배치끼리 틈이나 겹침이 없도록
        let x0 = (area.minX + fraction.minX * area.width).rounded()
        let x1 = (area.minX + fraction.maxX * area.width).rounded()
        let y0 = (area.minY + fraction.minY * area.height).rounded()
        let y1 = (area.minY + fraction.maxY * area.height).rounded()
        var origin = CGPoint(x: x0, y: y0)
        var target = CGSize(width: x1 - x0, height: y1 - y0)

        let restore = WindowMover.disableEnhancedUI(app)
        // 위치 → 크기 → 위치: 화면 가장자리에서 크기가 막히는 앱을 위해 위치를 한 번 더 맞춘다
        if let p = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, p)
        }
        if let s = AXValueCreate(.cgSize, &target) {
            AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, s)
        }
        if let p = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, p)
        }
        if restore {
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
    }
}

// MARK: - 창 이동 / 크기 조절 엔진

final class WindowMover {
    private var held = Set<ArrowKey>()
    private var timer: Timer?
    private var window: AXUIElement?
    private var appElement: AXUIElement?
    private var restoreEnhancedUI = false
    private var position = CGPoint.zero
    private var size = CGSize.zero
    private var lastTick: CFTimeInterval = 0
    private(set) var mode: Mode = .move

    var isActive: Bool { timer != nil }

    func press(_ key: ArrowKey, mode newMode: Mode) {
        if isActive && newMode != mode { releaseAll() }  // 도중에 모드가 바뀌면 새로 시작
        mode = newMode
        held.insert(key)
        if timer == nil { start() }
    }

    /// 이 키가 눌려 있던 키였으면 true
    @discardableResult
    func release(_ key: ArrowKey) -> Bool {
        guard held.remove(key) != nil else { return false }
        if held.isEmpty { stop() }
        return true
    }

    func releaseAll() {
        held.removeAll()
        stop()
    }

    private func start() {
        guard let (app, win) = Self.focusedWindow(),
              let pos = Self.point(of: win, kAXPositionAttribute),
              let sz = Self.size(of: win) else {
            held.removeAll()
            return
        }
        appElement = app
        window = win
        position = pos
        size = sz

        restoreEnhancedUI = Self.disableEnhancedUI(app)

        lastTick = CACurrentMediaTime()
        let t = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        if restoreEnhancedUI, let app = appElement {
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        restoreEnhancedUI = false
        window = nil
        appElement = nil
    }

    private func tick() {
        guard let win = window else { return stop() }
        let now = CACurrentMediaTime()
        let dt = min(now - lastTick, 0.05)   // 한 프레임이 밀려도 크게 튀지 않도록
        lastTick = now

        var dx: CGFloat = 0, dy: CGFloat = 0
        for k in held { dx += k.vector.dx; dy += k.vector.dy }
        let len = (dx * dx + dy * dy).squareRoot()
        guard len > 0 else { return }       // 좌+우 동시 등 상쇄
        let step = CGFloat(Prefs.speed * dt) / len

        switch mode {
        case .move:
            position.x += dx * step
            position.y += dy * step
            var p = CGPoint(x: position.x.rounded(), y: position.y.rounded())
            guard let v = AXValueCreate(.cgPoint, &p),
                  AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, v) == .success else {
                return releaseAll()
            }

        case .resize:
            // 왼쪽 위 꼭지점은 그대로, 오른쪽(→)·아래(↓)로 커지고 왼쪽(←)·위(↑)로 작아진다
            let requested = CGSize(width: max(1, size.width + dx * step),
                                   height: max(1, size.height + dy * step))
            var s = CGSize(width: requested.width.rounded(), height: requested.height.rounded())
            guard let v = AXValueCreate(.cgSize, &s),
                  AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, v) == .success else {
                return releaseAll()
            }
            size = requested
            // 앱이 최소/최대 크기로 막았으면 실제 크기를 따라가서, 반대로 누를 때 바로 반응하게 한다
            if let actual = Self.size(of: win) {
                if abs(actual.width - requested.width) > 24 { size.width = actual.width }
                if abs(actual.height - requested.height) > 24 { size.height = actual.height }
            }
        }
    }

    /// Chrome/Electron 등은 AXEnhancedUserInterface 가 켜져 있으면 창 이동이 애니메이션되어 버벅인다.
    /// 조작하는 동안만 잠시 끈다. 껐으면 true (나중에 다시 켜야 함).
    static func disableEnhancedUI(_ app: AXUIElement) -> Bool {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, "AXEnhancedUserInterface" as CFString, &value) == .success,
           let enabled = value as? Bool, enabled {
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse)
            return true
        }
        return false
    }

    static func focusedWindow() -> (AXUIElement, AXUIElement)? {
        guard let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let app = AXUIElementCreateApplication(front.processIdentifier)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
           let v = value, CFGetTypeID(v) == AXUIElementGetTypeID() {
            return (app, v as! AXUIElement)
        }
        if AXUIElementCopyAttributeValue(app, kAXMainWindowAttribute as CFString, &value) == .success,
           let v = value, CFGetTypeID(v) == AXUIElementGetTypeID() {
            return (app, v as! AXUIElement)
        }
        return nil
    }

    static func point(of win: AXUIElement, _ attr: String) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, attr as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero
        AXValueGetValue(v as! AXValue, .cgPoint, &p)
        return p
    }

    static func size(of win: AXUIElement) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &value) == .success,
              let v = value, CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
        var s = CGSize.zero
        AXValueGetValue(v as! AXValue, .cgSize, &s)
        return s
    }
}

// MARK: - 키보드 이벤트 탭

final class HotkeyTap {
    let mover: WindowMover
    private var tap: CFMachPort?
    /// 화면 배치로 가로챈 키 — 같은 키의 keyUp 도 앱에 보내지 않는다
    private var swallowedKeyUps = Set<Int64>()

    init(mover: WindowMover) { self.mover = mover }

    var isInstalled: Bool { tap != nil }

    func install() -> Bool {
        if tap != nil { return true }
        let mask = (1 << CGEventType.keyDown.rawValue)
                 | (1 << CGEventType.keyUp.rawValue)
                 | (1 << CGEventType.flagsChanged.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon in
                let me = Unmanaged<HotkeyTap>.fromOpaque(refcon!).takeUnretainedValue()
                return me.handle(type: type, event: event)
            },
            userInfo: refcon
        ) else { return false }

        tap = port
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            mover.releaseAll()
            return Unmanaged.passUnretained(event)

        case .flagsChanged:
            // 현재 모드의 수정키 중 하나라도 떼면 즉시 멈춤
            if mover.isActive && !event.flags.contains(mover.mode.flags) {
                mover.releaseAll()
            }
            return Unmanaged.passUnretained(event)

        case .keyDown, .keyUp:
            let code = event.getIntegerValueField(.keyboardEventKeycode)
            let flags = event.flags.intersection(relevantFlags)

            // ⌃⌥ + 키: 화면 배치
            if type == .keyDown, flags == snapFlags, Prefs.snapEnabled,
               let layout = SnapLayout.forKeyCode(code) {
                swallowedKeyUps.insert(code)
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                    mover.releaseAll()
                    // 이벤트 탭 안에서 오래 걸리지 않도록 바로 다음 차례에 처리
                    DispatchQueue.main.async { WindowSnapper.snap(layout) }
                }
                return nil
            }
            if type == .keyUp, swallowedKeyUps.remove(code) != nil {
                return nil
            }

            guard let key = ArrowKey(rawValue: code) else { return Unmanaged.passUnretained(event) }

            if type == .keyDown {
                let mode: Mode
                if flags == Mode.move.flags {
                    mode = .move
                } else if flags == Mode.resize.flags && Prefs.resizeEnabled {
                    mode = .resize
                } else {
                    return Unmanaged.passUnretained(event)
                }
                if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                    mover.press(key, mode: mode)
                }
                return nil  // 단축키는 앱으로 전달하지 않음
            } else {
                return mover.release(key) ? nil : Unmanaged.passUnretained(event)
            }

        default:
            return Unmanaged.passUnretained(event)
        }
    }
}

// MARK: - 앱 / 메뉴바

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let mover = WindowMover()
    private lazy var hotkeys = HotkeyTap(mover: mover)
    private var statusItem: NSStatusItem!
    private var statusLine: NSMenuItem!
    private var permissionTimer: Timer?

    private let loginTag = 100
    private let resizeTag = 101
    private let snapTag = 102

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "arrow.up.and.down.and.arrow.left.and.right",
                                   accessibilityDescription: "Moveable")
        }
        buildMenu()
        ensurePermissionAndInstall(prompt: true)
    }

    private func buildMenu() {
        let menu = NSMenu()

        statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        for text in ["⌃⌥⇧ + 방향키: 선택된 창 이동",
                     "⌥⇧ + 방향키: 창 크기 조절 (왼쪽 위 고정)"] {
            let hint = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            hint.isEnabled = false
            menu.addItem(hint)
        }

        // 화면 배치 단축키 안내 (하위 메뉴)
        let layouts = NSMenuItem(title: "⌃⌥ + 키: 화면 배치", action: nil, keyEquivalent: "")
        let layoutMenu = NSMenu()
        for text in ["⌃⌥ + ← → ↑ ↓   왼쪽 · 오른쪽 · 위 · 아래 절반",
                     "⌃⌥ + D F G   왼쪽 · 가운데 · 오른쪽 1/3",
                     "⌃⌥ + U I   왼쪽 위 · 오른쪽 위 1/4",
                     "⌃⌥ + J K   왼쪽 아래 · 오른쪽 아래 1/4",
                     "⌃⌥ + 1 2 3 4   왼쪽부터 세로 1/4"] {
            let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            item.isEnabled = false
            layoutMenu.addItem(item)
        }
        layouts.submenu = layoutMenu
        menu.addItem(layouts)
        menu.addItem(.separator())

        let speedHeader = NSMenuItem(title: "속도", action: nil, keyEquivalent: "")
        speedHeader.isEnabled = false
        menu.addItem(speedHeader)
        for (title, value) in Prefs.speedOptions {
            let item = NSMenuItem(title: title, action: #selector(selectSpeed(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = value
            item.indentationLevel = 1
            menu.addItem(item)
        }
        menu.addItem(.separator())

        let resize = NSMenuItem(title: "크기 조절 단축키 사용 (⌥⇧ + 방향키)",
                                action: #selector(toggleResize(_:)), keyEquivalent: "")
        resize.target = self
        resize.tag = resizeTag
        menu.addItem(resize)

        let snap = NSMenuItem(title: "화면 배치 단축키 사용 (⌃⌥ + 키)",
                              action: #selector(toggleSnap(_:)), keyEquivalent: "")
        snap.target = self
        snap.tag = snapTag
        menu.addItem(snap)

        let login = NSMenuItem(title: "로그인 시 자동 실행", action: #selector(toggleLogin(_:)), keyEquivalent: "")
        login.target = self
        login.tag = loginTag
        menu.addItem(login)

        let ax = NSMenuItem(title: "손쉬운 사용 설정 열기…", action: #selector(openAccessibility), keyEquivalent: "")
        ax.target = self
        menu.addItem(ax)
        menu.addItem(.separator())

        let quit = NSMenuItem(title: "Moveable 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)

        menu.delegate = self
        statusItem.menu = menu
        refreshMenu()
    }

    fileprivate func refreshMenu() {
        guard let menu = statusItem.menu else { return }
        statusLine.title = hotkeys.isInstalled ? "● 동작 중" : "○ 손쉬운 사용 권한 필요"
        for item in menu.items {
            if let v = item.representedObject as? Double {
                item.state = (v == Prefs.speed) ? .on : .off
            }
            if item.tag == loginTag {
                item.state = SMAppService.mainApp.status == .enabled ? .on : .off
            }
            if item.tag == resizeTag {
                item.state = Prefs.resizeEnabled ? .on : .off
            }
            if item.tag == snapTag {
                item.state = Prefs.snapEnabled ? .on : .off
            }
        }
    }

    private func ensurePermissionAndInstall(prompt: Bool) {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        if AXIsProcessTrustedWithOptions(opts), hotkeys.install() {
            statusLog("hotkey tap installed (permission OK)")
            permissionTimer?.invalidate()
            permissionTimer = nil
            refreshMenu()
            return
        }
        if prompt { statusLog("waiting for Accessibility permission") }
        refreshMenu()
        // 권한이 허용될 때까지 1초마다 다시 확인
        if permissionTimer == nil {
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                self?.ensurePermissionAndInstall(prompt: false)
            }
        }
    }

    @objc private func toggleSnap(_ sender: NSMenuItem) {
        Prefs.snapEnabled.toggle()
        refreshMenu()
    }

    @objc private func selectSpeed(_ sender: NSMenuItem) {
        if let v = sender.representedObject as? Double { Prefs.speed = v }
        refreshMenu()
    }

    @objc private func toggleResize(_ sender: NSMenuItem) {
        Prefs.resizeEnabled.toggle()
        refreshMenu()
    }

    @objc private func toggleLogin(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "로그인 항목 설정 실패"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        refreshMenu()
    }

    @objc private func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) { refreshMenu() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
