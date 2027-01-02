import SwiftUI

/// The app's own button: dark glass, or bright for the main action.
struct Glass: ButtonStyle {
    var main = false
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, main: main) }
}

private struct Face: View {
    let configuration: ButtonStyleConfiguration
    let main: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        configuration.label
            .font(.system(size: 15, weight: main ? .semibold : .medium))
            .lineLimit(1)
            .foregroundStyle(main ? Color(hex: 0x141118) : Color(hex: 0xeeebf5))
            .padding(.horizontal, main ? 20 : 15)
            .frame(minWidth: 44, minHeight: 44)
            .background(main ? Color(hex: configuration.isPressed ? 0xcfc8dd : 0xece8f3) : Color.white.opacity(configuration.isPressed ? 0.20 : 0.105), in: shape)
            .overlay(shape.strokeBorder(main ? Color.white : Color.white.opacity(0.16), lineWidth: 1))
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.45)
    }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }
}

struct RoundGlass: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(Color(hex: configuration.isPressed ? 0x453a5e : 0x241d33, 0.92), in: Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
            .contentShape(Circle())
    }
}

/// A flat sheet of dark glass. No gradients, so there is nothing to band.
struct Card: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        content
            .background(Color(hex: 0x1c1628, 0.96), in: shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.19), lineWidth: 1))
            .contentShape(shape)
    }
}

extension View {
    func card() -> some View { modifier(Card()) }
}

/// One file as it floats around the globe.
struct TileView: View, Equatable {
    let item: Item
    let thumb: Picture?
    let focused: Bool

    nonisolated static func == (a: TileView, b: TileView) -> Bool { a.item == b.item && a.thumb === b.thumb && a.focused == b.focused }

    private var size: CGSize {
        if let thumb, thumb.size.width > 0, thumb.size.height > 0 {
            let aspect = thumb.size.width / thumb.size.height
            return aspect >= 1 ? CGSize(width: 128, height: max(56, 128 / aspect)) : CGSize(width: max(56, 128 * aspect), height: 128)
        }
        return item.group == "text" ? CGSize(width: 132, height: 92) : CGSize(width: 94, height: 114)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        ZStack {
            // A soft contact shadow in a few crisp steps.
            ForEach(0..<4, id: \.self) { k in
                RoundedRectangle(cornerRadius: 12 + CGFloat(k) * 2, style: .continuous).fill(Color.black.opacity(0.11))
                    .padding(-CGFloat(k) * 2).offset(y: 3)
            }
            shape.fill(Color(hex: 0x1f1a30))
            if let thumb {
                Image(picture: thumb).resizable().interpolation(.high).scaledToFill()
                    .frame(width: size.width - 6, height: size.height - 6)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else if item.group == "text" {
                Text(verbatim: item.words.isEmpty ? item.name : item.words)
                    .font(.system(size: 13)).foregroundStyle(Color(hex: 0xf4f1fa))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(12)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: item.ext).font(.system(size: 21, weight: .bold)).foregroundStyle(Color(hex: 0xcdbcf7)).lineLimit(1).minimumScaleFactor(0.6)
                    Spacer(minLength: 4)
                    Text(verbatim: item.name).font(.system(size: 12)).foregroundStyle(Color(hex: 0xf4f1fa)).lineLimit(2).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(11)
            }
            shape.strokeBorder(focused ? Color(hex: 0xb9a2ee) : Color.white.opacity(0.27), lineWidth: 1)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// Everything that moves around the globe. Redrawn on every frame while something moves.
struct Floating: View {
    let model: Model
    let files: Files

    var body: some View {
        let stage = model.stage
        let _ = stage.frame
        ZStack {
            ForEach(stage.lights.indices, id: \.self) { i in
                let light = stage.lights[i]
                if light.opacity > 0.01 {
                    ZStack {
                        Circle().fill(Color(hex: 0x7c4ddb, 0.29)).frame(width: 13, height: 13)
                        Circle().fill(Color(hex: 0xf6f1ff)).frame(width: 6, height: 6)
                    }
                    .opacity(light.opacity).position(x: light.x, y: light.y).zIndex(150)
                }
            }
            ForEach(stage.tiles) { place($0, focused: stage.focused == $0.id, mine: true) }
            ForEach(stage.landed) { place($0, focused: false, mine: false) }
            ForEach(stage.piles) { label($0) }
            ForEach(stage.arrivals) { label($0) }
        }
    }

    @ViewBuilder
    private func place(_ tile: Tile, focused: Bool, mine: Bool) -> some View {
        let p = tile.pose
        if tile.shown, p.opacity > 0.01 {
            TileView(item: tile.item, thumb: files.thumbs[tile.item.path], focused: focused).equatable()
                .allowsHitTesting(false)
                .overlay(alignment: .topTrailing) {
                    if focused, mine {
                        Button { model.stage.remove(tile.id) } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
                            .buttonStyle(RoundGlass()).scaleEffect(0.66).offset(x: 20, y: -20)
                            .accessibilityLabel("Remove \(tile.item.name)")
                    }
                }
                .scaleEffect(x: p.size * p.stretch, y: p.size / p.stretch)
                .rotationEffect(.degrees(p.turn))
                .opacity(p.opacity)
                .position(x: p.x, y: p.y)
                .zIndex(p.depth)
                .task(id: tile.item.path) { await files.want(tile.item) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tile.item.name)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { model.show(tile.id, mine: mine) }
        }
    }

    @ViewBuilder
    private func label(_ pile: Pile) -> some View {
        let p = pile.tag.pose
        if p.opacity > 0.01 {
            Text(verbatim: pile.label)
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color(hex: 0xefeaf9))
                .padding(.horizontal, 11).frame(height: 26)
                .background(Color(hex: 0x17121f, 0.9), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.17), lineWidth: 1))
                .opacity(p.opacity).position(x: p.x, y: p.y).zIndex(p.depth)
                .allowsHitTesting(false)
        }
    }
}

/// A phone's own color, the same one its screen wears. Computers have none, so they get Tachyon's purple.
/// Filled when the device is there, and only a ring when it isn't.
struct Dot: View {
    let tint: String?
    let near: Bool
    var size: CGFloat = 14

    var body: some View {
        let color = Color(hex: tint.flatMap { UInt32($0.dropFirst(), radix: 16) } ?? 0xa98be8)
        Circle().fill(near ? color : .clear).overlay(Circle().strokeBorder(color.opacity(near ? 1 : 0.55), lineWidth: 2))
            .frame(width: size, height: size).accessibilityHidden(true)
    }
}
