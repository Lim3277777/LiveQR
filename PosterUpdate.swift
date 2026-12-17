import WebKit

@MainActor enum PosterUpdate {
    static func editor(_ url:URL?) -> URL? {
        guard let url,url.scheme=="https",url.host=="console.cli.im",
              url.path.range(of:#"^/nedit/[0-9]+/?$"#,options:.regularExpression) != nil else {return nil}
        // Do not replay transient creation, preview, or template parameters.
        return URL(string:"https://console.cli.im"+url.path)
    }

    static func run(web:WKWebView, poster:String, previous:String, group:GroupCode, upload:URL,
                    status:(String)->Void) async throws {
        status("正在核对原固定二维码…")
        guard let original=try await PosterCapture.publication(poster) else{throw Problem("暂时无法读取原固定二维码。")}
        if original.target == group.target { return }
        guard original.target==previous else {throw Problem("草料页面上的二维码已由其他人更新，请先核对当前记录。")}
        let png=try Data(contentsOf:upload).base64EncodedString()
        guard let resource=Bundle.main.url(forResource:"update-poster",withExtension:"js") else{throw Problem("更新组件缺失。")}
        let script=try String(contentsOf:resource,encoding:.utf8)
        let bookmarkKey="editor:"+poster
        let remembered=UserDefaults.standard.string(forKey:bookmarkKey).flatMap(URL.init(string:)).flatMap(editor)
        let list=URL(string:"https://console.cli.im/active/activecode")!
        web.load(URLRequest(url:editor(web.url) ?? remembered ?? list))
        var phase="find", verified:URL?, newAsset="", entered=Date(), lastOpen=Date.distantPast
        var attempted=Set<String>()
        func advance(_ next:String) {phase=next;entered=Date()}
        while !Task.isCancelled {
            try await Task.sleep(for:.milliseconds(750))
            if phase=="verify" {
                status("已提交，正在从原固定二维码核对新图…")
                if (try? await PosterCapture.publishedTarget(poster)) == group.target {return}
                if Date().timeIntervalSince(entered)>80 {throw Problem("草料已收到保存操作，原链接暂未显示新图。可以稍后重试核对。")}
                try await Task.sleep(for:.seconds(3))
                continue
            }
            guard !web.isLoading,let page=web.url else{
                if Date().timeIntervalSince(entered)>60 {throw Problem("草料连接超时。")}
                continue
            }
            let embeddedLogin = (try? await web.evaluateJavaScript("!!document.querySelector('iframe[src*=\"user.cli.im/login\"]')")) as? Bool == true
            if page.host=="user.cli.im" || embeddedLogin {
                status("请登录创建此码的草料账号，登录后会继续。");entered=Date();continue
            }
            guard page.host=="console.cli.im",page.scheme=="https" else{
                if Date().timeIntervalSince(entered)>60 {throw Problem("请重新登录草料。")};status("等待草料登录…");continue
            }
            let editing=editor(page)
            if let verified,editing != verified {throw Problem("编辑页已切换，本次更新已停止。")}
            if editing != nil,phase=="find"{advance("proof")}
            if phase=="recheck" {
                let live=try await PosterCapture.publishedTarget(poster)
                if live==group.target {return}
                guard live==previous,editor(web.url)==verified else {throw Problem("原固定二维码的内容已改变，已停止保存。")}
                advance("save")
            }
            if phase != "find",editing==nil {throw Problem("当前页面不是这个固定二维码的编辑页。")}
            if Date().timeIntervalSince(entered)>55 {
                throw Problem(phase=="find" ? "未找到原固定二维码。可在列表中打开它的编辑页，再点「重试」。" : "草料页面未能确认当前步骤，已停止自动操作。请检查登录、上传提示或网络后重试。")
            }
            if phase=="find",Date().timeIntervalSince(lastOpen)<4 {continue}
            let args:[String:Any]=["phase":phase,"editorPath":verified?.path ?? editing?.path ?? "","title":original.title,"poster":poster,
                                    "oldAsset":original.image.lastPathComponent,"newAsset":newAsset,"png":phase=="upload" ? png : ""]
            guard let result=try await web.callAsyncJavaScript(script,arguments:args,in:nil,contentWorld:.defaultClient) as? [String:Any],
                  let step=result["step"] as? String else{throw Problem("草料编辑页未返回操作状态。")}
            try Task.checkCancellation()
            switch phase {
            case "find":
                status(step=="ambiguous" ? "有同名固定二维码，请打开对应的编辑页。" : LiveLanguage.current.format("正在定位原固定二维码「%@」…",original.title))
                if step=="opening"{lastOpen=Date()}
            case "proof":
                status("正在核对编辑页的固定二维码…")
                var matches=step=="proved"
                for rect in result["rects"] as? [[String:Double]] ?? [] {
                    guard let x=rect["x"],let y=rect["y"],let w=rect["width"],let h=rect["height"] else{continue}
                    let area=CGRect(x:x,y:y,width:w,height:h).intersection(web.bounds)
                    guard area.width>=48,area.height>=48 else{continue}
                    let cfg=WKSnapshotConfiguration();cfg.rect=area;cfg.snapshotWidth=480
                    if let data=(try? await web.takeSnapshot(configuration:cfg))?.tiffRepresentation,
                       (try? PosterCapture.publicCode(data)) == poster {matches=true;break}
                }
                if !matches {
                    for value in result["urls"] as? [String] ?? [] {
                        guard let url=URL(string:value),PosterCapture.trustedImage(url) else{continue}
                        if (try? await PosterCapture.imageTarget(url))==poster {matches=true;break}
                    }
                }
                if matches,let editing,editor(web.url)==editing {
                    verified=editing;UserDefaults.standard.set(editing.absoluteString,forKey:bookmarkKey);advance("open")
                }
            case "open":
                status("正在打开原图…");if step=="opened"{advance("upload")}
            case "upload":
                status("正在上传新二维码…");if step=="uploaded"{advance("inspect")}
            case "inspect":
                status("正在核对上传的图片…")
                for value in result["urls"] as? [String] ?? [] where !attempted.contains(value) {
                    guard let url=URL(string:value),PosterCapture.trustedImage(url) else{continue}
                    if let decoded=try? await PosterCapture.imageTarget(url) {
                        if decoded==group.target {newAsset=url.lastPathComponent;advance("removeOld");break}
                        attempted.insert(value)
                    }
                }
            case "removeOld":
                status("正在替换原图…");if step=="removed"{advance("confirm")}
            case "confirm":
                if step=="confirmed"{advance("recheck")}
            case "save":
                status("正在保存原固定二维码…");if step=="submitted"{advance("verify")}
            default:break
            }
        }
        throw CancellationError()
    }
}
