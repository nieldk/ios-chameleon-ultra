import ChameleonKit
import SwiftUI

struct SlotsView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(model.slots) { s in
            NavigationLink {
                SlotDetailView(index: s.id)
            } label: {
                VStack(alignment: .leading) {
                    Text("Slot \(s.id + 1)\(s.id == model.active ? " (active)" : "")").bold()
                    row("HF", s.hfType, s.hfNick, s.hfEnabled)
                    row("LF", s.lfType, s.lfNick, s.lfEnabled)
                }
            }
        }
        .navigationTitle("Slots")
        .refreshable { model.run { try await model.refresh() } }
    }

    private func row(_ band: String, _ type: UInt16, _ nick: String, _ on: Bool) -> some View {
        Text("\(band): \(TagType.name(type))\(nick.isEmpty ? "" : " · " + nick)")
            .font(.caption)
            .foregroundStyle(on ? Color.primary : Color.secondary)
    }
}

struct SlotDetailView: View {
    @EnvironmentObject var model: AppModel
    let index: Int
    @State private var hfNick = ""
    @State private var lfNick = ""
    @State private var emID = ""

    var body: some View {
        Form {
            if let s = model.slots.first(where: { $0.id == index }) {
                Button(index == model.active ? "Active slot" : "Make active") {
                    change { try await model.client.setActiveSlot(index) }
                }
                .disabled(index == model.active)
                section("HF", .hf, s.hfType, s.hfEnabled, TagType.hf, $hfNick)
                section("LF", .lf, s.lfType, s.lfEnabled, TagType.lf, $lfNick)
                if index == model.active, (100...104).contains(s.lfType) {
                    Section("EM410x ID (hex)") {
                        hexField($emID)
                        Button("Write to slot") {
                            guard let id = Data(hex: emID), id.count == (s.lfType == 104 ? 13 : 5) else {
                                model.error = "ID must be \(s.lfType == 104 ? 13 : 5) bytes"
                                return
                            }
                            change { try await model.client.setEM410xEmuID(id) }
                        }
                    }
                    .task { model.run { emID = try await model.client.em410xEmuID().hex } }
                }
            }
        }
        .navigationTitle("Slot \(index + 1)")
        .onAppear {
            guard let s = model.slots.first(where: { $0.id == index }) else { return }
            hfNick = s.hfNick
            lfNick = s.lfNick
        }
    }

    private func hexField(_ text: Binding<String>) -> some View {
        TextField("ID", text: text)
            .font(.body.monospaced())
            .autocorrectionDisabled()
            .textInputAutocapitalization(.characters)
    }

    private func section(_ title: String, _ sense: Sense, _ type: UInt16, _ on: Bool,
                         _ types: [UInt16], _ nick: Binding<String>) -> some View {
        Section(title) {
            LabeledContent("Type", value: TagType.name(type))
            // same as the SFOS app: a new type resets the slot data
            Menu("Set type (resets data)") {
                ForEach(types, id: \.self) { t in
                    Button(TagType.name(t)) { change { try await model.client.initSlot(index, sense, type: t) } }
                }
            }
            Toggle("Enabled", isOn: Binding(
                get: { on },
                set: { v in change { try await model.client.setEnabled(index, sense, v) } }))
            TextField("Nickname", text: nick)
                .onSubmit { change { try await model.client.setNick(index, sense, nick.wrappedValue) } }
        }
    }

    private func change(_ op: @escaping @MainActor () async throws -> Void) {
        model.run {
            try await op()
            try await model.refresh()
        }
    }
}
