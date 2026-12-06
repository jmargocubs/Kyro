#if os(tvOS) || KYRO_STANDALONE_TESTS
// Marquee Experimental 4: ported from kyro/ios a0bca123 (iPhone). Keep behavior in step with the iPhone copy.
/// Card colours per source. Build 159: official logos are drawn on top of
/// these by `KyroRadioSourceCover`; the symbol is the fallback for sources
/// without a bundled logo. nil is the existing Internet Radio card.
struct KyroMusicSourceArtwork: Equatable {
    let highlight: UInt32
    let shadow: UInt32
    let accent: UInt32
    let symbol: String

    static func style(for collection: KyroMusicCollection?) -> Self {
        switch collection {
        case nil: .init(highlight: 0xAE1939, shadow: 0x250A16, accent: 0xFFABBA, symbol: "radio")
        case .siriusXM: .init(highlight: 0x284CAA, shadow: 0x07142D, accent: 0xA7E2FF, symbol: "dot.radiowaves.left.and.right")
        case .musicChoice: .init(highlight: 0x713BA3, shadow: 0x24153C, accent: 0xF6A5F8, symbol: "music.note.list")
        case .stingray: .init(highlight: 0x007E79, shadow: 0x082E32, accent: 0x8CF5D8, symbol: "waveform")
        case .otherRadio: .init(highlight: 0x8C581C, shadow: 0x321C15, accent: 0xFFE0A1, symbol: "antenna.radiowaves.left.and.right")
        case .otherMusic: .init(highlight: 0x315C48, shadow: 0x101E2B, accent: 0xD0EEA2, symbol: "music.note")
        }
    }
}
#endif
