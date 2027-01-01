import SwiftUI

/// A big look at one file, with its details. Nothing here opens or runs it.
struct Preview: View {
    let model: Model
    let shown: Model.Shown
    var swap: () -> Void
    var reveal: () -> Void
    @State private var details: Details?
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { space in
            let narrow = space.size.width < 620
            let room = CGSize(width: min(space.size.width - (narrow ? 24 : 150), 1180), height: space.size.height - (narrow ? 290 : 196))
            ZStack {
                Color(hex: 0x050408, 0.72).contentShape(Rectangle()).onTapGesture { model.closePreview() }
                VStack(spacing: 0) {
                    content(room).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous)).padding(12)
                    foot(narrow).padding(.horizontal, 20).padding(.bottom, 18).padding(.top, 2)
                }
                .frame(width: width(room, narrow))
                .card()
                .gesture(DragGesture(minimumDistance: 24).onEnded { drag in
                    if abs(drag.translation.width) > abs(drag.translation.height) { model.turn(drag.translation.width < 0 ? 1 : -1) }
                    else if drag.translation.height > 80 { model.closePreview() }
                })
                if shown.of > 1, !narrow {
                    HStack {
                        arrow("chevron.left", "Previous", -1)
                        Spacer()
                        arrow("chevron.right", "Next", 1)
                    }.padding(.horizontal, 16)
                }
                VStack {
                    ZStack {
                        if shown.of > 1 { Text("\(shown.at + 1) of \(shown.of)").font(.system(size: 14)).foregroundStyle(Color(hex: 0xd5cee2)) }
                        HStack {
                            Spacer()
                            Button { model.closePreview() } label: { Image(systemName: "xmark") }.buttonStyle(RoundGlass()).accessibilityLabel("Close")
                        }
                    }.padding(.horizontal, 16).padding(.top, 12)
                    Spacer()
                }
            }
            .frame(width: space.size.width, height: space.size.height)
        }
        .task(id: shown.item.id) {
            details = nil
            let item = shown.item, scale = scale
            let found = await Task.detached { await Files.details(item, scale: scale) }.value
            if !Task.isCancelled { details = found }
        }
    }

    private func fitted(_ room: CGSize) -> CGSize {
        guard let size = details?.size, size.width > 0, size.height > 0 else { return .zero }
        let k = min(1, room.width / size.width, room.height / size.height)
        return CGSize(width: size.width * k, height: size.height * k)
    }

    private func width(_ room: CGSize, _ narrow: Bool) -> CGFloat {
        if narrow { return room.width }
        if details?.picture != nil { return max(560, fitted(room).width + 24) }
        return details?.text != nil ? min(760, room.width) : 560
    }

    @ViewBuilder
    private func content(_ room: CGSize) -> some View {
        if let picture = details?.picture {
            let size = fitted(CGSize(width: room.width - 24, height: room.height))
            Image(picture: picture).resizable().interpolation(.high)
                .frame(width: size.width, height: size.height)
                .frame(maxWidth: .infinity, minHeight: 120).background(Color(hex: 0x0b090f))
                .accessibilityLabel(shown.item.name)
        } else if let text = details?.text {
            ScrollView {
                Text(verbatim: text).font(.system(size: 14)).lineSpacing(4).foregroundStyle(Color(hex: 0xe9e4f4))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .topLeading).padding(18)
            }
            .frame(height: min(room.height, 420)).background(Color(hex: 0x120e1b))
        } else {
            ZStack {
                if let icon = details?.icon { Image(picture: icon).resizable().interpolation(.high).scaledToFit().frame(width: 168, height: 168) }
                else if details != nil { Text(verbatim: shown.item.ext).font(.system(size: 54, weight: .bold)).foregroundStyle(Color(hex: 0xcdbcf7)) }
            }
            .frame(maxWidth: .infinity).frame(height: 250).background(Color(hex: 0x120e1b))
        }
    }

    @ViewBuilder
    private func foot(_ narrow: Bool) -> some View {
        let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(spacing: 16))
        layout {
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: shown.item.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
                Text(verbatim: details?.line ?? " ").font(.system(size: 13)).foregroundStyle(Color(hex: 0xcfc8dd)).lineLimit(narrow ? 2 : 1)
                Text(verbatim: details?.place ?? " ").font(.system(size: 13)).foregroundStyle(Color(hex: 0xa9a1ba)).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                if shown.mine {
                    Button { model.removeShown() } label: { Text("Remove").frame(maxWidth: narrow ? .infinity : nil) }.buttonStyle(Glass())
                    Button(action: swap) { Text("Swap").frame(maxWidth: narrow ? .infinity : nil) }.buttonStyle(Glass(main: true))
                } else {
                    Button(action: reveal) { Text(Home.reveal).frame(maxWidth: narrow ? .infinity : nil) }.buttonStyle(Glass())
                }
            }
        }
    }

    private func arrow(_ glyph: String, _ name: String, _ by: Int) -> some View {
        Button { model.turn(by) } label: { Image(systemName: glyph) }.buttonStyle(RoundGlass()).accessibilityLabel(name)
    }
}
