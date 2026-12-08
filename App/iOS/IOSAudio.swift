import AVFoundation
import Foundation

final class IOSDeviceCapture: AudioCapturing {
    private let preferredID: String
    private let engine = AVAudioEngine()

    init(preferredID: String) { self.preferredID = preferredID }

    static func availableInputs() -> [CaptureDevice] {
        let session = AVAudioSession.sharedInstance()
        let inputs = session.availableInputs ?? []
        return [CaptureDevice(id: "default", name: "Default route")] + inputs.map {
            CaptureDevice(id: $0.uid, name: $0.portName)
        }
    }

    func start(onPCM: @escaping ([Float], Int, Double) -> Void) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
        try session.setPreferredSampleRate(44100)
        if preferredID != "default", let match = session.availableInputs?.first(where: { $0.uid == preferredID }) {
            try session.setPreferredInput(match)
        }
        try session.setActive(true)
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            let samples = PCMPull.floats(from: buffer)
            if !samples.isEmpty {
                onPCM(samples, Int(buffer.format.channelCount), buffer.format.sampleRate)
            }
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }
}
