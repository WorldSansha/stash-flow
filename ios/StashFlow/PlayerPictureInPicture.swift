import AVKit
import Combine
import SwiftUI

@MainActor
final class PlayerPictureInPicture: NSObject, ObservableObject, @preconcurrency AVPictureInPictureControllerDelegate {
    @Published private(set) var possible = false
    @Published private(set) var active = false
    @Published var failure: String?
    private var controller: AVPictureInPictureController?
    private var observation: AnyCancellable?

    func attach(_ layer: AVPlayerLayer) {
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let control = AVPictureInPictureController(playerLayer: layer) else { return }
        controller = control
        control.delegate = self
        observation = control.publisher(for: \.isPictureInPicturePossible)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in self?.possible = value }
    }

    func toggle() {
        if active { stop() }
        else if possible { controller?.startPictureInPicture() }
    }

    func stop() { controller?.stopPictureInPicture() }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        active = true
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        active = false
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        active = false
        failure = error.localizedDescription
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        // The full-screen player stays mounted for the entire PiP session.
        done(true)
    }
}

struct FullPlayerSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var video: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    let player: AVPlayer
    let gravity: AVLayerVideoGravity
    let pip: PlayerPictureInPicture

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.video.player = player
        view.video.videoGravity = gravity
        pip.attach(view.video)
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        if view.video.player !== player { view.video.player = player }
        view.video.videoGravity = gravity
    }

    static func dismantleUIView(_ view: Surface, coordinator: ()) { view.video.player = nil }
}
