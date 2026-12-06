#if os(tvOS) || KYRO_STANDALONE_TESTS
// Marquee Experimental 4: ported from kyro/ios a0bca123 (iPhone). Keep behavior in step with the iPhone copy.
import Foundation

// Build 156: one set of genres across Radio sources. A station's genres come
// only from what its source says about it:
// - Internet Radio: Radio Browser's tags.
// - IPTV music: the provider's channel name and category.
// Words are matched as whole words or exact phrases, so "popular" is not Pop
// and "classic" alone is not Classical. A station with no recognised genre
// word gets no genre; nothing is guessed.

enum KyroRadioGenre: String, CaseIterable, Codable, Identifiable, Sendable {
    case pop, rock, classicRock, country, hipHopRB, alternative, jazz, classical, electronic, dance,
         oldies, decades, holiday, christian, talk, news, sports

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pop: "Pop"
        case .rock: "Rock"
        case .classicRock: "Classic Rock"
        case .country: "Country"
        case .hipHopRB: "Hip-Hop and R&B"
        case .alternative: "Alternative"
        case .jazz: "Jazz"
        case .classical: "Classical"
        case .electronic: "Electronic"
        case .dance: "Dance"
        case .oldies: "Oldies"
        case .decades: "Decades"
        case .holiday: "Holiday"
        case .christian: "Christian and Gospel"
        case .talk: "Talk"
        case .news: "News"
        case .sports: "Sports"
        }
    }

    var symbol: String {
        switch self {
        case .pop: "star"
        case .rock, .classicRock: "guitars"
        case .country: "music.mic"
        case .hipHopRB: "headphones"
        case .alternative: "waveform.path"
        case .jazz: "music.quarternote.3"
        case .classical: "pianokeys"
        case .electronic: "waveform"
        case .dance: "figure.dance"
        case .oldies: "record.circle"
        case .decades: "calendar"
        case .holiday: "snowflake"
        case .christian: "sun.max"
        case .talk: "mic"
        case .news: "newspaper"
        case .sports: "sportscourt"
        }
    }

    /// The Radio Browser tag the genre page asks for. Radio Browser matches
    /// tags by substring, so results are filtered again with `matches`.
    var radioBrowserTag: String {
        switch self {
        case .pop: "pop"
        case .rock: "rock"
        case .classicRock: "classic rock"
        case .country: "country"
        case .hipHopRB: "hip hop"
        case .alternative: "alternative"
        case .jazz: "jazz"
        case .classical: "classical"
        case .electronic: "electronic"
        case .dance: "dance"
        case .oldies: "oldies"
        case .decades: "80s"
        case .holiday: "christmas"
        case .christian: "christian"
        case .talk: "talk"
        case .news: "news"
        case .sports: "sports"
        }
    }

    /// Words searched in the IPTV catalog's name index (bounded, indexed).
    var catalogSearchTerms: [String] {
        switch self {
        case .pop: ["pop", "top 40", "hits"]
        case .rock: ["rock", "metal"]
        case .classicRock: ["classic rock"]
        case .country: ["country", "bluegrass"]
        case .hipHopRB: ["hip hop", "rap", "r&b", "soul"]
        case .alternative: ["alternative", "alt", "indie"]
        case .jazz: ["jazz"]
        case .classical: ["classical", "opera", "symphony"]
        case .electronic: ["electronic", "edm", "techno", "chill"]
        case .dance: ["dance", "house", "disco"]
        case .oldies: ["oldies", "classic hits"]
        case .decades: ["60s", "70s", "80s", "90s", "2000s"]
        case .holiday: ["christmas", "holiday"]
        case .christian: ["christian", "gospel", "worship"]
        case .talk: ["talk"]
        case .news: ["news"]
        case .sports: ["sports", "espn"]
        }
    }

    /// Whole-word phrases that name the genre.
    var phrases: [[String]] {
        switch self {
        case .pop: [["pop"], ["top", "40"], ["top40"], ["chr"], ["adult", "contemporary"], ["hot", "ac"]]
        case .rock: [["rock"], ["hard", "rock"], ["metal"], ["heavy", "metal"], ["punk"]]
        case .classicRock: [["classic", "rock"], ["classicrock"]]
        case .country: [["country"], ["bluegrass"], ["americana"]]
        case .hipHopRB: [["hip", "hop"], ["hiphop"], ["rap"], ["r", "and", "b"], ["rnb"], ["randb"], ["urban"], ["soul"]]
        case .alternative: [["alternative"], ["alt"], ["indie"], ["grunge"], ["modern", "rock"]]
        case .jazz: [["jazz"], ["bebop"], ["swing"]]
        case .classical: [["classical"], ["opera"], ["symphony"], ["symphonic"], ["baroque"], ["orchestra"], ["orchestral"]]
        case .electronic: [["electronic"], ["electronica"], ["edm"], ["techno"], ["trance"], ["ambient"], ["chillout"],
                           ["downtempo"], ["dubstep"], ["drum", "and", "bass"], ["dnb"], ["electro"], ["house"]]
        case .dance: [["dance"], ["disco"], ["house"], ["eurodance"]]
        case .oldies: [["oldies"], ["classic", "hits"], ["doo", "wop"]]
        case .decades: []
        case .holiday: [["christmas"], ["xmas"], ["holiday"], ["holidays"], ["navidad"]]
        case .christian: [["christian"], ["gospel"], ["worship"], ["praise"], ["ccm"]]
        case .talk: [["talk"], ["spoken", "word"]]
        case .news: [["news"], ["newsradio"]]
        case .sports: [["sports"], ["sport"], ["espn"], ["sportsradio"]]
        }
    }

    // MARK: Matching

    /// Genres named in a piece of text (a tag, a channel name, a category).
    static func genres(in text: String) -> Set<KyroRadioGenre> {
        let words = KyroMusicClassifier.tokens(text)
        guard !words.isEmpty else { return [] }
        var found = Set<KyroRadioGenre>()
        for genre in allCases where genre != .decades {
            if genre.phrases.contains(where: { contains(words, $0) }) { found.insert(genre) }
        }
        if words.contains(where: isDecade) { found.insert(.decades) }
        return found
    }

    /// Genres from Radio Browser tags, one tag at a time.
    static func genres(tags: [String]) -> Set<KyroRadioGenre> {
        tags.reduce(into: Set<KyroRadioGenre>()) { $0.formUnion(genres(in: $1)) }
    }

    /// A station's genres from its own source data.
    static func genres(for station: KyroRadioStation) -> Set<KyroRadioGenre> {
        if let iptv = station.iptv {
            return genres(in: station.name).union(genres(in: iptv.category))
        }
        return genres(tags: station.tags)
    }

    func matches(_ station: KyroRadioStation) -> Bool { Self.genres(for: station).contains(self) }

    /// "80s", "1980s", "2000s", "eighties".
    static func isDecade(_ word: String) -> Bool {
        let named: Set<String> = ["fifties", "sixties", "seventies", "eighties", "nineties"]
        if named.contains(word) { return true }
        guard word.hasSuffix("s") else { return false }
        let digits = word.dropLast()
        guard digits.allSatisfy(\.isNumber) else { return false }
        switch digits.count {
        case 2: return ["50", "60", "70", "80", "90", "00", "10"].contains(String(digits))
        case 4: return ["1950", "1960", "1970", "1980", "1990", "2000", "2010"].contains(String(digits))
        default: return false
        }
    }

    private static func contains(_ words: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, words.count >= phrase.count else { return false }
        for start in 0...(words.count - phrase.count) where words[start] == phrase[0] {
            if Array(words[start..<(start + phrase.count)]) == phrase { return true }
        }
        return false
    }
}

