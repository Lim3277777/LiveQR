import AppKit
import CoreImage
import Vision

struct Problem: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum QR {
    private static let context = CIContext()
    static func image(_ text: String) throws -> NSImage {
        let cg = try bitmap(text, pixels: 1024)
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
    private static let previews: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()
    static func cachedPreview(_ text: String) -> CGImage? {
        previews.object(forKey: text as NSString)
    }
    static func preview(_ text: String) throws -> CGImage {
        if let ready = cachedPreview(text) { return ready }
        let bitmap = try bitmap(text, pixels: 384)
        previews.setObject(bitmap, forKey: text as NSString, cost: bitmap.bytesPerRow * bitmap.height)
        return bitmap
    }
    private static func bitmap(_ text: String, pixels: CGFloat) throws -> CGImage {
        guard let bytes = text.data(using: .utf8), !bytes.isEmpty,
              let filter = CIFilter(name: "CIQRCodeGenerator") else { throw Problem("二维码内容为空。") }
        filter.setValue(bytes, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let code = filter.outputImage else { throw Problem("这段内容太长，无法生成二维码。") }
        let padded = code.extent.insetBy(dx: -4, dy: -4)
        let white = CIImage(color: .white).cropped(to: padded)
        let scale = max(1, floor(pixels / padded.width))
        let result = code.composited(over: white).transformed(by: .init(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(result, from: result.extent) else { throw Problem("无法绘制二维码。") }
        return cg
    }
    static func png(_ text: String) throws -> Data {
        let img = try image(text)
        guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .png, properties: [:]) else { throw Problem("无法导出 PNG。") }
        return data
    }
    static func link(_ value: String) throws -> String {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.contains(where: { $0.isWhitespace || $0.isNewline }), !v.contains("\\"),
              let u = URLComponents(string: v), u.url != nil, (u.port.map { (1...65535).contains($0) } ?? true), ["http","https"].contains(u.scheme?.lowercased() ?? ""),
              !(u.host ?? "").isEmpty, u.user == nil, u.password == nil else { throw Problem("请使用包含 HTTP 或 HTTPS 网页链接的二维码。") }
        guard v.utf8.count <= 2331 else { throw Problem("这段内容太长，无法生成二维码。") }
        return v
    }
    static func values(in data:Data) throws -> Set<String> {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(data: data).perform([request])
        return Set((request.results ?? []).compactMap(\.payloadStringValue))
    }
    static func read(_ data: Data) throws -> String {
        let values=try values(in:data)
        guard values.count == 1, let v = values.first else {
            throw Problem(values.isEmpty ? "未识别到二维码。请选择清晰、完整的二维码截图。" : "图片中有多个二维码，请裁剪到只剩一个。")
        }
        return try link(v)
    }
}

struct GroupCode: Codable, Identifiable, Equatable {
    let path: String
    var name: String
    var target: String
    // Legacy wire key for pages that display a QR code. Keep existing exports readable.
    var isWechat = true
    var enabled = true
    var expiry = ""
    var qrCodeData = ""
    var hintHtml = ""
    var announcementHtml = ""
    var updatedAt: String?
    var id: String { path }
}

final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class Hub {
    let root: URL
    private let session: URLSession
    private var supportsRename = false
    private var supportsConditionalWrites = false
    init(address: String) throws {
        guard var u = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let h = u.host, !h.isEmpty, u.user == nil, u.password == nil, u.query == nil, u.fragment == nil,
              ["", "/", "/admin", "/admin/"].contains(u.path),
              u.scheme == "https" || (u.scheme == "http" && ["localhost","127.0.0.1"].contains(h)) else {
            throw Problem("请输入你的 LiveQR 服务的 HTTPS 地址。")
        }
        u.path = ""
        guard let origin = u.url else { throw Problem("服务地址无效。") }
        root = origin
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config, delegate: RedirectGuard(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    func request(_ route: String, method: String = "GET", body: Data? = nil) async throws -> Data {
        var req = URLRequest(url: root.appendingPathComponent(route)); req.httpMethod = method
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String:Any]
            if status == 401 && route != "api/login" { throw Problem("请重新连接服务。") }
            if let message = obj?["error"] as? String, LiveLanguage.english(message) != message {
                throw Problem(message)
            }
            throw Problem(LiveLanguage.current.format("服务返回 HTTP %ld。",status))
        }
        return data
    }
    func login(_ password: String) async throws {
        let data = try await request("api/login", method:"POST", body: JSONEncoder().encode(["password":password]))
        let capabilities = try? JSONDecoder().decode([String:Bool].self, from:data)
        supportsRename = capabilities?["supportsRename"] == true
        supportsConditionalWrites = capabilities?["supportsConditionalWrites"] == true
    }
    func groups() async throws -> [GroupCode] {
        struct Export: Decodable { var items: [GroupCode] }
        let data = try await request("api/mappings/export")
        return try JSONDecoder().decode(Export.self, from: data).items.filter(\.isWechat)
    }
    func save(_ group: GroupCode, update: Bool, previous: GroupCode? = nil) async throws -> GroupCode {
        let target = try QR.link(group.target)
        if let source = URL(string:target), source.host?.lowercased() == root.host?.lowercased(),
           source.path.trimmingCharacters(in: CharacterSet(charactersIn:"/")) == group.path {
            throw Problem("请选择要显示在页面上的二维码截图，不能使用固定二维码本身。")
        }
        let version = update ? try await expectedVersion(previous) : nil
        if supportsRename, update, let previous, group.target == previous.target, group.path == previous.path {
            var fields = ["originalPath":group.path, "name":group.name]
            fields["expectedUpdatedAt"] = version
            let body = try JSONEncoder().encode(fields)
            let data = try await request("api/mapping", method:"PUT", body:body)
            return try JSONDecoder().decode(GroupCode.self, from:data)
        }
        var entry = group
        entry.qrCodeData = "data:image/png;base64," + (try QR.png(entry.target)).base64EncodedString()
        var obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as! [String:Any]
        if update {
            obj["originalPath"] = entry.path
            obj["expectedUpdatedAt"] = version
        }
        let data = try await request("api/mapping", method:update ? "PUT" : "POST", body: JSONSerialization.data(withJSONObject:obj))
        return try JSONDecoder().decode(GroupCode.self, from:data)
    }
    private func expectedVersion(_ group: GroupCode?) async throws -> String? {
        guard let group else { throw Problem("请重新选择要编辑的二维码。") }
        if !supportsConditionalWrites {
            // Older servers do not support atomic conditions. Re-read before replacing or deleting.
            guard try await groups().first(where: { $0.path == group.path }) == group else {
                throw Problem("服务器上的二维码已变化，请重新连接后核对。")
            }
            return nil
        }
        guard let version = group.updatedAt, !version.isEmpty else {
            throw Problem("请重新连接服务，获取最新的二维码记录。")
        }
        return version
    }
    func delete(_ group: GroupCode) async throws {
        var fields = ["path":group.path]
        fields["expectedUpdatedAt"] = try await expectedVersion(group)
        _ = try await request("api/mapping", method:"DELETE", body:JSONEncoder().encode(fields))
    }
    func verifyPoster(path: String, target: String) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 18
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let reader = URLSession(configuration:config, delegate:RedirectGuard(), delegateQueue:nil)
        defer { reader.finishTasksAndInvalidate() }
        let url = root.appendingPathComponent(path)
        let (file, response) = try await reader.download(from:url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw Problem("固定网址暂时无法打开。")
        }
        // Both the original and current Worker embed the displayed QR image in this element.
        let pattern = #"<img\s+class=["']qr["']\s+src=["']data:image/[^;,]+;base64,([A-Za-z0-9+/=]+)["']"#
        guard let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= 12_000_000,
              let html = try? String(contentsOf:file, encoding:.utf8),
              let match = try NSRegularExpression(pattern:pattern, options:.caseInsensitive)
                .firstMatch(in:html, range:NSRange(html.startIndex..., in:html)),
              let range = Range(match.range(at:1), in:html),
              let image = Data(base64Encoded:String(html[range])) else {
            throw Problem("无法识别页面上的二维码。")
        }
        guard try QR.read(image) == target else { throw Problem("页面上的二维码与本次保存的链接不一致。") }
    }

}

@MainActor final class Library: ObservableObject {
    @Published var drafts: [GroupCode] = []
    @Published var online: [GroupCode] = []
    @Published var hub: Hub?
    @Published var problem: String?
    let file: URL
    init(storage: URL? = nil) {
        file = storage ?? FileManager.default.urls(for:.applicationSupportDirectory, in:.userDomainMask)[0].appendingPathComponent("org.liveqr.mac/groups.json")
        if FileManager.default.fileExists(atPath:file.path) {
            do { drafts = try JSONDecoder().decode([GroupCode].self, from: Data(contentsOf:file)) }
            catch { problem = "无法读取本机草稿。为保护原文件，已暂停写入。"; writable = false }
        }
    }
    private var writable = true
    func store(_ list: [GroupCode]) throws {
        guard writable else { throw Problem("草稿文件需要修复。") }
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(), withIntermediateDirectories:true)
        try JSONEncoder().encode(list).write(to:file, options:.atomic)
        drafts = list
    }
    func saveDraft(_ entry: GroupCode) throws {
        var list = drafts
        if let i = list.firstIndex(where: {$0.id == entry.id}) { list[i] = entry } else { list.insert(entry, at:0) }
        try store(list)
    }
}
