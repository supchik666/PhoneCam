import AVFoundation
import CoreImage
import ImageIO
import SwiftUI

final class CameraController: NSObject, ObservableObject {
    @Published var status = "Starting…"
    @Published var address = "not on Wi-Fi"
    let pin: String
    let previewLayer: AVCaptureVideoPreviewLayer

    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let frameQueue = DispatchQueue(label: "camera.frames")
    private let context = CIContext()
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let server: MJPEGServer
    private var position = AVCaptureDevice.Position.back
    private var configured = false
    private var rotation: AVCaptureDevice.RotationCoordinator?
    private var observations: [NSKeyValueObservation] = []

    override init() {
        let key = "pin"
        if let saved = UserDefaults.standard.string(forKey: key) {
            pin = saved
        } else {
            let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")
            pin = String((0..<8).map { _ in alphabet.randomElement()! })
            UserDefaults.standard.set(pin, forKey: key)
        }
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspect
        server = MJPEGServer(pin: pin)
        super.init()
        server.onStatus = { [weak self] text in
            DispatchQueue.main.async { self?.status = text }
        }
    }

    func start() {
        address = Self.wifiAddress() ?? "not on Wi-Fi"
        AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
            guard let self else { return }
            guard granted else {
                DispatchQueue.main.async { self.status = "Allow camera access in Settings" }
                return
            }
            self.sessionQueue.async {
                if !self.configured {
                    self.output.alwaysDiscardsLateVideoFrames = true
                    self.output.setSampleBufferDelegate(self, queue: self.frameQueue)
                    self.configured = self.configure()
                }
                guard self.configured else { return }
                self.session.startRunning()
                self.server.start()
            }
        }
    }

    func stop() {
        sessionQueue.async {
            self.session.stopRunning()
            self.server.stop()
        }
    }

    func flip() {
        sessionQueue.async {
            self.position = self.position == .back ? .front : .back
            self.configured = self.configure()
        }
    }

    private func configure() -> Bool {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
              let input = try? AVCaptureDeviceInput(device: device) else {
            DispatchQueue.main.async { self.status = "Camera unavailable" }
            return false
        }
        session.beginConfiguration()
        session.sessionPreset = .hd1280x720
        session.inputs.forEach { session.removeInput($0) }
        if session.canAddInput(input) { session.addInput(input) }
        if session.outputs.isEmpty, session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        DispatchQueue.main.async { self.trackRotation(of: device) }
        return true
    }

    private func trackRotation(of device: AVCaptureDevice) {
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotation = coordinator
        observations = [
            coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.initial, .new]) { [weak self] c, _ in
                let angle = c.videoRotationAngleForHorizonLevelCapture
                self?.sessionQueue.async {
                    if let link = self?.output.connection(with: .video), link.isVideoRotationAngleSupported(angle) {
                        link.videoRotationAngle = angle
                    }
                }
            },
            coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] c, _ in
                let angle = c.videoRotationAngleForHorizonLevelPreview
                DispatchQueue.main.async {
                    if let link = self?.previewLayer.connection, link.isVideoRotationAngleSupported(angle) {
                        link.videoRotationAngle = angle
                    }
                }
            },
        ]
    }

    private static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var next = list
        while let item = next {
            let entry = item.pointee
            next = entry.ifa_next
            guard let addr = entry.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  String(cString: entry.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count),
                           nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }
}

extension CameraController: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard server.hasClients, let pixels = CMSampleBufferGetImageBuffer(sample) else { return }
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        if let jpeg = context.jpegRepresentation(of: CIImage(cvPixelBuffer: pixels),
                                                 colorSpace: colorSpace, options: [quality: 0.7]) {
            server.send(jpeg)
        }
    }
}
