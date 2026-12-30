//
//  MPVVideoViewWrapper.swift
//  FlixorMac
//
//  Hosts the video view in an NSViewController so it can be moved into the PiP window
//

import SwiftUI
import AppKit

// MARK: - MPV Video View Wrapper (for PiP support)

struct MPVVideoViewWrapper: NSViewControllerRepresentable {
    let engine: PlaybackEngine
    @Binding var isPiPActive: Bool
    @Binding var mpvPiPViewController: NSViewController?

    func makeNSViewController(context: Context) -> NSViewController {
        let viewController = MPVPiPViewController()
        viewController.engine = engine
        viewController.isPiPActiveBinding = $isPiPActive

        // Store the view controller for PiP control
        DispatchQueue.main.async {
            self.mpvPiPViewController = viewController
        }

        return viewController
    }

    func updateNSViewController(_ nsViewController: NSViewController, context: Context) {
        if let pipVC = nsViewController as? MPVPiPViewController {
            pipVC.engine = engine
        }
    }

    class MPVPiPViewController: NSViewController {
        var engine: PlaybackEngine?
        var isPiPActiveBinding: Binding<Bool>?
        private(set) var hostingView: NSHostingView<PlayerVideoView>?

        override func loadView() {
            guard let engine = engine else {
                view = NSView()
                return
            }

            // Create the video view hosting view
            let hosting = NSHostingView(rootView: PlayerVideoView(engine: engine))
            hosting.translatesAutoresizingMaskIntoConstraints = false
            self.hostingView = hosting
            view = hosting
        }

        // Extract the actual PlayerVideoHostView from the hosting view hierarchy
        func getVideoHostView() -> PlayerVideoHostView? {
            // The NSHostingView contains the PlayerVideoHostView as a subview
            return findVideoHostView(in: hostingView)
        }

        private func findVideoHostView(in view: NSView?) -> PlayerVideoHostView? {
            guard let view = view else { return nil }

            // Check if this is the PlayerVideoHostView
            if let hostView = view as? PlayerVideoHostView {
                return hostView
            }

            // Recursively search subviews
            for subview in view.subviews {
                if let hostView = findVideoHostView(in: subview) {
                    return hostView
                }
            }

            return nil
        }
    }
}
