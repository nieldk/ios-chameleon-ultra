import ChameleonKit
import SwiftUI

struct SlotsView: View {
    @EnvironmentObject var model: AppModel
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PhreakHeader(subtitle: "slot storage", tint: Phreak.violet)
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(model.slots) { s in
                        NavigationLink { SlotDetailView(index: s.id) } label: {
                            SlotTile(number: s.id + 1, active: s.id == model.active, summary: summary(s),
                                     details: details(s.id))
                        }
                        .disabled(model.readingSlots)   // active slot is moving
                    }
                }
            }
            .padding(16)
        }
        .navigationTitle("Slots")
        .background(Phreak.bg)
        .refreshable {
            // own task: a redraw can cancel the refreshable one
            await Task {
                do { try await model.refresh() } catch { model.error = error.localizedDescription }
                await model.loadSlotData()
            }.value
        }
        .task { await model.loadSlotData() }
    }

    private func details(_ i: Int) -> [String] {
        let d = model.slotData[i]
        return [d?.hf.map { "UID \($0.uid.hex)" }, d?.lfID.map { "ID \($0)" }].compactMap { $0 }
    }

    // "Empty" when neither band holds a tag, otherwise the enabled band(s)' type/nickname.
    private func summary(_ s: Slot) -> String {
        let hf = s.hfType == 0 ? nil : "\(TagType.name(s.hfType))\(s.hfNick.isEmpty ? "" : " · \(s.hfNick)")"
        let lf = s.lfType == 0 ? nil : "\(TagType.name(s.lfType))\(s.lfNick.isEmpty ? "" : " · \(s.lfNick)")"
        switch (hf, lf) {
        case (nil, nil): return "Empty"
        case let (h?, nil): return h
        case let (nil, l?): return l
        case let (h?, l?): return "\(h) / \(l)"
        }
    }
}

struct SlotDetailView: View {
    @EnvironmentObject var model: AppModel
    let index: Int
    @State private var hfNick = ""
    @State private var lfNick = ""

    var body: some View {
        Form {
            if let s = model.slots.first(where: { $0.id == index }) {
                // These rows used to sit bare at the Form root (and the "HF"/"LF"
                // sections below used to be empty header-only Sections with their
                // real content as bare rows after them) -- same bug as ConnectView:
                // rows outside any Section don't reliably pick up the cascaded
                // listRowBackground from .phreakBackground().
                Section {
                    Button(index == model.active ? "Active slot" : "Make active") {
                        change { try await model.client.setActiveSlot(index) }
                    }
                    .disabled(index == model.active)
                }
                if let d = model.slotData[index], d.hf != nil || d.lfID != nil {
                    Section {
                        if let a = d.hf {
                            stored("UID", a.uid.hex)
                            if !a.atqa.isEmpty {
                                stored("ATQA", a.atqa.hex)
                                stored("SAK", Data([a.sak]).hex)
                            }
                            if !a.ats.isEmpty { stored("ATS", a.ats.hex) }
                        }
                        if let id = d.lfID { stored("LF ID", id) }
                    } header: { SectionLabel("Stored data", "internaldrive", Phreak.violet) }
                }
                section("HF", Phreak.cyan, .hf, s.hfType, s.hfEnabled, TagType.hf, $hfNick)
                section("LF", Phreak.amber, .lf, s.lfType, s.lfEnabled, TagType.lf, $lfNick)
                if index == model.active, let p = LFProtocol.of(s.lfType), p.set != nil {
                    Section {
                        NavigationLink("Edit LF ID") { LFEmuView(proto: p) }
                    }
                }
            }
        }
        .navigationTitle("Slot \(index + 1)")
        .phreakBackground()
        .onAppear {
            guard let s = model.slots.first(where: { $0.id == index }) else { return }
            hfNick = s.hfNick
            lfNick = s.lfNick
        }
    }

    private func stored(_ name: String, _ value: String) -> some View {
        LabeledContent(name) { Text(value).font(.footnote.monospaced()).textSelection(.enabled) }
    }

    @ViewBuilder
    private func section(_ title: String, _ tint: Color, _ sense: Sense, _ type: UInt16, _ on: Bool,
                         _ types: [UInt16], _ nick: Binding<String>) -> some View {
        Section {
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
        } header: { SectionLabel(title, title == "HF" ? "wave.3.right" : "antenna.radiowaves.left.and.right", tint) }
    }

    private func change(_ op: @escaping @MainActor () async throws -> Void) {
        model.run {
            try await op()
            try await model.refresh()
            await model.loadSlotData(only: index)
        }
    }
}
