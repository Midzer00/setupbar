import Accelerate
import AudioToolbox
import CoreAudio
import Foundation

/// Software gain/rerouting through a Core Audio process tap.
/// The tap captures (and silences) either all system audio except some processes (master volume for
/// HDMI/DisplayPort outputs) or just one app's processes (per-app volume/output). An aggregate device
/// plays it back to the chosen output with our gain applied. If the app quits, the tap disappears and
/// audio simply returns at full level on its original device.
@available(macOS 14.2, *)
final class SoftwareVolume {
    enum Failure: Error { case noProcessObject, tap(OSStatus), aggregate(OSStatus), ioProc(OSStatus), start(OSStatus) }

    /// Linear gain 0...1, read on the audio thread. Aligned 32-bit stores are atomic on arm64.
    var gain: Float = 1

    private(set) var outputUID: String?
    /// Processes being captured (per-app mode) or excluded (global mode).
    private(set) var processes: [AudioObjectID] = []
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "kvmhub.softvolume", qos: .userInteractive)

    var isRunning: Bool { procID != nil }

    /// mach_absolute_time of the last buffer that wasn't silence (written on the audio thread).
    private var lastSoundTicks: UInt64 = 0

    /// How long the captured audio has been silent. Apps like Safari keep an output stream open
    /// while playing nothing, so "is running output" can't tell silence from sound; this can.
    var secondsSinceSound: Double {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let ticks = mach_absolute_time() &- lastSoundTicks
        return Double(ticks) * Double(tb.numer) / Double(tb.denom) / 1e9
    }

    /// - Parameters:
    ///   - only: capture just these processes; nil means everything except `excluding`.
    func start(outputUID uid: String, only: [AudioObjectID]? = nil, excluding: [AudioObjectID] = []) throws {
        stop()

        let desc: CATapDescription
        if let only {
            desc = CATapDescription(stereoMixdownOfProcesses: only)
        } else {
            // Our own playback must be excluded or it would be captured again (feedback).
            guard let selfObject = Self.ownProcessObject() else { throw Failure.noProcessObject }
            desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [selfObject] + excluding)
        }
        desc.uuid = UUID()
        desc.name = "SetupBar Volume"
        desc.isPrivate = true
        desc.muteBehavior = .mutedWhenTapped

        var err = AudioHardwareCreateProcessTap(desc, &tapID)
        guard err == noErr else { throw Failure.tap(err) }

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SetupBar Volume",
            kAudioAggregateDeviceUIDKey: "com.midzero.kvmhub.volume.\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: desc.uuid.uuidString,
            ]],
        ]
        err = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID)
        guard err == noErr else { stop(); throw Failure.aggregate(err) }

        var lastGain = gain
        lastSoundTicks = mach_absolute_time()
        err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [unowned self] _, input, _, output, _ in
            if Self.hasSignal(input) { self.lastSoundTicks = mach_absolute_time() }
            let target = self.gain
            Self.render(input: input, output: output, from: lastGain, to: target)
            lastGain = target
        }
        guard err == noErr else { stop(); throw Failure.ioProc(err) }

        err = AudioDeviceStart(aggregateID, procID)
        guard err == noErr else { stop(); throw Failure.start(err) }
        outputUID = uid
        processes = only ?? excluding
    }

    func stop() {
        if let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
        outputUID = nil
        processes = []
    }

    deinit { stop() }

    /// Any sample above -80 dBFS.
    private static func hasSignal(_ input: UnsafePointer<AudioBufferList>) -> Bool {
        for b in UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)) {
            guard let p = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
            var peak: Float = 0
            vDSP_maxmgv(p, 1, &peak, vDSP_Length(b.mDataByteSize / 4))
            if peak > 1e-4 { return true }
        }
        return false
    }

    /// Copies tap input to the device output with a per-buffer gain ramp (no zipper noise).
    /// Handles interleaved or planar Float32 on either side; output channels wrap onto input channels.
    private static func render(
        input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>,
        from g0: Float, to g1: Float
    ) {
        let ins = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outs = UnsafeMutableAudioBufferListPointer(output)

        var inChannels = 0
        var inFrames = Int.max
        for b in ins where b.mNumberChannels > 0 {
            inChannels += Int(b.mNumberChannels)
            inFrames = min(inFrames, Int(b.mDataByteSize) / (4 * Int(b.mNumberChannels)))
        }

        var outChannel = 0
        for ob in outs {
            let nch = Int(ob.mNumberChannels)
            guard nch > 0, let optr = ob.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let frames = Int(ob.mDataByteSize) / (4 * nch)
            guard inChannels > 0, inFrames != Int.max else {
                optr.update(repeating: 0, count: frames * nch)
                continue
            }
            let step = frames > 0 ? (g1 - g0) / Float(frames) : 0
            for c in 0..<nch {
                // Locate the source channel's buffer and stride.
                var src = (outChannel + c) % inChannels
                var sptr: UnsafeMutablePointer<Float>?
                var stride = 1
                for ib in ins where ib.mNumberChannels > 0 {
                    let n = Int(ib.mNumberChannels)
                    if src < n {
                        sptr = ib.mData?.assumingMemoryBound(to: Float.self).advanced(by: src)
                        stride = n
                        break
                    }
                    src -= n
                }
                var g = g0
                for f in 0..<frames {
                    let s: Float = (sptr != nil && f < inFrames) ? sptr![f * stride] : 0
                    optr[f * nch + c] = s * g
                    g += step
                }
            }
            outChannel += nch
        }
    }

    private static func ownProcessObject() -> AudioObjectID? {
        var pid = getpid()
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let err = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object
        )
        return err == noErr && object != kAudioObjectUnknown ? object : nil
    }
}
