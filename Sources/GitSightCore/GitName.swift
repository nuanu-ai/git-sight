/// A name from a repository as a key: git tells names apart by their bytes. Swift's own text takes an accented
/// letter written two ways for one letter, and would make one branch or file of two.
struct GitName: Hashable {
    let text: String

    init(_ text: some StringProtocol) { self.text = String(text) }

    static func == (one: Self, other: Self) -> Bool { one.text.utf8.elementsEqual(other.text.utf8) }

    func hash(into hasher: inout Hasher) {
        var text = text
        text.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
    }
}

extension StringProtocol {
    /// What follows `prefix`, byte by byte; nil where the text starts otherwise. An accent after a prefix is a part
    /// of the name, though Swift joins it to the prefix's last character and finds no prefix at all.
    func after(_ prefix: String) -> String? {
        utf8.starts(with: prefix.utf8) ? String(decoding: utf8.dropFirst(prefix.utf8.count), as: UTF8.self) : nil
    }

    /// What comes before `suffix`, byte by byte; nil where the text ends otherwise.
    func before(_ suffix: String) -> String? {
        utf8.reversed().starts(with: suffix.utf8.reversed()) ? String(decoding: utf8.dropLast(suffix.utf8.count), as: UTF8.self) : nil
    }

    /// The parts between slashes, a slash being that byte whatever follows it.
    var steps: [String] {
        utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }
}
