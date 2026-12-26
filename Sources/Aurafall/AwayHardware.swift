import AppKit
import IOKit.ps
import IOKit.pwr_mgt
import SwiftUI

/// Everything away mode asks of the Mac, so tests can play the Mac.
struct AwayHardware {
    var lidClosed: () -> Bool
    /// A charger and a real external display: macOS itself keeps running with the lid closed.
    var docked: () -> Bool
    var hasScreen: () -> Bool
    var isLocked: () -> Bool
    var power: () -> (percent: Int?, charger: Bool)
    var heat: () -> ProcessInfo.ThermalState
    /// Why locking or noticing a touch can't work here, or nil.
    var cannotLock: () -> String?
    /// Starts telling about events, with or without touches and ticks; returns what went wrong, or nil.
    var listen: (_ all: Bool, @escaping (Away.Event) -> Void) -> String?
    var stopListening: () -> Void
    /// False if macOS refused, or if letting go has to wait because the Mac is docked.
    var holdAwake: (Bool) -> Bool
    /// Tells the watchdog how things stand; nil sends it home.
    var watchdog: (AwayWatchdog.Word?) -> Bool
    var brightness: () -> Float?
    var setBrightness: (Float) -> Bool
    var cover: (Away.Cover?) -> Void
    var standInScreen: (Bool) -> Bool
    var lock: () -> Void
    var sleepDisplay: () -> Void
    var sleepMac: () -> Void
    /// Stops listening at the Mac, and tells the phone how the work goes on.
    var handOver: () -> Void
    var stopWork: () -> Void
    var now: () -> Date
    var wait: (Duration) async -> Void
}

extension AwayHardware {
    @MainActor static let real = {
        let senses = AwaySenses(), covers = AwayCovers(), watchdog = AwayWatchdog(), hold = AwakeHold(), standIn = StandInScreen()
        return AwayHardware(
            lidClosed: AwayCalls.lidClosed, docked: AwayCalls.docked, hasScreen: AwayCalls.hasScreen, isLocked: AwayCalls.isLocked,
            power: AwayCalls.power, heat: { ProcessInfo.processInfo.thermalState },
            cannotLock: {
                if !Permissions.accessibility { return "Away mode needs Accessibility, so it notices when someone touches your Mac. Allow it in Settings › Permissions." }
                return AwayCalls.lockScreen == nil ? "This version of macOS doesn't let \(AppName.current) lock the screen, so away mode isn't safe here." : nil
            },
            listen: senses.start, stopListening: senses.stop, holdAwake: hold.set, watchdog: watchdog.tell,
            brightness: AwayCalls.brightness, setBrightness: AwayCalls.setBrightness, cover: covers.show, standInScreen: standIn.set,
            lock: AwayCalls.lock, sleepDisplay: AwayCalls.sleepDisplay, sleepMac: AwayCalls.sleepMac,
            handOver: { Voice.shared.stop(); PhoneLink.shared.takeOver() }, stopWork: { if !Session.shared.isFree || Agent.shared.isAtWork { Session.shared.stop() } },
            now: { Date() }, wait: { try? await Task.sleep(for: $0) })
    }()
}

/// The system calls themselves, shared with the watchdog. None needs root or an entitlement. The private ones are looked up at run time.
enum AwayCalls {
    // MARK: Lid and power

