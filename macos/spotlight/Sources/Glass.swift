// Rex's glass, without its theme colours: the window background is the
// system's glass material and the lists let it show through. Text,
// selection and buttons keep the system's own colours, and light or dark
// follows the Mac's setting.

import SwiftUI

extension View {
    func glassWindow() -> some View {
        self
            .scrollContentBackground(.hidden)
            .containerBackground(.ultraThinMaterial, for: .window)
    }
}
