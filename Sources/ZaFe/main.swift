import AppKit
import ZaFeKit

let application = NSApplication.shared
#if NATIVE_QUICK_SPIKE
let delegate = NativeQuickDemoDelegate()
application.delegate = delegate
application.setActivationPolicy(.regular)
#else
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
#endif
application.run()
