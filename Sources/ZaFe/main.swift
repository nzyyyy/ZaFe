import AppKit
import ZaFeKit

let application = NSApplication.shared
#if NATIVE_QUICK_SPIKE || NATIVE_QUICK_BASELINE
let delegate = NativeQuickDemoDelegate()
application.delegate = delegate
application.setActivationPolicy(.regular)
#else
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
#endif
application.run()
