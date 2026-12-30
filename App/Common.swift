import ChameleonKit
import SwiftUI

struct HexField: View {
    let title: String
    @Binding var text: String

    var body: some View {
        TextField(title, text: $text)
            .font(.body.monospaced())
            .autocorrectionDisabled()
            .textInputAutocapitalization(.characters)
    }
}

struct Mono: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.footnote.monospaced()).textSelection(.enabled)
    }
}

extension AppModel {
    // hex field to fixed length data, or an error alert
    func bytes(_ text: String, _ count: Int) -> Data? {
        if let d = Data(hex: text), d.count == count { return d }
        error = "Need \(count) bytes of hex"
        return nil
    }
}