    private static let rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))

    /// False on a Mac without a lid.
    static func lidClosed() -> Bool {
        IORegistryEntryCreateCFProperty(rootDomain, kAppleClamshellStateKey as CFString, nil, 0)?.takeRetainedValue() as? Bool ?? false
    }

    private static func withPowerManagement(_ call: (io_connect_t) -> IOReturn) -> Bool {
        let connection = IOPMFindPowerManagement(kIOMainPortDefault)
        guard connection != 0 else { return false }
        defer { IOServiceClose(connection) }
        return call(connection) == kIOReturnSuccess
    }

    /// Whether a closed lid leaves the Mac awake. The switch outlives the app that set it, hence the watchdog.
    static func setAwakeWhenClosed(_ on: Bool) -> Bool {
        withPowerManagement { connection in
            var value: UInt64 = on ? 1 : 0
            return IOConnectCallScalarMethod(connection, UInt32(kPMSetClamshellSleepState), &value, 1, nil, nil)
        }
    }

    /// At a desk macOS holds the same switch itself and wouldn't notice it was cleared, so there it has to wait.
    static func letSleepWhenClosed() -> Bool {
        guard !docked(), setAwakeWhenClosed(false) else { return false }
        heldSince = 0
        return true
    }

    static func sleepMac() { if !withPowerManagement(IOPMSleepSystem) { NSLog("Aurafall: macOS refused to sleep") } }

    static func sleepDisplay() {
        do { try Process.run(URL(fileURLWithPath: "/usr/bin/pmset"), arguments: ["displaysleepnow"]) } catch { NSLog("Aurafall: couldn't turn the display off: \(error)") }
    }

    static func power() -> (percent: Int?, charger: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return (nil, false) }
        let charger = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? == kIOPSACPowerValue
        let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
        let battery = sources.lazy.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
            .first { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }
        return (battery?[kIOPSCurrentCapacityKey] as? Int, charger)
    }

    // MARK: Lock

    static let lockScreen = symbol("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", "SACLockScreenImmediate", as: (@convention(c) () -> Int32).self)

    static func lock() {
        let result = lockScreen?() ?? -1
        if result != 0 { NSLog("Aurafall: locking the screen returned \(result)") }
    }

    static func isLocked() -> Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true }

    // MARK: Screens

    /// With the lid closed macOS can list a placeholder of this vendor ("unkn") that shows nothing.
    private static let placeholderVendor: UInt32 = 0x756E_6B6E

    static func isReal(_ id: CGDirectDisplayID) -> Bool { CGDisplayVendorNumber(id) != placeholderVendor }

    private static func screens() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).filter(isReal)
    }

    static func hasScreen() -> Bool { screens().contains { CGDisplayIsActive($0) != 0 && CGDisplayIsAsleep($0) == 0 } }

    static func docked() -> Bool {
        power().charger && screens().contains { CGDisplayIsBuiltin($0) == 0 && CGDisplayVendorNumber($0) != StandInScreen.vendor }
    }

    private static let displayServices = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    static let getBrightness = symbol(displayServices, "DisplayServicesGetBrightness", as: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self)
    static let putBrightness = symbol(displayServices, "DisplayServicesSetBrightness", as: (@convention(c) (CGDirectDisplayID, Float) -> Int32).self)

    /// The built-in screen's, or nil while it is away.
    static func brightness() -> Float? {
        var level: Float = 0
        guard let screen = screens().first(where: { CGDisplayIsBuiltin($0) != 0 }), getBrightness?(screen, &level) == 0 else { return nil }
        return level
    }

    static func setBrightness(_ level: Float) -> Bool {
        if brightness() == level { return true }   // a change can count as a change of displays, which sets the brightness again
        guard let screen = screens().first(where: { CGDisplayIsBuiltin($0) != 0 }) else { return false }
        return putBrightness?(screen, level) == 0
    }

    private static func symbol<T>(_ library: String, _ name: String, as type: T.Type) -> T? {
        dlopen(library, RTLD_NOW).flatMap { dlsym($0, name) }.map { unsafeBitCast($0, to: type) }
    }

    // MARK: After a crash

    /// When Aurafall set the lid switch, or 0. Written down, because the switch outlives the app.
    static var heldSince: Double {
        get { UserDefaults.app.double(forKey: "awayHeldSince") }
        set { UserDefaults.app.set(newValue, forKey: "awayHeldSince") }
    }
}

/// Keeps the Mac and its display from sleeping, lid open or closed.
@MainActor
final class AwakeHold {
    private var activity: NSObjectProtocol?

    func set(_ on: Bool) -> Bool {
        if on {
            if activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled, .idleDisplaySleepDisabled], reason: "\(AppName.current) away mode")
                AwayCalls.heldSince = Date().timeIntervalSince1970
            }
            return AwayCalls.setAwakeWhenClosed(true)
        }
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        return AwayCalls.heldSince == 0 || AwayCalls.letSleepWhenClosed()
    }
}

/// Notices the lid, a touch, the charger, displays, locking and sleep.
@MainActor
final class AwaySenses {
    private var tell: ((Away.Event) -> Void)?
    private var lidPort: IONotificationPortRef?, lidNotice: io_object_t = 0
    private var sources: [CFRunLoopSource] = [], touches: CFMachPort?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = [], timer: Timer?
    private static let tickEvery: TimeInterval = 1   // while displays change, macOS can clear the lid switch without any event
    private static let lidMessage: UInt32 = 0xE003_4100   // kIOPMMessageClamshellStateChange, a macro Swift can't import

