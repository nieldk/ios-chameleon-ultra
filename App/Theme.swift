import SwiftUI

/// Phreakbyte visual identity: one accent color per functional area, plus the
/// banner/section-header pieces used across the tabs so the app doesn't read
/// as an undifferentiated stack of plain forms.
enum Phreak {
    static let green  = Color(red: 0x39/255, green: 0xFF/255, blue: 0x88/255) // device / home
    static let cyan   = Color(red: 0x2E/255, green: 0xE6/255, blue: 0xE6/255) // HF
    static let amber  = Color(red: 0xFF/255, green: 0xB0/255, blue: 0x2E/255) // LF
    static let violet = Color(red: 0xB0/255, green: 0x6A/255, blue: 0xFF/255) // emulator / slots
    static let red    = Color(red: 0xFF/255, green: 0x4D/255, blue: 0x6D/255) // advanced / destructive
    static let bg     = Color(red: 0x08/255, green: 0x0E/255, blue: 0x10/255)

    // Dashboard card language (dark + indigo accent), layered on top of the
    // per-area tint colors above, which keep marking HF/LF/slots/etc.
    static let accent     = Color(red: 0x6C/255, green: 0x5C/255, blue: 0xF2/255)
    static let accentDeep = Color(red: 0x4E/255, green: 0x42/255, blue: 0xD8/255)
    // Lighter than `bg` by enough to read as a distinct surface at a glance,
    // not just a slightly-different shade of near-black.
    static let card       = Color(red: 0x1C/255, green: 0x20/255, blue: 0x2C/255)
    static let cardStroke = Color.white.opacity(0.09)
}

/// Rounded dark card container, the base surface for every dashboard tile below.
struct CardSurface<Content: View>: View {
    var padding: CGFloat = 16
    var cornerRadius: CGFloat = 20
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Phreak.card, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).stroke(Phreak.cardStroke, lineWidth: 1))
    }
}

/// Visual-only square tile content (icon + title), styled after the Easy mode /
/// Expert mode tiles in the dashboard mock. Wrap in a Button or NavigationLink.
struct GridTileLabel: View {
    let title: String
    let systemImage: String
    var tint: Color = Phreak.accent

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(tint)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 92)
        .padding(.vertical, 14)
        .background(Phreak.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Phreak.cardStroke, lineWidth: 1))
    }
}

/// Navigation state for a tile grid inside a List. List merges every
/// NavigationLink in a row into one tap target, so tiles there must be Buttons.
struct TileNav<Route> {
    private(set) var route: Route?
    var active = false

    // route stays set after a pop so the page doesn't blank mid-animation
    mutating func open(_ r: Route) { route = r; active = true }
}

/// Button tile that opens `route`. Pair with .tileDestination on the List.
struct NavGridTile<Route>: View {
    let title: String
    let systemImage: String
    var tint: Color = Phreak.accent
    let route: Route
    @Binding var nav: TileNav<Route>

    var body: some View {
        Button { nav.open(route) } label: {
            GridTileLabel(title: title, systemImage: systemImage, tint: tint)
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// Attach to the List itself, not to a row or Section.
    func tileDestination<Route, D: View>(_ nav: Binding<TileNav<Route>>,
                                         @ViewBuilder _ page: @escaping (Route) -> D) -> some View {
        let route = nav.wrappedValue.route
        return navigationDestination(isPresented: nav.active) {
            if let route { page(route) }
        }
    }
}

/// Tappable action tile (e.g. Disconnect) — GridTileLabel wrapped in a Button.
struct GridTile: View {
    let title: String
    let systemImage: String
    var tint: Color = Phreak.accent
    var action: () -> Void

    var body: some View {
        Button(action: action) { GridTileLabel(title: title, systemImage: systemImage, tint: tint) }
            .buttonStyle(.plain)
    }
}

/// Numbered slot card for the Slots grid: status dot, slot number, HF/LF summary.
struct SlotTile: View {
    let number: Int
    let active: Bool
    let summary: String
    var details: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Circle()
                    .fill(active ? Phreak.green : Color.secondary.opacity(0.3))
                    .frame(width: 7, height: 7)
                Spacer()
                Image(systemName: "chevron.right.circle.fill")
                    .foregroundStyle(Phreak.violet)
            }
            Spacer(minLength: 0)
            Text("Slot \(number)").font(.subheadline.weight(.semibold))
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            ForEach(details, id: \.self) {
                Text($0).font(.caption2.monospaced()).foregroundStyle(Phreak.cyan)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
        .padding(14)
        .background(Phreak.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Phreak.cardStroke, lineWidth: 1))
    }
}

/// Full-width filled action button, e.g. "Read card" / "Scan & Attack".
/// `tint` defaults to the dashboard accent but takes the area color (or
/// Phreak.red for a destructive action) so per-area meaning isn't lost.
struct PrimaryActionButton: View {
    let title: String
    var systemImage: String?
    var tint: Color = Phreak.accent
    var disabled = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Spacer()
                if let systemImage { Image(systemName: systemImage) }
                Text(title).fontWeight(.semibold)
                Spacer()
            }
            .padding(.vertical, 13)
            .background(disabled ? tint.opacity(0.35) : tint, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

/// Readable output block for hex dumps / status text: a card with a titled
/// header, generous monospaced type, selectable text, and horizontal scroll
/// so long hex strings don't get clipped or force-wrapped into unreadable
/// fragments. Used in place of a bare Text/Mono row inside a Form section.
struct OutputCard: View {
    var title: String = "Output"
    var tint: Color = Phreak.accent
    let text: String

    var body: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: "terminal")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(text)
                        .font(.system(.footnote, design: .monospaced))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowBackground(Color.clear)
    }
}

/// Same idea as OutputCard but for a list of pre-split lines (dumps, logs),
/// one per row, so long outputs don't collapse into one dense unreadable blob.
struct OutputLinesCard: View {
    var title: String = "Output"
    var tint: Color = Phreak.accent
    let lines: [String]

    var body: some View {
        CardSurface {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: "terminal")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .listRowBackground(Color.clear)
    }
}

/// Apply the dark dashboard background behind a List/Form/ScrollView root,
/// so every tab shares the same base even where it keeps a plain-list layout.
/// listRowBackground here is an environment value: setting it once at the
/// List/Form root cascades to every row/section below that doesn't override
/// it, so plain-list screens get the card tone instead of the system default
/// without touching each row individually.
struct PhreakBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(Phreak.bg)
            .listRowBackground(Phreak.card)
    }
}

extension View {
    func phreakBackground() -> some View { modifier(PhreakBackground()) }
}

/// Small colored wordmark banner dropped at the top of each tab root.
struct PhreakHeader: View {
    var subtitle: String
    var tint: Color = Phreak.green

    var body: some View {
        HStack(spacing: 10) {
            Image("Mark")
                .resizable().scaledToFit()
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 0) {
                Text("PHREAKBYTE")
                    .font(.system(.caption, design: .monospaced)).fontWeight(.bold)
                    .foregroundStyle(tint)
                Text(subtitle)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
        .padding(.vertical, 2)
    }
}

/// Colored icon + text section header, so each form section reads as a
/// distinct tagged group rather than plain text.
struct SectionLabel: View {
    var title: String
    var systemImage: String
    var tint: Color

    init(_ title: String, _ systemImage: String, _ tint: Color) {
        self.title = title; self.systemImage = systemImage; self.tint = tint
    }

    var body: some View {
        Label(title, systemImage: systemImage)
            .foregroundStyle(tint)
            .font(.subheadline.weight(.semibold))
    }
}
