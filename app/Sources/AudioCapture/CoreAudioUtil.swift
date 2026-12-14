// Core Audio property helpers shared by the tap and device code.
import AVFoundation
import CoreAudio
import Darwin
import Foundation

public struct CoreAudioError: Error, CustomStringConvertible {
    let call: String
    let status: OSStatus
    public var description: String { "\(call) failed with OSStatus \(status) (\(fourCC(status)))" }
}

func fourCC(_ value: OSStatus) -> String {
    let n = UInt32(bitPattern: value)
    let bytes = [24, 16, 8, 0].map { UInt8((n >> UInt32($0)) & 0xFF) }
    if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
        return String(decoding: bytes, as: UTF8.self)
    }
    return String(value)
}

func check(_ status: OSStatus, _ call: String) throws {
    if status != noErr { throw CoreAudioError(call: call, status: status) }
}

let systemObject = AudioObjectID(kAudioObjectSystemObject)

func propertyAddress(_ selector: AudioObjectPropertySelector,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}

/// For plain C value types only (integers, AudioStreamBasicDescription).
func getValue<T: BitwiseCopyable>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, initial: T) throws -> T {
    var address = propertyAddress(selector)
    var value = initial
    var size = UInt32(MemoryLayout<T>.size)
    let status = withUnsafeMutableBytes(of: &value) { raw in
        AudioObjectGetPropertyData(object, &address, 0, nil, &size, raw.baseAddress!)
    }
    try check(status, "AudioObjectGetPropertyData(\(fourCC(OSStatus(bitPattern: selector))))")
    return value
}

func getObjectIDs(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> [AudioObjectID] {
    var address = propertyAddress(selector)
    var size: UInt32 = 0
    try check(AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size), "AudioObjectGetPropertyDataSize")
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
    try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids), "AudioObjectGetPropertyData")
    return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride))
}

func getString(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
    var address = propertyAddress(selector)
    var ref: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ref) == noErr else { return nil }
    return ref?.takeRetainedValue() as String?
}

// MARK: - Processes and devices

public struct AudioProcess: Hashable, Sendable {
    public let objectID: AudioObjectID
    public let pid: pid_t
    public let bundleID: String
    public let name: String
    public let isRunningOutput: Bool
}

func processName(_ pid: pid_t) -> String {
    var buffer = [CChar](repeating: 0, count: 1024)
    proc_name(pid, &buffer, UInt32(buffer.count))
    return String(cString: buffer)
}

public func audioProcesses() throws -> [AudioProcess] {
    try getObjectIDs(systemObject, kAudioHardwarePropertyProcessObjectList).map { id in
        let pid = (try? getValue(id, kAudioProcessPropertyPID, initial: pid_t(-1))) ?? -1
        let running = (try? getValue(id, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))) ?? 0
        return AudioProcess(objectID: id, pid: pid,
                            bundleID: getString(id, kAudioProcessPropertyBundleID) ?? "",
                            name: processName(pid), isRunningOutput: running != 0)
    }
}

public func defaultOutputDevice() throws -> (id: AudioDeviceID, uid: String, name: String) {
    let id = try getValue(systemObject, kAudioHardwarePropertyDefaultOutputDevice, initial: AudioDeviceID(0))
    guard let uid = getString(id, kAudioDevicePropertyDeviceUID) else {
        throw CoreAudioError(call: "default output device UID", status: -1)
    }
    return (id, uid, getString(id, kAudioObjectPropertyName) ?? uid)
}

// MARK: - Buffers

/// The IO proc's buffer list is only valid during the callback, so copy it out.
func copyBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
    guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else { return nil }
    copy.frameLength = source.frameLength
    let from = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: source.audioBufferList))
    let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
    for (src, dst) in zip(from, to) {
        guard let s = src.mData, let d = dst.mData else { continue }
        memcpy(d, s, Int(min(src.mDataByteSize, dst.mDataByteSize)))
    }
    return copy
}

func peak(_ buffer: AVAudioPCMBuffer) -> Float {
    guard let channels = buffer.floatChannelData else { return 0 }
    let stride = buffer.stride
    var result: Float = 0
    for c in 0..<Int(buffer.format.channelCount) {
        let samples = channels[c]
        for i in 0..<Int(buffer.frameLength) { result = max(result, abs(samples[i * stride])) }
    }
    return result
}

public func dBFS(_ amplitude: Float) -> Float { amplitude > 0 ? 20 * log10(amplitude) : -.infinity }
