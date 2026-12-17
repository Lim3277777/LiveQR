import AppKit
import Security
import SwiftUI

enum AccessStore {
    private static func query(_ key:String) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:(Bundle.main.bundleIdentifier ?? "org.liveqr.mac") + ".publisher",kSecAttrAccount as String:key]
    }
    static func read(_ key:String) throws -> String? {
        var q=query(key); q[kSecReturnData as String]=true
        var result: CFTypeRef?
        let status=SecItemCopyMatching(q as CFDictionary,&result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes=result as? Data, let value=String(data:bytes,encoding:.utf8) else { throw Problem("请允许活码台读取登录钥匙串，再重试。") }
        return value
    }
    static func write(_ value:String,key:String) throws {
        let q=query(key)
        let attrs=[kSecValueData as String:Data(value.utf8)]
        var add=q.merging(attrs){_,v in v}
        add[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var status=SecItemAdd(add as CFDictionary,nil)
        if status == errSecDuplicateItem { status=SecItemUpdate(q as CFDictionary,attrs as CFDictionary) }
        guard status == errSecSuccess else { throw Problem("无法保存到登录钥匙串，请解锁后重试。") }
    }
}
@MainActor final class Publisher: ObservableObject {
    @Published var progress=""
    private var active:Process?
    func cancel() { if let active, active.isRunning { active.terminate() } }
    var managedURL: String? {
        let settings = UserDefaults.standard
        guard let id = settings.string(forKey:"publisherInstance"),
              let value = settings.string(forKey:"serviceURL"), let url = URL(string:value),
              url.scheme == "https", let host = url.host,
              host.hasPrefix("liveqr-" + id + "."), host.hasSuffix(".workers.dev") else {return nil}
        return value
    }
    func create() async throws -> (Hub,[GroupCode]) {
        let settings=UserDefaults.standard
        let id=settings.string(forKey:"publisherInstance") ?? String(UUID().uuidString.replacingOccurrences(of:"-",with:"").lowercased().prefix(16))
        settings.set(id,forKey:"publisherInstance")
        let key="instance-"+id
        let password:String
        if let stored=try AccessStore.read(key){password=stored}
        else if managedURL != nil { throw Problem("找不到此服务的原管理密码。请先恢复钥匙串，再更新服务。") }
        else {password=UUID().uuidString+UUID().uuidString; try AccessStore.write(password,key:key)}
        let file=FileManager.default
        let support=file.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("org.liveqr.mac")
        try file.createDirectory(at:support,withIntermediateDirectories:true)
        guard let resources=Bundle.main.resourceURL else {throw Problem("开通组件缺失。")}
        let process=Process(), input=Pipe(), output=Pipe()
        process.executableURL=resources.appendingPathComponent("publisher-runtime/node")
        process.arguments=[resources.appendingPathComponent("publish.mjs").path,support.path]
        process.standardInput=input;process.standardOutput=output;process.standardError=FileHandle.nullDevice
        process.environment=["HOME":NSHomeDirectory(),"PATH":"/usr/bin:/bin:/usr/sbin:/sbin","LANG":"en_US.UTF-8"]
        try process.run();active=process
        defer { active=nil }
        var payload = ["instance":id,"password":password,"accountPrompt":LiveLanguage.current("选择用于发布二维码的 Cloudflare 账号")]
        payload["updateURL"] = managedURL
        try input.fileHandleForWriting.write(contentsOf:JSONEncoder().encode(payload))
        try input.fileHandleForWriting.close()
        var endpoint: String?
        for try await line in output.fileHandleForReading.bytes.lines {
            guard let event=try? JSONSerialization.jsonObject(with:Data(line.utf8)) as? [String:String] else {continue}
            if let error=event["error"] {
                if let code = event["apiCode"] { throw Problem(LiveLanguage.current(error) + " (" + code + ")") }
                throw Problem(error)
            }
            if let step=event["step"] {progress=step}
            if let url=event["url"] {endpoint=url}
        }
        guard let endpoint else {throw Problem("开通已中止，可以重试。")}
        let hub=try Hub(address:endpoint)
        progress="正在验证固定网址…"
        for attempt in 0..<8 {
            try Task.checkCancellation()
            do {
                try await hub.login(password)
                let entries=try await hub.groups()
                try AccessStore.write(password,key:hub.root.absoluteString)
                settings.set(hub.root.absoluteString,forKey:"serviceURL")
                return (hub,entries)
            } catch {
                if attempt==7 { throw Problem("网页已创建，但暂时连不上。检查网络后再点开通，会继续使用同一个网址。") }
                try await Task.sleep(for:.seconds(2))
            }
        }
        throw Problem("暂时无法连接。")
    }
}
