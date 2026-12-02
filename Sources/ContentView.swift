import AVFoundation
import SwiftUI

struct ContentView: View {
    @StateObject private var camera = CameraController()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            PreviewView(layer: camera.previewLayer).ignoresSafeArea()
            HStack {
                VStack(alignment: .leading) {
                    Text(camera.status)
                    Text("IP \(camera.address)   PIN \(camera.pin)")
                        .monospaced().textSelection(.enabled)
                }
                Spacer()
                Button("Flip") { camera.flip() }.buttonStyle(.borderedProminent)
            }
            .padding()
            .background(.black.opacity(0.6))
            .foregroundStyle(.white)
        }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onChange(of: phase, initial: true) { _, newPhase in
            switch newPhase {
            case .active: camera.start()
            case .background: camera.stop()
            default: break
            }
        }
    }
}

final class PreviewUIView: UIView {
    let videoLayer: AVCaptureVideoPreviewLayer
    init(layer: AVCaptureVideoPreviewLayer) {
        videoLayer = layer
        super.init(frame: .zero)
        self.layer.addSublayer(layer)
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func layoutSubviews() {
        super.layoutSubviews()
        videoLayer.frame = bounds
    }
}

struct PreviewView: UIViewRepresentable {
    let layer: AVCaptureVideoPreviewLayer
    func makeUIView(context: Context) -> PreviewUIView { PreviewUIView(layer: layer) }
    func updateUIView(_ view: PreviewUIView, context: Context) {}
}