/// Where a genre page looks.
enum KyroRadioGenreSource: Hashable, Identifiable, Sendable {
    case all, internetRadio, music(KyroMusicCollection)
    /// Build 159: one custom Radio source (iHeartRadio and others).
    case custom(UUID, name: String)

    var id: String {
        switch self {
        case .all: "all"
        case .internetRadio: "internet"
        case .music(let collection): collection.rawValue
        case .custom(let id, _): id.uuidString
        }
    }

    var title: String {
        switch self {
        case .all: "All Sources"
        case .internetRadio: "Internet Radio"
        case .music(let collection): collection.title
        case .custom(_, let name): name
        }
    }

    var includesInternetRadio: Bool { self == .all || self == .internetRadio }
    var includesIPTV: Bool {
        switch self {
        case .all, .music: true
        case .internetRadio, .custom: false
        }
    }

    func includes(customSource id: UUID) -> Bool {
        switch self {
        case .all: true
        case .custom(let selected, _): selected == id
        default: false
        }
    }

    /// Build 159: Internet Radio means Radio Browser stations only; before,
    /// stations from custom sources were counted as Internet Radio too.
    func accepts(_ station: KyroRadioStation) -> Bool {
        switch self {
        case .all: true
        case .internetRadio: station.iptv == nil && station.customSourceID == nil
        case .music(let collection): station.iptv?.collection == collection
        case .custom(let id, _): station.customSourceID == id
        }
    }
}
/// Where Radio's search looks.
///
/// Build 159: a custom source (iHeartRadio, other M3U sources) is its own
/// scope. Before, choosing Internet Radio or SiriusXM still listed every
/// custom source's matches, and custom sources couldn't be chosen at all.
enum KyroRadioSearchScope: Hashable {
    case all, internetRadio, collection(KyroMusicCollection), custom(UUID, name: String)

    var title: String {
        switch self {
        case .all: "All Sources"
        case .internetRadio: "Internet Radio"
        case .collection(let collection): collection.title
        case .custom(_, let name): name
        }
    }

    var includesInternetRadio: Bool { self == .all || self == .internetRadio }
    var includesIPTV: Bool {
        switch self {
        case .all, .collection: true
        case .internetRadio, .custom: false
        }
    }
    var collection: KyroMusicCollection? { if case .collection(let collection) = self { collection } else { nil } }

    func includes(customSource id: UUID) -> Bool {
        switch self {
        case .all: true
        case .custom(let selected, _): selected == id
        case .internetRadio, .collection: false
        }
    }

    /// Whether the scope still names something that exists and is enabled.
    func isAvailable(collections: [KyroMusicCollection], customSources: [UUID]) -> Bool {
        switch self {
        case .all, .internetRadio: true
        case .collection(let collection): collections.contains(collection)
        case .custom(let id, _): customSources.contains(id)
        }
    }
}

#endif
