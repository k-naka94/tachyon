import SwiftUI

struct Pairing: View {
    let model: Model
    @Binding var name: String
    var copy: (String) -> Void
    @State private var at = ""
    @State private var typed = ""
    @FocusState private var typing: Bool

    private var ready: Bool { !model.joining && !at.isEmpty && typed.count > 11 }

    var body: some View {
        Group { if model.invite.isEmpty { codes } else { phone } }
            .foregroundStyle(.white)
            .padding(22)
            .onAppear(perform: choose)
            .onChange(of: model.strangers) { choose() }
    }

    private var phone: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Pair an iPhone").font(.system(size: 21, weight: .semibold))
                Spacer()
                Button { model.pairing = false } label: { Image(systemName: "xmark") }.buttonStyle(RoundGlass()).accessibilityLabel("Close")
            }
            quiet("Point the iPhone's camera at this code and open it in Safari. The iPhone has to be on the same network, with iOS 26.4 or newer.")
            Squares(rows: model.invite).frame(width: 260, height: 260).frame(maxWidth: .infinity)
            quiet("Works for 15 minutes, for one iPhone.")
            Button("Back") { model.endInvite() }.buttonStyle(Glass()).frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    private var codes: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Pair a device").font(.system(size: 21, weight: .semibold))
                Spacer()
                Button { model.pairing = false } label: { Image(systemName: "xmark") }.buttonStyle(RoundGlass()).accessibilityLabel("Close")
            }
            quiet("Show a code on one device and type it on the other. You only do this once.")

            heading("Show a code here")
            if model.code.isEmpty {
                HStack(spacing: 8) {
                    Button("Show code") { model.showCode() }.buttonStyle(Glass())
                    #if os(macOS)
                    Button("iPhone") { model.invitePhone() }.buttonStyle(Glass())
                    #endif
                }
            } else {
                HStack(spacing: 12) {
                    Text(verbatim: model.code).font(.system(size: 28, weight: .bold, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.6).textSelection(.enabled)
                    Button("Copy") { copy(model.code) }.buttonStyle(Glass())
                }
                quiet("Works for 5 minutes, for one device." + (model.address.isEmpty ? "" : " If that device asks for an address, it's \(model.address)."))
            }
            #if os(iOS)
            HStack(spacing: 8) {
                quiet("Others see it as").fixedSize()
                field("Name", $name)
            }
            #endif
            Rectangle().fill(Color.white.opacity(0.13)).frame(height: 1)

            heading("Type a code from another device")
            if !model.strangers.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.strangers) { other in
                            Button(other.name) { at = other.at; typing = true }.buttonStyle(Glass(main: at == other.at))
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                field("192.168.1.20", $at).frame(width: 148)
                field("Code", $typed).focused($typing).onSubmit(go)
            }
            HStack {
                Text(verbatim: model.problem).font(.system(size: 14)).foregroundStyle(Color(hex: 0xffb4c0)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(model.joining ? "Pairing" : "Pair", action: go).buttonStyle(Glass(main: true)).disabled(!ready)
            }
        }
    }

    private func go() { if ready { model.join(at: at, code: typed) } }
    private func choose() {
        let showing = model.strangers.filter(\.pairing)
        if at.isEmpty, showing.count == 1 { at = showing[0].at }
    }
    private func heading(_ text: String) -> some View { Text(text).font(.system(size: 15, weight: .semibold)) }
    private func quiet(_ text: String) -> some View { Text(verbatim: text).font(.system(size: 14)).foregroundStyle(Color(hex: 0xcfc8dd)).fixedSize(horizontal: false, vertical: true) }
    private func field(_ hint: String, _ text: Binding<String>) -> some View {
        TextField(hint, text: text)
            .textFieldStyle(.plain).font(.system(size: 16)).autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .padding(.horizontal, 12).frame(height: 44)
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
    }
}

/// A code for a camera to scan, with its quiet white edge.
private struct Squares: View {
    let rows: [String]
    var body: some View {
        Canvas { context, size in
            let dot = (size.width / CGFloat(rows.count + 8)).rounded(.down)
            let edge = (size.width - dot * CGFloat(rows.count)) / 2
            var dark = Path()
            for (y, row) in rows.enumerated() {
                for (x, c) in row.enumerated() where c == "1" { dark.addRect(CGRect(x: edge + CGFloat(x) * dot, y: edge + CGFloat(y) * dot, width: dot, height: dot)) }
            }
            context.fill(dark, with: .color(Color(hex: 0x0b0714)))
        }
        .background(.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityLabel("Code for the iPhone to scan")
    }
}