    func start(all: Bool, _ tell: @escaping (Away.Event) -> Void) -> String? {
        stop()
        self.tell = tell
        let me = Unmanaged.passUnretained(self).toOpaque()   // `Away.shared` keeps this object for as long as the app runs
        guard listenToLid(me) else { return "Couldn't watch the lid, so away mode isn't safe here." }
        guard let power = IOPSNotificationCreateRunLoopSource({ AwaySenses.from($0).tell?(.power) }, me)?.takeRetainedValue() else { return "Couldn't watch the charger, so away mode isn't safe here." }
        add(power)
        let workspace = NSWorkspace.shared.notificationCenter
        observe(NotificationCenter.default, NSApplication.didChangeScreenParametersNotification, .displays)
        observe(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsLocked"), .locked)
        observe(workspace, NSWorkspace.willSleepNotification, .slept)
        observe(workspace, NSWorkspace.didWakeNotification, .slept)
        guard all else { return nil }
        guard listenToTouches(me) else { return "Couldn't watch for touches. Allow \(AppName.current) under Accessibility in System Settings, then try again." }
        let timer = Timer(timeInterval: Self.tickEvery, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tell?(.tick) } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        return nil
    }

    func stop() {
        tell = nil
        timer?.invalidate()
        observers.forEach { $0.removeObserver($1) }
        if let touches { CGEvent.tapEnable(tap: touches, enable: false) }
        let (oldSources, oldTouches, oldNotice, oldPort) = (sources, touches, lidNotice, lidPort)
        (timer, observers, sources, touches, lidNotice, lidPort) = (nil, [], [], nil, 0, nil)
        // A moment later, because this may run inside a callback of one of them. Until then they need this object.
        DispatchQueue.main.async { [self] in
            withExtendedLifetime(self) {
                oldSources.forEach { CFRunLoopRemoveSource(CFRunLoopGetMain(), $0, .commonModes) }
                if let oldTouches { CFMachPortInvalidate(oldTouches) }
                if oldNotice != 0 { IOObjectRelease(oldNotice) }
                if let oldPort { IONotificationPortDestroy(oldPort) }
            }
        }
    }

    private nonisolated static func from(_ me: UnsafeMutableRawPointer?) -> AwaySenses { Unmanaged<AwaySenses>.fromOpaque(me!).takeUnretainedValue() }

    private func add(_ source: CFRunLoopSource) {
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        sources.append(source)
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ event: Away.Event) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.tell?(event) } }))
    }

    private func listenToLid(_ me: UnsafeMutableRawPointer) -> Bool {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return false }
        lidPort = port
        add(IONotificationPortGetRunLoopSource(port).takeUnretainedValue())
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        defer { IOObjectRelease(root) }
        return IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { me, _, message, detail in
            guard message == AwaySenses.lidMessage else { return }
            let closed = UInt(bitPattern: detail) & 1 == 1
            MainActor.assumeIsolated { AwaySenses.from(me).tell?(.lid(closed: closed)) }
        }, me, &lidNotice) == KERN_SUCCESS
    }

    /// Only watches. Aurafall's own clicks and keys, and those of other programs, carry the sender's process ID; the hardware's don't.
    private func listenToTouches(_ me: UnsafeMutableRawPointer) -> Bool {
        let kinds: [CGEventType] = [.leftMouseDown, .rightMouseDown, .otherMouseDown, .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                    .scrollWheel, .keyDown, .flagsChanged, .tabletPointer]
        let mask = kinds.reduce(CGEventMask(0)) { $0 | 1 << CGEventMask($1.rawValue) }
        let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask, callback: { _, type, event, me in
            let isDisabled = type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
            let isHand = event.getIntegerValueField(.eventSourceUnixProcessID) == 0 && event.getIntegerValueField(.eventSourceUserData) != ComputerControl.syntheticMarker
            MainActor.assumeIsolated {
                let senses = AwaySenses.from(me)
                if isDisabled, let touches = senses.touches { CGEvent.tapEnable(tap: touches, enable: true) } else if isHand { senses.tell?(.touch) }
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: me)
        guard let tap, let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return false }
        touches = tap
        add(source)
        return true
    }
}

/// Black windows over every display, above everything. Screenshots leave them out, as they do all of Aurafall's windows.
@MainActor
final class AwayCovers {
    private var windows: [NSWindow] = []

    func show(_ cover: Away.Cover?) {
        let old = windows
        windows = cover.map { cover in NSScreen.screens.map { Self.window(on: $0, cover) } } ?? []
        windows.forEach { $0.orderFrontRegardless() }
        if let cover, cover != .black { windows.first?.makeKey() }   // whatever is typed until the Mac locks goes nowhere
        old.forEach { $0.close() }
    }

