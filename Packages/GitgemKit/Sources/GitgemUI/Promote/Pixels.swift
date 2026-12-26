import CoreGraphics

/// Makes thin lines sharp. Each is an odd number of pixels wide with its middle in the middle of a pixel, so that lines,
/// bars and dots of any width can lie on one another.
nonisolated struct Pixels {
    let scale: CGFloat
    init(_ scale: CGFloat) { self.scale = max(1, scale) }
    func width(_ points: CGFloat) -> CGFloat { (2 * (points * scale / 2).rounded(.down) + 1) / scale }
    func middle(_ point: CGFloat) -> CGFloat { ((point * scale).rounded(.down) + 0.5) / scale }

    /// A circle around a point that `middle` gave.
    func dot(_ x: CGFloat, _ y: CGFloat, radius: CGFloat) -> CGRect {
        let size = width(radius * 2)
        return CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size)
    }
}
