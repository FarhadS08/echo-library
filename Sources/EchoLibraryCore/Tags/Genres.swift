/// Old tags store the genre as a number in this list. The first 80 names come from ID3v1, the others from Winamp.
enum Genres {
    static let names = """
        Blues|Classic Rock|Country|Dance|Disco|Funk|Grunge|Hip-Hop|Jazz|Metal|New Age|Oldies|Other|Pop|R&B|Rap|Reggae|Rock|Techno|Industrial|Alternative|Ska|Death Metal|Pranks|\
        Soundtrack|Euro-Techno|Ambient|Trip-Hop|Vocal|Jazz+Funk|Fusion|Trance|Classical|Instrumental|Acid|House|Game|Sound Clip|Gospel|Noise|Alt. Rock|Bass|Soul|Punk|Space|\
        Meditative|Instrumental Pop|Instrumental Rock|Ethnic|Gothic|Darkwave|Techno-Industrial|Electronic|Pop-Folk|Eurodance|Dream|Southern Rock|Comedy|Cult|Gangsta Rap|Top 40|\
        Christian Rap|Pop/Funk|Jungle|Native American|Cabaret|New Wave|Psychedelic|Rave|Showtunes|Trailer|Lo-Fi|Tribal|Acid Punk|Acid Jazz|Polka|Retro|Musical|Rock & Roll|\
        Hard Rock|Folk|Folk-Rock|National Folk|Swing|Fast-Fusion|Bebop|Latin|Revival|Celtic|Bluegrass|Avantgarde|Gothic Rock|Progressive Rock|Psychedelic Rock|Symphonic Rock|\
        Slow Rock|Big Band|Chorus|Easy Listening|Acoustic|Humour|Speech|Chanson|Opera|Chamber Music|Sonata|Symphony|Booty Bass|Primus|Porn Groove|Satire|Slow Jam|Club|Tango|\
        Samba|Folklore|Ballad|Power Ballad|Rhythmic Soul|Freestyle|Duet|Punk Rock|Drum Solo|A Cappella|Euro-House|Dance Hall
        """.split(separator: "|").map(String.init)

    static func name(_ number: Int) -> String { names.indices.contains(number) ? names[number] : "" }

    /// "(17)", "17" and "(17)Rock" all mean "Rock".
    static func readable(_ text: String) -> String {
        if let number = Int(text) { return names.indices.contains(number) ? names[number] : text }
        guard text.hasPrefix("("), let end = text.firstIndex(of: ")"), let number = Int(text[text.index(after: text.startIndex)..<end])
        else { return text }
        let rest = String(text[text.index(after: end)...])
        return rest.isEmpty || rest.hasPrefix("(") ? (names.indices.contains(number) ? names[number] : text) : rest
    }
}
