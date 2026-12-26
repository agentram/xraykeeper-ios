import Foundation

/// A profile name split into the country flag a server puts first, if any, and the rest.
struct FlaggedName: Equatable {
    var name: String
    var flag: String?
    var country: String?

    init(_ raw: String) {
        name = raw
        // A flag is one character made of two regional indicators that spell an ISO 3166 code.
        guard let first = raw.first else { return }
        let scalars = first.unicodeScalars.map(\.value)
        let letters: ClosedRange<UInt32> = 0x1F1E6...0x1F1FF
        guard scalars.count == 2, scalars.allSatisfy(letters.contains) else { return }
        let rest = raw.dropFirst().trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { return }
        name = rest
        flag = String(first)
        country = String(String.UnicodeScalarView(scalars.compactMap { UnicodeScalar($0 - letters.lowerBound + 65) }))
    }

    /// The name for VoiceOver, with the country in words.
    func spoken(_ locale: Locale) -> String {
        guard let country else { return name }
        return "\(locale.localizedString(forRegionCode: country) ?? country), \(name)"
    }
}
