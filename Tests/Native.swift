import Foundation

// Isolated storage only. Never read the signed-in user's library or contact a provider.
@main struct NativeChecks {
    @MainActor static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = "https://example.org/a"
        let second = "https://example.org/b?lang=fr"
        for target in [first, second, "http://example.org/test"] {
            let decoded = try QR.read(QR.png(target))
            precondition(decoded == target)
        }
        for input in ["plain text","file:///tmp/file","https://user:pass@example.org","https://example.org:99999","https://example.org/a b","https://","https://example.org/" + String(repeating:"b", count:2400)] {
            precondition((try? QR.link(input)) == nil)
        }
        let storage = root.appendingPathComponent("drafts.json")
        let library = Library(storage: storage)
        var item = GroupCode(path:"sample", name:"Example", target:first)
        try library.saveDraft(item)
        item.target = second
        try library.saveDraft(item)
        precondition(Library(storage: storage).drafts == [item])
        let fixed = "https://qr61.cn/example"
        let local = DomesticLibrary(file: root.appendingPathComponent("domestic.json"))
        try local.save(item, poster: fixed)
        item.target = first
        do {
            try local.save(item)
            preconditionFailure("A published link must be verified before a replacement")
        } catch is Problem {}
        try local.save(item, poster: fixed)
        precondition(local.record(item.path)?.poster == fixed && local.record(item.path)?.group.target == first)
        do {
            try local.checkOwnership(fixed, for: "another")
            preconditionFailure("A second record cannot take ownership of the same link")
        } catch is Problem {}
        try local.remove(item.path)
        precondition(local.items.isEmpty)
        let invalid = Data("{".utf8)
        try invalid.write(to: storage)
        let damaged = Library(storage: storage)
        precondition(damaged.problem != nil)
        do {
            try damaged.saveDraft(item)
            preconditionFailure("Unreadable drafts must not be replaced")
        } catch is Problem {}
        let bytes = try Data(contentsOf: storage)
        precondition(bytes == invalid)
        print("Native QR decoding, validation, drafts, replacement and deletion passed")
    }
}
