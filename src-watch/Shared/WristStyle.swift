// Sundial for the wrist — the palette, carried over from ../src/Theme.swift.
//
// The watch is always dark, so the dark variants are the ones that come across: honey gold on the
// left dial, apricot pink on the right, coral for the sun and the session dial. One colour per
// side, fixed, so a glance tells which dial is which without reading the label.

import SwiftUI

enum WristStyle {
    static let honey   = Color(red: 0.949, green: 0.729, blue: 0.298)   // left dial: the five-hour allowance
    static let apricot = Color(red: 0.925, green: 0.545, blue: 0.588)   // right dial: the tightest weekly limit
    static let coral   = Color(red: 0.914, green: 0.596, blue: 0.451)   // the sun, the session dial
    static let track   = Color.white.opacity(0.14)

    /// The colour of the dial in a given position, or of a session's context arc.
    static func dial(_ side: Side) -> Color {
        switch side {
        case .left: return honey
        case .right: return apricot
        case .session: return coral
        }
    }
    enum Side { case left, right, session }
}
