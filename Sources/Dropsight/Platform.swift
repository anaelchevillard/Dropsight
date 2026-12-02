import Foundation

// Stand-ins for the Apple frameworks the controller leans on, so the same controller runs the Linux server.
// On the Mac none of this is compiled.

#if !canImport(SwiftUI)
/// No SwiftUI views to refresh on a server: changes need no announcement.
protocol ObservableObject: AnyObject {}
struct ObjectWillChange { func send() {} }
extension ObservableObject { var objectWillChange: ObjectWillChange { ObjectWillChange() } }

@propertyWrapper struct Published<Value> {
    var wrappedValue: Value
    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}

/// A setting kept in UserDefaults (~/.config on Linux), as SwiftUI's AppStorage does on the Mac.
@propertyWrapper struct AppStorage<Value> {
    private let get: () -> Value
    private let set: (Value) -> Void
    var wrappedValue: Value {
        get { get() }
        nonmutating set { set(newValue) }
    }

    init(wrappedValue v: Value, _ key: String) where Value == Bool { self.init(v, key) }
    init(wrappedValue v: Value, _ key: String) where Value == Int { self.init(v, key) }
    init(wrappedValue v: Value, _ key: String) where Value == Double { self.init(v, key) }
    init(wrappedValue v: Value, _ key: String) where Value == String { self.init(v, key) }

    private init(_ v: Value, _ key: String) {
        get = { UserDefaults.standard.object(forKey: key) as? Value ?? v }
        set = { UserDefaults.standard.set($0, forKey: key) }
    }

    init(wrappedValue v: Value, _ key: String) where Value: RawRepresentable, Value.RawValue == String {
        get = { (UserDefaults.standard.string(forKey: key)).flatMap(Value.init(rawValue:)) ?? v }
        set = { UserDefaults.standard.set($0.rawValue, forKey: key) }
    }
}

struct Binding<Value> {
    let get: () -> Value
    let set: (Value) -> Void
    var wrappedValue: Value {
        get { get() }
        nonmutating set { set(newValue) }
    }
}
#endif

#if !canImport(QuartzCore)
/// Seconds of the monotonic clock, as on the Mac (Ableton Link and the audio capture use the same one).
func CACurrentMediaTime() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
}
#endif

#if !canImport(os)
struct OSSignposter {
    init(subsystem: String, category: String) {}
    func beginInterval(_ name: StaticString) -> Int { 0 }
    func endInterval(_ name: StaticString, _ id: Int) {}
}
#endif

#if !canImport(AVFoundation)
// shortcut: no file playback on the server yet (the page offers only live sound there); a player over ffmpeg would add it.
final class AVAudioPlayer {
    var currentTime = 0.0, duration = 0.0, isPlaying = false
    func stop() {}
}
#endif
