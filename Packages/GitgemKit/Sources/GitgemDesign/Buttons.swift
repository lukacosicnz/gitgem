import SwiftUI

public nonisolated enum ButtonKind: Sendable { case plain, primary, quiet }

/// A button with a label. All buttons are a little lower than AppKit's, so that they fit into rows.
public struct PushButton: View {
    private let title: String, kind: ButtonKind, height: CGFloat, grows: Bool, tone: Tone?, action: () -> Void
    public init(_ title: String, kind: ButtonKind = .plain, height: CGFloat = 22, grows: Bool = false, tone: Tone? = nil, action: @escaping () -> Void) {
        self.title = title
        self.tone = tone
        self.kind = kind
        self.height = height
        self.grows = grows
        self.action = action
    }
    public var body: some View {
        Button(title, action: action).buttonStyle(CapStyle(kind: kind, height: height, corners: .all, grows: grows, padding: kind == .quiet ? 5 : 9, tone: tone, weight: tone == nil ? .medium : .bold))
    }
}

/// A button whose right end opens a menu with everything else that can be done.
public struct SplitButton: View {
    @State private var anchor = MenuAnchor()
    private let title: String, label: String, kind: ButtonKind, height: CGFloat, grows: Bool, image: NSImage?, isEnabled: Bool, action: () -> Void, menu: () -> [MenuEntry]

    /// `label` is for VoiceOver, where the title is too short to be understood on its own. `isEnabled` leaves out the menu, which may say why it isn't.
    public init(_ title: String, label: String? = nil, kind: ButtonKind = .plain, height: CGFloat = 22, grows: Bool = false, image: NSImage? = nil, isEnabled: Bool = true, action: @escaping () -> Void, menu: @escaping () -> [MenuEntry]) {
        self.title = title
        self.label = label ?? title
        self.kind = kind
        self.height = height
        self.grows = grows
        self.image = image
        self.isEnabled = isEnabled
        self.action = action
        self.menu = menu
    }
    public var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 5) {
                    if let image { Image(nsImage: image).resizable().frame(width: 15, height: 15) }
                    Text(title)
                }
            }
            .buttonStyle(CapStyle(kind: kind, height: height, corners: .leading, grows: grows, padding: image == nil ? 9 : 7))
            .disabled(!isEnabled)
            .accessibilityLabel(label)
            Rectangle().fill(kind == .primary ? AnyShapeStyle(.white.opacity(0.28)) : AnyShapeStyle(Palette.buttonLine)).frame(width: 1, height: height)
            Button { anchor.show(menu(), align: .trailing) } label: { IconView(.down, size: 8.5, weight: .semibold) }
                .buttonStyle(CapStyle(kind: kind, height: height, corners: .trailing, padding: 5.5))
                .accessibilityLabel("More for \(label)")
        }
        .fixedSize(horizontal: !grows, vertical: true)
        .menuAnchor(anchor)
    }
}

/// Shows what is chosen, and a menu to choose something else.
public struct PopupButton: View {
    @State private var anchor = MenuAnchor()
    private let title: String, label: String, image: NSImage?, height: CGFloat, isBare: Bool, tone: Tone?, menu: () -> [MenuEntry]
    /// `label` says what is being chosen, for VoiceOver. `isBare` leaves out the frame until the pointer is on it. With a `tone` it looks like the text next to it.
    public init(_ title: String, label: String, image: NSImage? = nil, height: CGFloat = 22, isBare: Bool = false, tone: Tone? = nil, menu: @escaping () -> [MenuEntry]) {
        self.tone = tone
        self.title = title
        self.label = label
        self.image = image
        self.height = height
        self.isBare = isBare
        self.menu = menu
    }
    public var body: some View {
        Button { anchor.show(menu()) } label: {
            HStack(spacing: 5) {
                if let image { Image(nsImage: image).resizable().frame(width: 15, height: 15) }
                Text(title).lineLimit(1)
                IconView(.upDown, size: 8.5, weight: .semibold).foregroundStyle(Palette.secondary)
            }
        }
        .buttonStyle(CapStyle(kind: isBare ? .quiet : .plain, height: height, corners: .all, padding: 7, tone: tone ?? Palette.text, weight: tone == nil ? .medium : .regular))
        .menuAnchor(anchor)
        .accessibilityLabel(label)
        .accessibilityValue(title)
    }
}

