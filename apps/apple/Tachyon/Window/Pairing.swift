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
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Pair a device").font(.system(size: 21, weight: .semibold))
                Spacer()
                Button { model.pairing = false } label: { Image(systemName: "xmark") }.buttonStyle(RoundGlass()).accessibilityLabel("Close")
            }
            quiet("Show a code on one device and type it on the other. You only do this once.")

            heading("Show a code here")
            if model.code.isEmpty {
                Button("Show code") { model.showCode() }.buttonStyle(Glass())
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
        .foregroundStyle(.white)
        .padding(22)
        .onAppear(perform: choose)
        .onChange(of: model.strangers) { choose() }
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
