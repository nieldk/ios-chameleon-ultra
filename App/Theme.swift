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
