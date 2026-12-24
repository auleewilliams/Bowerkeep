import AVFoundation
import SwiftUI

/// Display the session's live layer. Never render or cache a freeze frame.
struct CameraPreview: UIViewRepresentable {
    let preview: AVCaptureVideoPreviewLayer

    func makeUIView(context: Context) -> Surface {
        Surface(preview: preview)
    }

    func updateUIView(_ view: Surface, context: Context) {
        view.setNeedsLayout()
    }

    final class Surface: UIView {
        private let preview: AVCaptureVideoPreviewLayer

        init(preview: AVCaptureVideoPreviewLayer) {
            self.preview = preview
            super.init(frame: .zero)
            layer.addSublayer(preview)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            preview.frame = bounds
            CATransaction.commit()
        }
    }
}
