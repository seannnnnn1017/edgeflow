// Caps Lock (中/英) on the other computer.
//
// With macOS's "Use the Caps Lock key to switch to and from ABC" (usual with 注音), a tap on
// Caps Lock doesn't change the Caps Lock state, and Deskflow only forwards Caps Lock when
// that state changes, so the other computer never sees it. While the cursor is over there,
// Edgeflow takes the tap and sends a lone Shift instead: 新酷音 (Linux) and Microsoft 注音
// (Windows) switch 中/英 on Shift, as the Mac's own 注音 does.
//
// Deskflow catches keys at the front of the event chain and drops them while the cursor
// is on another computer, so this tap has to sit in front of Deskflow's: it's put back
// in front whenever Deskflow starts.

import AppKit
import Carbon.HIToolbox

final class CapsBridge {
    /// Whether the cursor is on a computer that uses Caps Lock for 中/英.
    var active: () -> Bool = { false }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var corePid: Int32 = -1
    private var lastFire = Date.distantPast
    private var timer: Timer?
    static let mark: Int64 = 0xEF0C

    func start(corePid: @escaping () -> Int32) {
        install()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            let p = corePid()
            if p != self.corePid {
                self.corePid = p
                // after Deskflow has set up its own tap
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.install() }
            }
        }
    }

    private func install() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false); CFMachPortInvalidate(tap) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil; source = nil
        let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                        eventsOfInterest: mask, callback: { _, type, event, info in
            let bridge = Unmanaged<CapsBridge>.fromOpaque(info!).takeUnretainedValue()
            return bridge.handle(type, event)
        }, userInfo: me) else { return }
        let s = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, t, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), s, .commonModes)
        CGEvent.tapEnable(tap: t, enable: true)
        tap = t; source = s
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .flagsChanged,
              event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_CapsLock),
              event.getIntegerValueField(.eventSourceUserData) != Self.mark,
              active() else { return Unmanaged.passUnretained(event) }
        // Caps Lock comes as one or two events per tap; act once
        if Date().timeIntervalSince(lastFire) > 0.3 {
            lastFire = Date()
            DispatchQueue.main.async { self.sendSwitchKey() }
        }
        return nil
    }

    /// A lone Shift tap, posted where Deskflow picks it up and forwards it. Ending on an
    /// empty modifier state also clears the Caps Lock flag the swallowed tap left behind.
    private func sendSwitchKey() {
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_RightShift), keyDown: down) else { return }
            e.type = .flagsChanged
            e.flags = down ? CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | 0x04) : []   // 0x04: right shift
            e.setIntegerValueField(.eventSourceUserData, value: Self.mark)
            e.post(tap: .cghidEventTap)
            if down { usleep(15_000) }
        }
    }
}
