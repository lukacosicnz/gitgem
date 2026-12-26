import GitgemDesign
import GitgemModel
import SwiftUI

extension AppIcon {
    var title: String { rawValue.capitalized }
    var image: NSImage? { Self.images[self] }

    private static let images = allCases.reduce(into: [AppIcon: NSImage]()) { images, icon in
        let url = Bundle.module.url(forResource: icon.title, withExtension: "icns", subdirectory: "AppIcons")
        images[icon] = url.map(NSImage.init(byReferencing:))
    }
}

struct IconSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ViewThatFits(in: .vertical) {
            picker(size: 108, spacing: 32)
            picker(size: 88, spacing: 16)
            picker(size: 70, spacing: 8)
        }
        .padding(.horizontal, 32)
    }

    private func picker(size: CGFloat, spacing: CGFloat) -> some View {
        VStack(spacing: spacing) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: spacing / 2) {
                ForEach(AppIcon.allCases, id: \.self) { icon in
                    choice(icon, size: size, selected: model.settings.appIcon == icon)
                }
            }
            HStack {
                Text("Shown in the Dock while Gitgem is running.").foregroundStyle(Palette.secondary)
                Spacer()
                Button("Restore Default") { model.settings.appIcon = .bundled }
                    .disabled(model.settings.appIcon == .bundled)
            }
        }
        .padding(.vertical, spacing)
    }

    private func choice(_ icon: AppIcon, size: CGFloat, selected: Bool) -> some View {
        Button { model.settings.appIcon = icon } label: {
            VStack(spacing: 0) {
                if let image = icon.image {
                    Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
                }
                Text(icon.title).fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(selected ? Palette.accentText : Palette.text)
            }
            .padding(.top, 4)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
            .rowBackground(isSelected: selected, radius: 14)
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Palette.onAccent, Palette.accent)
                        .background(Palette.accentSoft, in: .circle)
                        .padding(6)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(icon.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
