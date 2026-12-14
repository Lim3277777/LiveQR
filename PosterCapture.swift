import AppKit
import Foundation
import Vision

// A downloaded code may belong to another group. Match its published image
// against the invitation already held by this Mac before saving the association.
private final class PosterRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(PosterCapture.trustedEndpoint) == true ? request : nil)
    }
}

enum PosterCapture {
    static func publishedImage(in html:String, relativeTo base:URL)->URL? {
        let tag = #"<meta\b[^>]*\bproperty\s*=\s*["']og:image["'][^>]*>"#
        let attr = #"\bcontent\s*=\s*["']([^"']+)["']"#
        guard let range=html.range(of:tag,options:[.regularExpression,.caseInsensitive]),
              let regex=try? NSRegularExpression(pattern:attr,options:.caseInsensitive) else {return nil}
        let meta=String(html[range])
        guard let match=regex.firstMatch(in:meta,range:NSRange(meta.startIndex...,in:meta)),
              let result=Range(match.range(at:1),in:meta) else {return nil}
        let raw=String(meta[result]).replacingOccurrences(of:"&amp;",with:"&")
        guard let url=URL(string:raw,relativeTo:base)?.absoluteURL,url.scheme=="https",
              let host=url.host?.lowercased(),host.hasSuffix(".clewm.net") || host.hasSuffix(".cli.im") else {return nil}
        return url
    }
    static func publicCode(_ data:Data)throws ->String {
        let links=try QR.values(in:data).filter { raw in
            guard (try? QR.link(raw)) != nil, let url=URL(string:raw),let host=url.host?.lowercased() else{return false}
            return CaoLiao.isPublicHost(host) && url.path.count>1
        }
        guard links.count==1,let value=links.first else {throw Problem("请选择只含一个草料固定二维码的图片。")}
        return value
    }
    struct Publication {
        let title:String
        let image:URL
        let target:String
    }
    static func trustedEndpoint(_ url:URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        return CaoLiao.isPublicHost(host) || host == "cli.im" || host.hasSuffix(".cli.im") || host.hasSuffix(".clewm.net")
    }
    static func trustedImage(_ url:URL)->Bool {
        guard trustedEndpoint(url), let host=url.host?.lowercased() else{return false}
        return host.hasSuffix(".clewm.net") || host.hasSuffix(".cli.im")
    }
    private static func load(_ url:URL, limit:Int) async throws ->Data {
        let config=URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest=12
        config.timeoutIntervalForResource=24
        guard trustedEndpoint(url) else { throw Problem("草料链接地址无效。") }
        config.httpShouldSetCookies = false
        let session=URLSession(configuration:config, delegate:PosterRedirectGuard(), delegateQueue:nil)
        defer {session.finishTasksAndInvalidate()}
        let (bytes,response)=try await session.bytes(from:url)
        guard let http=response as? HTTPURLResponse,(200..<300).contains(http.statusCode),http.expectedContentLength<=limit else {throw Problem("草料页面暂时无法读取。")}
        var data=Data()
        for try await byte in bytes {
            guard data.count<limit else {throw Problem("草料图片太大。")}
            data.append(byte)
        }
        return data
    }
    static func imageTarget(_ image:URL) async throws ->String {
        guard trustedImage(image) else{throw Problem("无法确认草料图片来源。")}
        return try QR.read(try await load(image,limit:16_000_000))
    }
    static func publication(_ code:String) async throws ->Publication? {
        guard var link=URLComponents(string:code),let host=link.host?.lowercased(),CaoLiao.isPublicHost(host) else{return nil}
        // Older printed codes may encode HTTP; fetch the same official path over TLS.
        if link.scheme == "http" && (link.port == nil || link.port == 80) { link.scheme="https"; link.port=nil }
        guard let url=link.url, trustedEndpoint(url) else { throw Problem("草料链接地址无效。") }
        let data=try await load(url,limit:1_500_000)
        guard let html=String(data:data,encoding:.utf8), let image=publishedImage(in:html,relativeTo:url) else{return nil}
        let pattern = #"<meta\s+property=["']og:title["']\s+content=["']([^"']*)["']"#
        let regex=try NSRegularExpression(pattern:pattern,options:.caseInsensitive)
        var title=""
        if let m=regex.firstMatch(in:html,range:NSRange(html.startIndex...,in:html)),let r=Range(m.range(at:1),in:html) {
            title=String(html[r]).replacingOccurrences(of:"&amp;",with:"&").replacingOccurrences(of:"&quot;",with:"\"")
        }
        return Publication(title:title,image:image,target:try await imageTarget(image))
    }
    static func publishedTarget(_ code:String) async throws ->String? {try await publication(code)?.target}

}

@MainActor final class PosterInbox {
    private var seen=Set<String>()
    private var retryAfter=[String:Date]()
    private var pendingIDs=Set<String>()
    func scan(_ library:DomesticLibrary,
              directory:URL?=FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask).first,
              lookup:(String) async throws ->String?=PosterCapture.publishedTarget) async {
        let pending=library.items.filter{$0.poster == nil}
        let identities=Set(pending.map{$0.group.path+"|"+$0.group.target})
        if identities != pendingIDs {seen.removeAll();retryAfter.removeAll();pendingIDs=identities}
        guard !identities.isEmpty,let dir=directory else{return}
        let earliest=pending.map{$0.createdAt ?? .distantPast}.min() ?? .distantPast
        let candidates=await Task.detached(priority:.utility) {Self.candidates(in:dir,since:earliest)}.value
        for (url,date,size) in candidates {
            if Task.isCancelled || !library.items.contains(where:{$0.poster==nil}) {return}
            let key=url.path+"|"+String(date.timeIntervalSince1970)+"|"+String(size)
            guard !seen.contains(key),retryAfter[key] ?? .distantPast <= Date() else{continue}
            let value=await Task.detached(priority:.utility) {try? PosterCapture.publicCode(Data(contentsOf:url))}.value
            guard let value else{seen.insert(key);continue}
            do {
                guard let target=try await lookup(value) else{retryAfter[key]=Date().addingTimeInterval(120);continue}
                guard !Task.isCancelled else { return }
                let matches=library.items.filter{$0.group.target==target}
                if matches.count==1,let match=matches.first,match.poster==nil,
                   pending.contains(where: { $0.group == match.group && $0.createdAt == match.createdAt }),
                   date >= (match.createdAt ?? .distantPast).addingTimeInterval(-300) {
                    try library.save(match.group,poster:value)
                }
                seen.insert(key)
            } catch {retryAfter[key]=Date().addingTimeInterval(120)}
        }
    }
    private nonisolated static func candidates(in dir:URL,since earliest:Date)->[(URL,Date,Int)] {
        let keys:Set<URLResourceKey>=[.contentModificationDateKey,.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]
        guard let files=try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:Array(keys),options:.skipsHiddenFiles) else{return []}
        return files.compactMap { url -> (URL,Date,Int)? in
            guard ["png","jpeg","jpg","webp"].contains(url.pathExtension.lowercased()),
                  let info=try? url.resourceValues(forKeys:keys),info.isRegularFile==true,info.isSymbolicLink != true,
                  let size=info.fileSize,(1...16_000_000).contains(size),let date=info.contentModificationDate,
                  date >= earliest.addingTimeInterval(-300) else{return nil}
            return (url,date,size)
        }.sorted{$0.1 > $1.1}
    }

}
