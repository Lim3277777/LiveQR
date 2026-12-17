import AppKit
import WebKit

@MainActor enum DomesticRemoval {
    private static let account = "caoliao-personal-api"
    private static let settings = URL(string:"https://console.cli.im/setting/personalApiKey")!

    static func delete(poster:String, name:String) async throws {
        guard let url = URL(string:poster), url.scheme == "https", let host = url.host,
              CaoLiao.isPublicHost(host), url.user == nil, url.password == nil else {
            throw Problem("草料固定网址无效。")
        }
        let existing = try AccessStore.read(account)
        var key = existing ?? ""
        if key.isEmpty {
            if try await removeInConsole(poster:poster, name:name) { return }
            key = try prompt()
        }
        let session = URLSession(configuration:.ephemeral,delegate:RedirectGuard(),delegateQueue:nil)
        defer { session.finishTasksAndInvalidate() }
        func request(_ method:String,_ body:[String:Any]) async throws -> [String:Any] {
            var req = URLRequest(url:URL(string:"https://open.cli.im/api/v2/rpc/qrcodes/"+method)!)
            req.httpMethod="POST"
            req.timeoutInterval=20
            req.setValue("application/json",forHTTPHeaderField:"Content-Type")
            req.setValue("Bearer "+key,forHTTPHeaderField:"Authorization")
            req.httpBody=try JSONSerialization.data(withJSONObject:body)
            let (data,response)=try await session.data(for:req)
            guard let http=response as? HTTPURLResponse else { throw Problem("草料未响应。") }
            if http.statusCode == 401 { throw Problem("草料密钥已失效。") }
            let packet=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
            guard (200..<300).contains(http.statusCode),packet?["code"] as? Int == 0,
                  let result=packet?["data"] as? [String:Any] else {
                throw Problem(packet?["message"] as? String ?? "草料未确认操作。")
            }
            return result
        }
        func identify() async throws -> String {
            let content=try await request("getContentV2",["qrcode":poster,"format":"json"])
            guard let meta=content["meta"] as? [String:Any],meta["url"] as? String == poster,
                  let id=meta["id"] as? NSNumber else { throw Problem("固定二维码不匹配。") }
            return id.stringValue
        }
        let id:String
        do { id=try await identify() }
        catch {
            guard existing != nil, (error as? Problem)?.message=="草料密钥已失效。" else {throw error}
            key=try prompt()
            id=try await identify()
        }
        let ids=[id]
        let preview=try await request("previewDelete",["qrcode_ids":ids])
        guard let items=preview["items"] as? [[String:Any]],items.count==1,items[0]["qrcode_id"] as? String==id,
              let token=preview["confirm_token"] as? String,!token.isEmpty else {throw Problem("草料未确认所选二维码。")}
        if key != existing {try AccessStore.write(key,key:account)}
        let payload:[String:Any]=["qrcode_ids":ids,"confirm_token":token,"idempotency_key":UUID().uuidString]
        let result:[String:Any]
        do {result=try await request("delete",payload)}
        catch let error as URLError where [.timedOut,.networkConnectionLost].contains(error.code) {
            result=try await request("delete",payload)
        }
        guard result["deleted"] as? [String]==ids else {throw Problem("草料未确认删除。")}
    }

    private static func removeInConsole(poster:String, name:String) async throws -> Bool {
        guard let parent = NSApp.keyWindow ?? NSApp.mainWindow else { throw Problem("请在主窗口删除。") }
        let web = CaoLiaoAccount.browser()
        web.frame = NSRect(x:0, y:0, width:740, height:390)
        web.pageZoom = 0.7
        web.load(URLRequest(url:CaoLiao.manage))
        let alert = NSAlert()
        let tr = LiveLanguage.current
        alert.messageText = tr.format("在草料后台删除「%@」", name)
        alert.informativeText = tr("选中对应的固定二维码并在草料确认删除，然后核对原网址。\n") + poster
        alert.accessoryView = web
        alert.addButton(withTitle:tr("已在后台删除，核对"))
        alert.addButton(withTitle:tr("取消"))
        alert.addButton(withTitle:tr("使用 API Key…"))
        let answer = await alert.beginSheetModal(for:parent)
        web.stopLoading()
        switch answer {
        case .alertFirstButtonReturn:
            try await verifyUnavailable(poster)
            return true
        case .alertThirdButtonReturn: return false
        default: throw CancellationError()
        }
    }

    // The operator confirms the deletion in the authenticated console. Accept the
    // public check only when the official scanner identifies this exact missing URL.
    static func verifyUnavailable(_ poster:String) async throws {
        let session = URLSession(configuration:.ephemeral, delegate:RedirectGuard(), delegateQueue:nil)
        defer {session.finishTasksAndInvalidate()}
        var req = URLRequest(url:URL(string:"https://mcp.objqr.com/mcp")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 20
        req.setValue("application/json", forHTTPHeaderField:"Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField:"Accept")
        let payload:[String:Any] = ["jsonrpc":"2.0","id":1,"method":"tools/call",
            "params":["name":"entity_get","arguments":["code":poster]]]
        req.httpBody = try JSONSerialization.data(withJSONObject:payload)
        let (data,response) = try await session.data(for:req)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data:data, encoding:.utf8) else {throw Problem("草料暂未确认删除，记录已保留。")}
        let packets = [text] + text.split(whereSeparator: \.isNewline)
            .filter{$0.hasPrefix("data:")}.map{String($0.dropFirst(5))}
        for packet in packets {
            guard let message = try? JSONSerialization.jsonObject(with:Data(packet.utf8)) as? [String:Any],
                  message["id"] as? Int == 1, let result = message["result"] as? [String:Any],
                  result["isError"] as? Bool == true, let parts = result["content"] as? [[String:Any]] else {continue}
            for part in parts {
                guard let body = part["text"] as? String, let prefix = body.range(of:"HTTP 404:"),
                      let detail = try? JSONSerialization.jsonObject(with:Data(body[prefix.upperBound...].utf8)) as? [String:Any],
                      detail["url"] as? String == poster, detail["error"] as? String == "码不存在或无法解析" else {continue}
                guard try await PosterCapture.publication(poster) == nil else {
                    throw Problem("原固定二维码仍能打开，记录已保留。")
                }
                return
            }
        }
        throw Problem("草料暂未确认此固定二维码已失效，记录已保留。")
    }

    private static func prompt() throws -> String {
        let alert=NSAlert()
        let tr = LiveLanguage.current
        alert.messageText=tr("连接草料")
        alert.informativeText=tr("删除已发布的码需要「完全」权限的个人 API Key。")
        let field=NSSecureTextField(frame:NSRect(x:0,y:0,width:340,height:24))
        field.placeholderString=tr("个人 API Key")
        alert.accessoryView=field
        alert.addButton(withTitle:tr("连接"))
        alert.addButton(withTitle:tr("取消"))
        alert.addButton(withTitle:tr("管理密钥…"))
        alert.window.initialFirstResponder=field
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let key=field.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !key.isEmpty else { throw Problem("请输入个人 API Key。") }
            return key
        case .alertThirdButtonReturn: NSWorkspace.shared.open(settings); fallthrough
        default: throw CancellationError()
        }
    }
}
