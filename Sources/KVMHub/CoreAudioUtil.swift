import CoreAudio
import Foundation

/// Thin wrappers over the AudioObject property API shared by the audio managers.
enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(
        _ sel: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: element)
    }

    static func get<T>(
        _ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ initial: T,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> T? {
        var a = address(sel, scope: scope, element: element)
        guard AudioObjectHasProperty(obj, &a) else { return nil }
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func set<T>(
        _ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ value: T,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) {
        var a = address(sel, scope: scope, element: element)
        var v = value
        AudioObjectSetPropertyData(obj, &a, 0, nil, UInt32(MemoryLayout<T>.size), &v)
    }

    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = address(sel)
        guard AudioObjectHasProperty(obj, &a) else { return nil }
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func objectList(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
                           scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = address(sel, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(obj, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func listen(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector,
                       scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
                       _ block: @escaping AudioObjectPropertyListenerBlock) {
        var a = address(sel, scope: scope)
        AudioObjectAddPropertyListenerBlock(obj, &a, .main, block)
    }

    // MARK: Volume (main element, or L/R channels for devices that only expose per-channel volume)

    static func volumeElements(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> [AudioObjectPropertyElement] {
        guard id != 0 else { return [] }
        for candidate in [[kAudioObjectPropertyElementMain], [1, 2]] as [[AudioObjectPropertyElement]] {
            let settable = candidate.filter { el in
                var a = address(kAudioDevicePropertyVolumeScalar, scope: scope, element: el)
                var ok: DarwinBoolean = false
                return AudioObjectHasProperty(id, &a) && AudioObjectIsPropertySettable(id, &a, &ok) == noErr && ok.boolValue
            }
            if !settable.isEmpty { return settable }
        }
        return []
    }

    static func hasVolume(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        !volumeElements(id, scope: scope).isEmpty
    }

    static func readVolume(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> Float32 {
        let values = volumeElements(id, scope: scope).compactMap {
            get(id, kAudioDevicePropertyVolumeScalar, Float32(0), scope: scope, element: $0)
        }
        return values.isEmpty ? 0 : values.reduce(0, +) / Float32(values.count)
    }

    static func writeVolume(_ id: AudioDeviceID, _ value: Float32, scope: AudioObjectPropertyScope) {
        for el in volumeElements(id, scope: scope) {
            set(id, kAudioDevicePropertyVolumeScalar, value, scope: scope, element: el)
        }
    }
}