    static func window(on screen: NSScreen, _ cover: Away.Cover) -> NSWindow {
        let w = KeyablePanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.hidesOnDeactivate = false
        w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.maximumWindow)))
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.backgroundColor = .black
        w.isOpaque = false   // apps under an opaque window stop drawing, and screenshots would show old contents
        w.hasShadow = false
        w.ignoresMouseEvents = cover == .black   // Aurafall goes on clicking underneath
        w.contentView = cover == .help ? NSHostingView(rootView: AwayStuckView()) : NSView()
        w.setFrame(screen.frame, display: true)
        return w
    }
}

struct AwayStuckView: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "lock.trianglebadge.exclamationmark").font(.system(size: 40))
            Text("This Mac couldn't lock by itself").font(.title2.bold())
            Text("Press Control-Command-Q to lock it, then sign in again.").foregroundStyle(.white.opacity(0.75))
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .accessibilityElement(children: .combine)
    }
}

/// A screen that exists only in memory, for a closed lid that took the real one away. The size of a 14-inch MacBook Pro.
@MainActor
final class StandInScreen {
    nonisolated static let vendor: UInt32 = 0xAFA1   // no real display has the top bit set
    private var display: NSObject?

    /// True if there is one afterwards.
    func set(_ on: Bool) -> Bool {
        if !on { display = nil } else if display == nil { display = Self.parts().flatMap(Self.make) }
        if on, display == nil { NSLog("Aurafall: macOS gave no stand-in screen") }
        return display != nil
    }

    /// The private CGVirtualDisplay classes, ready to use, or nil if this macOS doesn't have them as expected.
    static func parts() -> (descriptor: NSObject, settings: NSObject)? {
        let points = CGSize(width: 1512, height: 982), scale = 2.0
        guard let mode = mode(points), has("CGVirtualDisplay", ["initWithDescriptor:", "applySettings:"]),
              has("CGVirtualDisplaySettings", ["setModes:", "setHiDPI:"]),
              has("CGVirtualDisplayDescriptor", ["setQueue:", "setName:", "setMaxPixelsWide:", "setMaxPixelsHigh:", "setSizeInMillimeters:", "setVendorID:", "setProductID:", "setSerialNum:"]),
              let descriptor = (NSClassFromString("CGVirtualDisplayDescriptor") as? NSObject.Type)?.init(),
              let settings = (NSClassFromString("CGVirtualDisplaySettings") as? NSObject.Type)?.init() else { return nil }
        descriptor.setValuesForKeys(["queue": DispatchQueue.main, "name": AppName.current, "maxPixelsWide": points.width * scale, "maxPixelsHigh": points.height * scale,
                                     "sizeInMillimeters": NSValue(size: CGSize(width: 302, height: 196)), "vendorID": vendor, "productID": 1, "serialNum": 1])
        settings.setValuesForKeys(["hiDPI": 1, "modes": [mode]])
        return (descriptor, settings)
    }

    private static func has(_ name: String, _ methods: [String]) -> Bool {
        guard let type = NSClassFromString(name) else { return false }
        return methods.allSatisfy { type.instancesRespond(to: NSSelectorFromString($0)) }
    }

    private static func mode(_ size: CGSize) -> NSObject? {
        let initializer = NSSelectorFromString("initWithWidth:height:refreshRate:")
        guard has("CGVirtualDisplayMode", ["initWithWidth:height:refreshRate:"]), let type = NSClassFromString("CGVirtualDisplayMode"),
              let blank = class_createInstance(type, 0) as? NSObject, let method = class_getMethodImplementation(type, initializer) else { return nil }
        typealias Call = @convention(c) (Unmanaged<NSObject>, Selector, UInt32, UInt32, Double) -> Unmanaged<NSObject>?
        // An initializer uses up one reference to the object it is given and hands one back.
        return unsafeBitCast(method, to: Call.self)(.passRetained(blank), initializer, UInt32(size.width), UInt32(size.height), 60)?.takeRetainedValue()
    }

    private static func make(_ descriptor: NSObject, _ settings: NSObject) -> NSObject? {
        let initializer = NSSelectorFromString("initWithDescriptor:"), apply = NSSelectorFromString("applySettings:")
        guard let type = NSClassFromString("CGVirtualDisplay"), let blank = class_createInstance(type, 0) as? NSObject,
              let create = class_getMethodImplementation(type, initializer), let set = class_getMethodImplementation(type, apply) else { return nil }
        typealias Create = @convention(c) (Unmanaged<NSObject>, Selector, NSObject) -> Unmanaged<NSObject>?
        typealias Apply = @convention(c) (NSObject, Selector, NSObject) -> Bool
        guard let display = unsafeBitCast(create, to: Create.self)(.passRetained(blank), initializer, descriptor)?.takeRetainedValue() else { return nil }
        return unsafeBitCast(set, to: Apply.self)(display, apply, settings) ? display : nil
    }
}
