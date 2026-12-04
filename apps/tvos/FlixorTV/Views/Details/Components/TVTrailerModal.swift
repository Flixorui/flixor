import SwiftUI

/// Trailer playback opened from Details. Plays natively, full screen
/// (see `StageTrailerScreen`).
struct TVTrailerModal: View {
    let trailer: TVTrailer
    let onClose: () -> Void

    var body: some View {
        StageTrailerScreen(trailer: trailer, onClose: onClose)
            .flixorAppearance()
    }
}