/// Just an icon. `label` is its tooltip and what VoiceOver says.
public struct IconButton: View {
    private let icon: Icon, label: String, size: CGFloat, box: CGFloat, tone: Tone, action: () -> Void
    public init(_ icon: Icon, _ label: String, size: CGFloat = 13, box: CGFloat = 24, tone: Tone = Palette.secondary, action: @escaping () -> Void) {
        self.icon = icon
        self.label = label
        self.size = size
        self.box = box
        self.tone = tone
        self.action = action
    }
    public var body: some View {
        Button(action: action) { IconView(icon, size: size) }
            .buttonStyle(BareStyle(width: box, height: box, tone: tone))
            .help(label)
            .accessibilityLabel(label)
    }
}

/// An icon that opens a menu.
public struct IconMenuButton: View {
    @State private var anchor = MenuAnchor()
    private let icon: Icon, label: String, size: CGFloat, box: CGFloat, menu: () -> [MenuEntry]
    public init(_ icon: Icon, _ label: String, size: CGFloat = 13, box: CGFloat = 24, menu: @escaping () -> [MenuEntry]) {
        self.icon = icon
        self.label = label
        self.size = size
        self.box = box
        self.menu = menu
    }
    public var body: some View { IconButton(icon, label, size: size, box: box) { anchor.show(menu(), align: .trailing) }.menuAnchor(anchor) }
}

private struct BareStyle: ButtonStyle {
    let width: CGFloat, height: CGFloat, tone: Tone
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(tone)
            .frame(width: width, height: height)
            .background(isHovered && isEnabled || configuration.isPressed ? AnyShapeStyle(Palette.hover) : AnyShapeStyle(.clear), in: .rect(cornerRadius: Metrics.radius))
            .contentShape(.rect)
            .onHover { isHovered = $0 }
            .opacity(isEnabled ? 1 : 0.45)
    }
}

/// The frame of a button, or of one end of a split button.
struct CapStyle: ButtonStyle {
    nonisolated enum Corners { case all, leading, trailing }
    let kind: ButtonKind, height: CGFloat, corners: Corners
    var grows = false
    var padding: CGFloat = 9
    var tone: Tone?
    var weight = Font.Weight.medium
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: corners == .trailing ? 0 : Metrics.radius, bottomLeadingRadius: corners == .trailing ? 0 : Metrics.radius,
                                           bottomTrailingRadius: corners == .leading ? 0 : Metrics.radius, topTrailingRadius: corners == .leading ? 0 : Metrics.radius, style: .continuous)
        configuration.label
            .font(.system(size: Metrics.small, weight: weight))
            .lineLimit(1)
            .foregroundStyle(ink)
            .padding(.horizontal, padding)
            .frame(maxWidth: grows ? .infinity : nil)
            .frame(height: height)
            .background { shape.fill(fill).brightness(configuration.isPressed ? (scheme == .dark ? 0.1 : -0.1) : isHovered ? (scheme == .dark ? 0.045 : -0.03) : 0) }
            .overlay { if kind == .plain { Edge(corners: corners).stroke(Palette.buttonLine, lineWidth: 1) } }
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { isHovered = $0 }
    }
    private var ink: AnyShapeStyle {
        if let tone { return AnyShapeStyle(tone) }
        return switch kind {
        case .plain: AnyShapeStyle(Palette.text)
        case .primary: AnyShapeStyle(Palette.onAccent)
        case .quiet: AnyShapeStyle(Palette.accentText)
        }
    }
    private var fill: AnyShapeStyle {
        switch kind {
        case .plain: AnyShapeStyle(Palette.button)
        case .primary: AnyShapeStyle(Palette.accent)
        case .quiet: isHovered ? AnyShapeStyle(Palette.hover) : AnyShapeStyle(.clear)
        }
    }
}

/// The outline, open where the two ends of a split button meet.
private nonisolated struct Edge: Shape {
    let corners: CapStyle.Corners
    func path(in rect: CGRect) -> Path {
        let box = rect.insetBy(dx: 0.5, dy: 0.5), radius = Metrics.radius - 0.5
        if corners == .all { return Path(roundedRect: box, cornerRadius: radius, style: .continuous) }
        var path = Path()
        let leading = corners == .leading, near = leading ? box.minX : box.maxX, far = leading ? rect.maxX : rect.minX
        path.move(to: CGPoint(x: far, y: box.minY))
        path.addArc(tangent1End: CGPoint(x: near, y: box.minY), tangent2End: CGPoint(x: near, y: box.midY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: near, y: box.maxY), tangent2End: CGPoint(x: far, y: box.maxY), radius: radius)
        path.addLine(to: CGPoint(x: far, y: box.maxY))
        return path
    }
}
