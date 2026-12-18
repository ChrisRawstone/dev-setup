// Asks a nearby iPhone (same Apple Account, Bluetooth on) to turn its Personal Hotspot on, the way the Wi-Fi
// menu's Instant Hotspot does, so it advertises again. Private API: SFRemoteHotspotSession (Sharing.framework).
// Built and run by hotspot-rejoin.sh. Usage: hotspot-wake [device name]; exit 0 = the iPhone answered.
import Foundation

typealias Reply = @convention(block) (UnsafeRawPointer?, UnsafeRawPointer?, UnsafeRawPointer?) -> Void
typealias EnableFn = @convention(c) (AnyObject, Selector, AnyObject, Reply) -> Void
let want = CommandLine.arguments.dropFirst().first

guard dlopen("/System/Library/PrivateFrameworks/Sharing.framework/Sharing", RTLD_NOW) != nil,
      let cls = NSClassFromString("SFRemoteHotspotSession") as? NSObject.Type else {
    print("SFRemoteHotspotSession is missing on this macOS"); exit(2)
}

final class Delegate: NSObject {
    var asked = false
    @objc(session:updatedFoundDevices:)
    func session(_ s: NSObject, updatedFoundDevices devices: NSArray) {
        let found = devices.compactMap { $0 as? NSObject }
        let name = { (d: NSObject) in d.value(forKey: "deviceName") as? String ?? "?" }
        guard !asked, let device = found.first(where: { want == nil || name($0) == want }) else {
            if !asked { print("found \(found.map(name)), none named \(want ?? "")") }
            return
        }
        asked = true
        print("asking \(name(device)) to turn its hotspot on")
        let sel = NSSelectorFromString("enableHotspotForDevice:withCompletionHandler:")
        unsafeBitCast(s.method(for: sel), to: EnableFn.self)(s, sel, device) { ssid, _, _ in
            let ssid = ssid.flatMap { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() as? String }
            print(ssid.map { "hotspot on: \($0)" } ?? "the iPhone gave no answer")
            exit(ssid == nil ? 1 : 0)
        }
    }
}

let delegate = Delegate(), session = cls.init()
session.perform(NSSelectorFromString("setDelegate:"), with: delegate)
session.perform(NSSelectorFromString("startBrowsing"))
DispatchQueue.main.asyncAfter(deadline: .now() + 15) { print(delegate.asked ? "no answer within 15 s" : "no iPhone found within 15 s"); exit(1) }
RunLoop.main.run()
