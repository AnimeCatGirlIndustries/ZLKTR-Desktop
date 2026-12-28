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

    var id: String { uid }

    init(_ c: ZlRoot) {
        uid = text(c.uid, ZL_UID_DIGITS)
        name = text(c.name, c.name_len)
        folder = text(c.folder, c.folder_len)
        standing = Standing(rawValue: c.standing) ?? .opening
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
