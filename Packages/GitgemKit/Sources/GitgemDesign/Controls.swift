import SwiftUI

/// Two or more choices next to each other, one of them on.
public struct Segments<Value: Hashable, Label: View>: View {
    private let values: [Value], height: CGFloat, padding: CGFloat, label: (Value, Bool) -> Label
    @Binding private var selection: Value
    public init(_ values: [Value], selection: Binding<Value>, height: CGFloat = 22, padding: CGFloat = 10, @ViewBuilder label: @escaping (Value, _ isOn: Bool) -> Label) {
        self.values = values
        self.height = height
        self.padding = padding
        self.label = label
        _selection = selection
    }
    public var body: some View {
        HStack(spacing: 1) {
            ForEach(values, id: \.self) { value in
                let isOn = value == selection
                Button { selection = value } label: {
                    label(value, isOn).padding(.horizontal, padding).frame(height: height)
                        .background {
                            if isOn { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Palette.segmentOn).shadow(color: .black.opacity(0.18), radius: 1, y: 1) }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Palette.segment, in: .rect(cornerRadius: 8, style: .continuous))
        .fixedSize()
    }
}

public struct Checkbox: View {
    public enum Mark { case on, off, mixed }
    private let mark: Mark, label: String, action: () -> Void
    public init(_ mark: Mark, label: String, action: @escaping () -> Void) {
        self.mark = mark
        self.label = label
        self.action = action
    }
    public var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(mark == .off ? AnyShapeStyle(Palette.button) : AnyShapeStyle(Palette.accent))
                .overlay { if mark == .off { RoundedRectangle(cornerRadius: 3.5, style: .continuous).strokeBorder(Palette.buttonLine) } }
                .overlay {
                    switch mark {
                    case .on: Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.onAccent)
                    case .mixed: Capsule().fill(Palette.onAccent).frame(width: 7, height: 1.6)
                    case .off: EmptyView()
                    }
                }
                .frame(width: 13, height: 13)
                .padding(4)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(-4)
        .accessibilityLabel(label)
        .accessibilityValue(mark == .on ? "on" : mark == .off ? "off" : "partly on")
        .accessibilityAddTraits(.isToggle)
    }
}

/// A thin line between parts of the window.
public struct Hairline: View {
    private let axis: Axis
    public init(_ axis: Axis = .horizontal) { self.axis = axis }
    public var body: some View { Rectangle().fill(Palette.line).frame(width: axis == .vertical ? 1 : nil, height: axis == .horizontal ? 1 : nil).accessibilityHidden(true) }
}

/// "aeonmake/backend", with the folder quieter than the name.
public struct RepoName: View {
    private let folder: String, name: String, weight: Font.Weight
    public init(folder: String, name: String, weight: Font.Weight = .semibold) {
        self.folder = folder
        self.name = name
        self.weight = weight
    }
    public var body: some View {
        Text("\(Text(folder).foregroundStyle(Palette.secondary))\(Text(name).fontWeight(weight).foregroundStyle(Palette.text))").lineLimit(1)
    }
}

/// How many lines were added and removed.
public struct LineCounts: View {
    private let added: Int, removed: Int
    public init(added: Int, removed: Int) {
        self.added = added
        self.removed = removed
    }
    public var body: some View {
        HStack(spacing: 7) {
            if added > 0 { Text(verbatim: "+" + added.formatted(.number.locale(Locale(identifier: "en_US")))).foregroundStyle(Palette.added) }
            if removed > 0 { Text(verbatim: "−" + removed.formatted(.number.locale(Locale(identifier: "en_US")))).foregroundStyle(Palette.removed) }
        }
        .font(.code)
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement()
        .accessibilityLabel("\(added) added, \(removed) removed")
    }
}

public extension View {
    /// Tints a row while the pointer is on it, or while it is selected.
    func rowBackground(isSelected: Bool = false, radius: CGFloat = Metrics.radius) -> some View { modifier(RowBackground(isSelected: isSelected, radius: radius)) }
}

private struct RowBackground: ViewModifier {
    let isSelected: Bool, radius: CGFloat
    @State private var isHovered = false
    func body(content: Content) -> some View {
        content
            .background(isSelected ? AnyShapeStyle(Palette.accentSoft) : isHovered ? AnyShapeStyle(Palette.hover) : AnyShapeStyle(.clear), in: .rect(cornerRadius: radius, style: .continuous))
            .contentShape(.rect)
            .onHover { isHovered = $0 }
    }
}
