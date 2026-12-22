import SwiftUI

/// Tells when a pushed screen has fully arrived and when it starts to leave. `onAppear` and
/// `onDisappear` come at the other ends of those transitions, with the screen underneath in view.
struct ScreenPresence: UIViewControllerRepresentable {
    let onArrived: () -> Void
    let onLeaving: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onArrived = onArrived
        controller.onLeaving = onLeaving
    }

    final class Controller: UIViewController {
        var onArrived: () -> Void = {}
        var onLeaving: () -> Void = {}

        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
        }

        /// Also after a swipe back that was let go of too early.
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            onArrived()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            // Something presented over the whole screen makes this one disappear too, but it isn't leaving.
            // (`isMovingFromParent` can't tell: a NavigationStack swaps its screens without setting it.)
            if presentedViewController == nil { onLeaving() }
        }
    }
}
