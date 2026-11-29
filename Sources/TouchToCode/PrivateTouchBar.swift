import AppKit

/// The only private API in the app. Apple never shipped a public way for a background app to
/// show on the Touch Bar, so this uses the DFRFoundation functions and NSTouchBar class methods
/// that Touch Bar tools have relied on since macOS 10.14. Everything is looked up at runtime;
/// if something is missing, the call does nothing.
enum PrivateTouchBar {
    private static let dfr: UnsafeMutableRawPointer? =
        dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

    /// True when the needed NSTouchBar class methods exist (they do even on Macs without a
    /// Touch Bar, so this says nothing about the hardware).
    static var isAvailable: Bool {
        classResponds(NSTouchBar.self, "presentSystemModalTouchBar:systemTrayItemIdentifier:")
            || classResponds(NSTouchBar.self, "presentSystemModalTouchBar:placement:systemTrayItemIdentifier:")
    }

    // MARK: Control Strip

    /// Adds `item` to the Control Strip (the always-visible right side of the Touch Bar).
    static func addToControlStrip(_ item: NSTouchBarItem) {
        perform(NSTouchBarItem.self, "addSystemTrayItem:", item)
        setControlStripPresence(item.identifier, true)
    }

    static func removeFromControlStrip(_ item: NSTouchBarItem) {
        setControlStripPresence(item.identifier, false)
        perform(NSTouchBarItem.self, "removeSystemTrayItem:", item)
    }

    static func setControlStripPresence(_ id: NSTouchBarItem.Identifier, _ present: Bool) {
        guard let dfr, let sym = dlsym(dfr, "DFRElementSetControlStripPresenceForIdentifier") else { return }
        typealias Fn = @convention(c) (UnsafeRawPointer, ObjCBool) -> Void
        let fn = unsafeBitCast(sym, to: Fn.self)
        let name = id.rawValue as NSString
        withExtendedLifetime(name) { fn(Unmanaged.passUnretained(name).toOpaque(), ObjCBool(present)) }
    }

    /// Hides the system's own ✕ on our full bar; we draw our own.
    static func setSystemCloseBoxVisible(_ visible: Bool) {
        guard let dfr, let sym = dlsym(dfr, "DFRSystemModalShowsCloseBoxWhenFrontMost") else { return }
        typealias Fn = @convention(c) (ObjCBool) -> Void
        unsafeBitCast(sym, to: Fn.self)(ObjCBool(visible))
    }

    // MARK: Full-width bar

    static func present(_ bar: NSTouchBar, trayItem id: NSTouchBarItem.Identifier) {
        let cls: AnyClass = NSTouchBar.self
        let three = NSSelectorFromString("presentSystemModalTouchBar:placement:systemTrayItemIdentifier:")
        if let m = class_getClassMethod(cls, three) {
            typealias Fn = @convention(c) (AnyClass, Selector, NSTouchBar, Int64, NSString) -> Void
            unsafeBitCast(method_getImplementation(m), to: Fn.self)(cls, three, bar, 1, id.rawValue as NSString)
            return
        }
        let two = NSSelectorFromString("presentSystemModalTouchBar:systemTrayItemIdentifier:")
        if classResponds(cls, two.description) {
            _ = (cls as AnyObject).perform(two, with: bar, with: id.rawValue as NSString)
        }
    }

    /// Collapses the full bar back to the normal Touch Bar (our Control Strip item stays).
    static func minimize(_ bar: NSTouchBar) {
        perform(NSTouchBar.self, "minimizeSystemModalTouchBar:", bar)
    }

    static func dismiss(_ bar: NSTouchBar) {
        perform(NSTouchBar.self, "dismissSystemModalTouchBar:", bar)
    }

    // MARK: Helpers

    private static func classResponds(_ cls: AnyClass, _ selector: String) -> Bool {
        (cls as AnyObject).responds(to: NSSelectorFromString(selector))
    }

    private static func perform(_ cls: AnyClass, _ selector: String, _ arg: AnyObject) {
        let sel = NSSelectorFromString(selector)
        guard (cls as AnyObject).responds(to: sel) else { return }
        _ = (cls as AnyObject).perform(sel, with: arg)
    }
}
