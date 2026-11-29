import AVFoundation
import CoreAudio

// MARK: - The other side of a call: system audio through a Core Audio tap
//
// macOS 14.2+ can tap what every app is playing (CATapDescription) — the
// voices of the others in Meet, Zoom or Teams — without a virtual audio
// driver. The tap is wrapped in a private aggregate device whose IO block
// hands each buffer to `onBuffer`. macOS asks once for "System Audio
// Recording" (NSAudioCaptureUsageDescription). Nothing is recorded to disk:
// the buffers go straight to on-device recognition.

@available(macOS 14.2, *)
final class SystemAudioTap: @unchecked Sendable {
    enum Failure: Error { case tap(OSStatus), aggregate(OSStatus), format, start(OSStatus) }

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private(set) var format: AVAudioFormat?

    /// Called on Core Audio's queue — keep it light.
    func start(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.muteBehavior = .unmuted
        description.isPrivate = true
        description.name = "Otto meeting tap"
        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else { throw Failure.tap(status) }

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd)
        guard status == noErr, let format = AVAudioFormat(streamDescription: &asbd) else {
            stop(); throw Failure.format
        }
        self.format = format

        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Otto meeting",
            kAudioAggregateDeviceUIDKey: "otto.meeting.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID)
        guard status == noErr else { stop(); throw Failure.aggregate(status) }

        let block = Self.ioBlock(format: format, onBuffer: onBuffer)
        status = AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, DispatchQueue(label: "otto.meeting.tap"), block)
        guard status == noErr else { stop(); throw Failure.start(status) }
        status = AudioDeviceStart(deviceID, procID)
        guard status == noErr else { stop(); throw Failure.start(status) }
    }

    /// Made outside any actor: Core Audio calls it on its own queue.
    private static func ioBlock(format: AVAudioFormat,
                                onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) -> AudioDeviceIOBlock {
        // Mixed down to one channel: the recognizer is only promised mono.
        let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate,
                                 channels: 1, interleaved: false)
        return { _, input, _, _, _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil),
                  let mono, let source = buffer.floatChannelData,
                  let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength),
                  let target = out.floatChannelData?[0] else { return }
            let frames = Int(buffer.frameLength)
            let channels = Int(format.channelCount)
            out.frameLength = buffer.frameLength
            if format.isInterleaved {
                let samples = source[0]
                for frame in 0..<frames {
                    var sum: Float = 0
                    for channel in 0..<channels { sum += samples[frame * channels + channel] }
                    target[frame] = sum / Float(channels)
                }
            } else {
                for frame in 0..<frames {
                    var sum: Float = 0
                    for channel in 0..<channels { sum += source[channel][frame] }
                    target[frame] = sum / Float(channels)
                }
            }
            onBuffer(out)
        }
    }

    func stop() {
        if deviceID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(deviceID, procID)
                AudioDeviceDestroyIOProcID(deviceID, procID)
            }
            AudioHardwareDestroyAggregateDevice(deviceID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        deviceID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }
}
