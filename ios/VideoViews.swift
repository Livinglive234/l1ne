import SwiftUI
import AVFoundation
import CPJSIP

/// The other side's picture, or your own camera's, as PJSIP draws it: its view is put inside this one and filled to it.
struct VideoWindow: UIViewRepresentable {
    let call: Int32
    let preview: Bool

    func makeUIView(context: Context) -> Host { Host(call: call, preview: preview) }
    func updateUIView(_ view: Host, context: Context) { view.call = call; view.setNeedsLayout() }

    final class Host: UIView {
        var call: Int32
        private let preview: Bool
        private var timer: Timer?
        private weak var picture: UIView?

        init(call: Int32, preview: Bool) {
            self.call = call; self.preview = preview
            super.init(frame: .zero)
            clipsToBounds = true; isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError() }

        // the window appears, and learns the picture's size, a moment after the call's media does
        override func didMoveToWindow() {
            super.didMoveToWindow()
            timer?.invalidate()
            timer = window == nil ? nil : Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.setNeedsLayout() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            var remote: Int32 = -1, own: Int32 = -1
            if preview { _ = l1ne_video_preview(call) }
            guard l1ne_video_windows(call, &remote, &own) != 0 else { picture?.removeFromSuperview(); return }
            let wid = preview ? own : remote
            guard let pointer = l1ne_video_view(wid) else { return }
            let view = Unmanaged<UIView>.fromOpaque(pointer).takeUnretainedValue()
            var info = pjsua_vid_win_info()
            guard pjsua_vid_win_get_info(wid, &info) == 0 else { return }
            if view.superview !== self { addSubview(view); picture = view; pjsua_vid_win_set_show(wid, 1) }
            let w = CGFloat(info.size.w), h = CGFloat(info.size.h)
            defer {       // the camera's own preview is a layer inside its view that keeps the size it was made with: make it follow, or only a corner shows
                if preview { CATransaction.begin(); CATransaction.setDisableActions(true)
                    view.layer.sublayers?.forEach { $0.frame = view.bounds; ($0 as? AVCaptureVideoPreviewLayer)?.videoGravity = .resizeAspect }
                    CATransaction.commit() }
            }
            guard w > 0, h > 0 else { view.frame = bounds; return }
            let scale = min(bounds.width / w, bounds.height / h)          // the whole picture: nothing is cut off
            view.frame = CGRect(x: (bounds.width - w * scale) / 2, y: (bounds.height - h * scale) / 2, width: w * scale, height: h * scale)
        }
    }
}
