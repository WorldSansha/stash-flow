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

    deinit {
        observation?.cancel()
        controller?.delegate = nil
    }

    func attach(_ layer: AVPlayerLayer) {
        detach()
        guard AVPictureInPictureController.isPictureInPictureSupported(),
              let control = AVPictureInPictureController(playerLayer: layer) else { return }
        controller = control
        control.delegate = self
        observation = control.publisher(for: \.isPictureInPicturePossible)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in self?.possible = value }
    }

    func detach() {
        controller?.stopPictureInPicture()
        controller?.delegate = nil
        controller = nil
        observation?.cancel()
        observation = nil
        possible = false
        active = false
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
        weak var pip: PlayerPictureInPicture?
    }

    let player: AVPlayer
    let gravity: AVLayerVideoGravity
    let pip: PlayerPictureInPicture

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        view.video.player = player
        view.video.videoGravity = gravity
        view.pip = pip
        pip.attach(view.video)
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {
        if view.video.player !== player { view.video.player = player }
        view.video.videoGravity = gravity
        view.pip = pip
    }

    static func dismantleUIView(_ view: Surface, coordinator: ()) {
        view.pip?.detach()
        view.pip = nil
        view.video.player = nil
    }
}
