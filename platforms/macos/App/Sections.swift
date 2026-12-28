import Foundation

// What the application publishes and says (docs/spec/app.md, Published state), as values
// the views draw. Each is made from the library's own struct and holds nothing else.

/// Text the library gives as bytes with a length.
func text<Bytes, Length: BinaryInteger>(_ bytes: Bytes, _ length: Length) -> String {
    withUnsafeBytes(of: bytes) { String(decoding: $0.prefix(Int(length)), as: UTF8.self) }
}

/// An IPv4 address, as it is written.
func address(_ a: (UInt8, UInt8, UInt8, UInt8)) -> String {
    "\(a.0).\(a.1).\(a.2).\(a.3)"
}

/// This computer on the network.
struct This: Equatable {
    enum Discovery: UInt8 { case off, announced, retrying }

    /// As a command names it, sixteen hexadecimal digits; empty until it is read.
    var uid = ""
    var name = ""
    /// 0 while not listening.
    var port: UInt16 = 0
    /// The interface discovery is asked to run on; empty for none.
    var interface = ""
    var address = ""
    var discovery = Discovery.off
    /// Why nothing set is kept in this run; empty while it is.
    var unkept = ""

    init() {}

    init(_ c: ZlThis) {
        uid = text(c.uid, ZL_UID_DIGITS)
        name = text(c.name, c.name_len)
        port = c.port
        interface = text(c.ifname, c.ifname_len)
        address = ZLKTR.address(c.address)
        discovery = Discovery(rawValue: c.discovery) ?? .off
        unkept = text(c.unkept, c.unkept_len)
    }
}

/// A folder added.
struct Root: Equatable, Identifiable {
    enum Standing: UInt8 { case opening, served, away }

    /// As a command names it, sixteen hexadecimal digits.
    var uid: String
    /// What a controller lists it as.
    var name: String
    var folder: String
    var standing: Standing
    /// Its audio files, as its last scans found them.
    var files: Int
    var scanning: Bool

    var id: String { uid }

    init(_ c: ZlRoot) {
        uid = text(c.uid, ZL_UID_DIGITS)
        name = text(c.name, c.name_len)
        folder = text(c.folder, c.folder_len)
        standing = Standing(rawValue: c.standing) ?? .opening
        files = Int(c.files)
        scanning = c.scanning
    }
}

/// The folders' audio files: how many, their order, and those of the window last asked for.
struct Files: Equatable {
    /// The columns by the names `sort` takes, in the order the library counts them.
    static let columns = ["title", "artist", "album", "tempo", "rating", "length", "format", "rate", "bits", "file", "folder"]
    static let windowMost = Int(ZL_WINDOW_MOST)

    var count = 0
    var column = columns[0]
    var down = false
    /// Where `rows` begin in that order, counted from 0.
    var first = 0
    var rows: [File] = []

    init() {}

    init(_ c: ZlFiles, _ rows: some Sequence<ZlFile>) {
        count = Int(c.count)
        column = Files.columns[Int(c.column)]
        down = c.down
        first = Int(c.first)
        self.rows = rows.prefix(Int(c.len)).map(File.init)
    }

    /// The file at a place in the order; nil for one outside the window held.
    func file(at place: Int) -> File? {
        rows.indices.contains(place - first) ? rows[place - first] : nil
    }

    /// Where the window to ask for begins: the one asked for last while it has every row on
    /// screen, else one with those rows in its middle.
    static func windowStart(showing rows: Range<Int>, of count: Int, asked: Int?) -> Int {
        if let asked, rows.lowerBound >= asked, min(rows.upperBound, count) <= asked + windowMost { return asked }
        return max(0, rows.lowerBound - max(0, windowMost - rows.count) / 2)
    }
}

/// What an audio file says of itself; empty, or nil, where it does not.
struct File: Equatable {
    /// The file's name where it has none.
    var title: String
    var artist: String
    var album: String
    var file: String
    /// What a controller lists its folder as, and the folders to it.
    var folder: String
    /// Why no controller plays it, a word; empty for one that plays.
    var refusal: String
    var format: String
    var tempo: Double?
    /// In milliseconds.
    var length: Int?
    var rate: Int?
    var bits: Int?
    /// In stars.
    var rating: Int

    init(_ c: ZlFile) {
        title = text(c.title, c.title_len)
        artist = text(c.artist, c.artist_len)
        album = text(c.album, c.album_len)
        file = text(c.file, c.file_len)
        folder = text(c.folder, c.folder_len)
        refusal = text(c.refusal, c.refusal_len)
        format = text(c.format, c.format_len)
        tempo = c.tempo_micro_bpm == 0 ? nil : Double(c.tempo_micro_bpm) / 1_000_000
        length = c.length_ms == 0 ? nil : Int(c.length_ms)
        rate = c.rate_hz == 0 ? nil : Int(c.rate_hz)
        bits = c.bits == 0 ? nil : Int(c.bits)
        rating = Int(c.rating)
    }
}

/// A device heard or paired.
struct Device: Equatable, Identifiable {
    /// As a command names it, sixteen hexadecimal digits.
    var uid: String
    var kind: String
    var name: String
    /// Where it is reached; nil when that is not known.
    var address: String?
    var heard: Bool
    var paired: Bool

    var id: String { uid }

    init(_ c: ZlDevice) {
        uid = text(c.uid, ZL_UID_DIGITS)
        kind = text(c.kind, c.kind_len)
        name = text(c.name, c.name_len)
        address = c.port == 0 ? nil : "\(ZLKTR.address(c.address)):\(c.port)"
        heard = c.heard
        paired = c.paired
    }
}

/// A network this computer is on now.
struct Network: Equatable, Identifiable {
    var name: String
    var address: String

    var id: String { name }

    init(_ c: ZlNetwork) {
        name = text(c.name, c.name_len)
        address = ZLKTR.address(c.address)
    }
}

struct Pairing: Equatable {
    /// This computer's code, while one is shown.
    var code: String?
    var secondsLeft = 0
    var triesLeft = 0
    /// A pairing with another device is under way.
    var outward = false

    init() {}

    init(_ c: ZlPairing) {
        code = c.showing ? text(c.code, ZL_CODE_DIGITS) : nil
        secondsLeft = Int(c.seconds_left)
        triesLeft = Int(c.tries_left)
        outward = c.outward
    }
}

/// One line of the activity: an event by its number, or a command that was not taken.
struct Activity: Equatable, Identifiable {
    var id: Int
    var number: UInt32?
    var text: String
}
