import SwiftUI
import WebKit
import UniformTypeIdentifiers

struct DomesticRecord: Codable {
    var group:GroupCode
    var poster:String?
    var createdAt:Date?
}

@MainActor final class DomesticLibrary:ObservableObject {
    @Published private(set) var items:[DomesticRecord]=[]
    @Published var issue:String?
    private var writable=true
    let file:URL
    init(file:URL?=nil){
        self.file=file ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("org.liveqr.mac/domestic.json")
        if FileManager.default.fileExists(atPath:self.file.path){
            do{items=try JSONDecoder().decode([DomesticRecord].self,from:Data(contentsOf:self.file))}
            catch{writable=false;issue="草料二维码记录无法读取，请检查 domestic.json。"}
        }
    }
    func record(_ path:String)->DomesticRecord? { items.first{$0.group.path == path} }
    func checkOwnership(_ poster: String, for path: String) throws {
        let key = try CaoLiao.posterIdentity(poster)
        if let existing = record(path)?.poster, try CaoLiao.posterIdentity(existing) != key {
            throw Problem("此记录已关联其他固定二维码，请重新核对。")
        }
        guard !items.contains(where: {
            $0.group.path != path && $0.poster.flatMap { try? CaoLiao.posterIdentity($0) } == key
        }) else {
            throw Problem("此固定二维码已关联其他记录，请先核对。")
        }
    }
    func remove(_ path:String)throws {
        guard writable else {throw Problem("草料二维码记录无法读取。")}
        let remaining=items.filter{$0.group.path != path}
        guard items.count != remaining.count else {return}
        try JSONEncoder().encode(remaining).write(to:file,options:.atomic)
        items=remaining
    }
    func save(_ group:GroupCode, poster:String?=nil)throws {
        guard writable else{throw Problem("草料二维码记录无法读取，已暂停写入。")}
        var updated=items
        let old=record(group.path)
        if let poster { try checkOwnership(poster, for:group.path) }
        if let old, old.poster != nil, old.group.target != group.target, poster == nil {
            throw Problem("此二维码已发布，请通过「编辑页面二维码」更新。")
        }
        let value=DomesticRecord(group:group, poster:old?.poster ?? poster,createdAt:old == nil ? Date() : old?.createdAt)
        if let i=updated.firstIndex(where:{$0.group.path==group.path}){updated[i]=value}
        else{updated.insert(value,at:0)}
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONEncoder().encode(updated).write(to:file,options:.atomic)
        items=updated
    }
}

enum CaoLiao {
    static let create=URL(string:"https://cli.im/img")!
    static let manage=URL(string:"https://console.cli.im/")!
    static func isUploadPage(_ url:URL) -> Bool {
        url.scheme == "https" && ["cli.im","console.cli.im"].contains(url.host?.lowercased()) &&
        url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }
    static func isPublicHost(_ host:String)->Bool {
        let allowed=["qr61.cn","qr71.cn","qr14.cn","clewm.net"]
        return allowed.contains { host == $0 || host.hasSuffix("."+$0) } && !host.contains("static")
    }
    // Old printed codes may use HTTP. Compare their public paths independently of tracking parameters.
    static func posterIdentity(_ raw: String) throws -> String {
        guard let url = URL(string:raw), let host = url.host?.lowercased(), isPublicHost(host),
              url.user == nil, url.password == nil,
              (url.scheme == "http" && (url.port == nil || url.port == 80)) ||
              (url.scheme == "https" && (url.port == nil || url.port == 443)) else {
            throw Problem("草料固定网址无效。")
        }
        let path = url.standardized.path.trimmingCharacters(in: CharacterSet(charactersIn:"/"))
        guard !path.isEmpty else { throw Problem("草料固定网址无效。") }
        return host + "/" + path
    }
    @MainActor static func visiblePoster(in web:WKWebView) async ->String? {
        let config=WKSnapshotConfiguration()
        config.snapshotWidth=NSNumber(value:max(1000,web.bounds.width))
        guard let image=try? await web.takeSnapshot(configuration:config),let data=image.tiffRepresentation else{return nil}
        return await Task.detached(priority:.utility){try? PosterCapture.publicCode(data)}.value
    }
    static func poster(_ raw:String, group:GroupCode)throws ->String{
        let clean=try QR.link(raw)
        guard let url=URL(string:clean),let host=url.host?.lowercased(),
              clean != group.target, isPublicHost(host), !url.path.trimmingCharacters(in:CharacterSet(charactersIn:"/")).isEmpty
        else{throw Problem("请选择草料生成的固定二维码，或粘贴它的公开扫码链接。")}
        return clean
    }
}

private struct CaoLiaoWebView:NSViewRepresentable {
    let web:WKWebView
    let url:URL
    let upload:URL
    let didDownload:(URL)->Void
    func makeCoordinator()->Coordinator{Coordinator(upload,didDownload)}
    func makeNSView(context:Context)->WKWebView{
        web.uiDelegate=context.coordinator;web.navigationDelegate=context.coordinator
        web.allowsBackForwardNavigationGestures=true
        if url != CaoLiao.manage {web.load(URLRequest(url:url))}
        return web
    }
    func updateNSView(_ v:WKWebView, context:Context){}
    @MainActor final class Coordinator:NSObject,WKUIDelegate,WKNavigationDelegate,WKDownloadDelegate{
        let upload:URL
        let didDownload:(URL)->Void
        var destinations:[ObjectIdentifier:URL]=[:]
        init(_ u:URL,_ callback:@escaping(URL)->Void){upload=u;didDownload=callback}
        func webView(_ webView:WKWebView,runOpenPanelWith parameters:WKOpenPanelParameters,initiatedByFrame frame:WKFrameInfo,completionHandler:@escaping ([URL]?)->Void){
            guard let page = webView.url, let origin = frame.request.url,
                  CaoLiao.isUploadPage(page), CaoLiao.isUploadPage(origin),
                  page.host == origin.host else { completionHandler(nil); return }
            let source=origin.host?.lowercased() ?? ""
            if frame.isMainFrame, source=="cli.im", page.path=="/img", origin.path=="/img" { completionHandler([upload]); return }
            if source=="cli.im" || source=="console.cli.im" {
                let tr = LiveLanguage.current
                let alert=NSAlert();alert.messageText=tr("上传当前选中的二维码？")
                alert.addButton(withTitle:tr("使用当前二维码"));alert.addButton(withTitle:tr("选择其他图片…"));alert.addButton(withTitle:tr("取消"))
                switch alert.runModal() {
                case .alertFirstButtonReturn: completionHandler([upload]);return
                case .alertSecondButtonReturn: break
                default:completionHandler(nil);return
                }
            }
            let panel=NSOpenPanel();panel.allowedContentTypes=[.image];panel.directoryURL=upload.deletingLastPathComponent()
            panel.allowsMultipleSelection=parameters.allowsMultipleSelection
            panel.prompt=LiveLanguage.current("上传图片");panel.begin { response in completionHandler(response == .OK ? panel.urls : nil) }
        }
        func webView(_ webView:WKWebView,createWebViewWith configuration:WKWebViewConfiguration,for action:WKNavigationAction,windowFeatures:WKWindowFeatures)->WKWebView? {
            if action.targetFrame==nil, let u=action.request.url,["http","https"].contains(u.scheme ?? ""){webView.load(action.request)}
            return nil
        }
        func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping (WKNavigationActionPolicy)->Void){
            decisionHandler(action.shouldPerformDownload ? .download : .allow)
        }
        func webView(_ webView:WKWebView,decidePolicyFor response:WKNavigationResponse,decisionHandler:@escaping(WKNavigationResponsePolicy)->Void){
            decisionHandler(response.canShowMIMEType ? .allow : .download)
        }
        func webView(_ webView:WKWebView,navigationAction:WKNavigationAction,didBecome download:WKDownload){download.delegate=self}
        func webView(_ webView:WKWebView,navigationResponse:WKNavigationResponse,didBecome download:WKDownload){download.delegate=self}
        func download(_ download:WKDownload,decideDestinationUsing response:URLResponse,suggestedFilename:String,completionHandler:@escaping(URL?)->Void){
            let p=NSSavePanel();p.nameFieldStringValue=(suggestedFilename as NSString).lastPathComponent
            p.directoryURL=FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask).first
            p.begin{result in
                let url=result == .OK ? p.url : nil
                if let url {self.destinations[ObjectIdentifier(download)]=url}
                completionHandler(url)
            }
        }
        func downloadDidFinish(_ download:WKDownload) {
            if let url=destinations.removeValue(forKey:ObjectIdentifier(download)){didDownload(url)}
        }
        func download(_ download:WKDownload,didFailWithError error:Error,resumeData:Data?) {
            destinations.removeValue(forKey:ObjectIdentifier(download))
        }
    }
}

struct DomesticPublishing:View{
    @Environment(\.liveLanguage) private var tr
    @Environment(\.dismiss) private var dismiss
    let group:GroupCode
    let initial:URL
    let upload:URL
    let existingPoster:String?
    let previousTarget:String?
    let attach:(String)throws->Void
    @State private var web=CaoLiaoAccount.browser()
    @State private var status=""
    @State private var waitingForResult=false
    @State private var lastCheck=Date.distantPast
    @State private var raw=""
    @State private var showImport=false
    @State private var attempt=0
    @State private var failed=false
    @State private var showWebsite=false
    @State private var needsLogin=false
    @State private var createStage=0
    @State private var stageStarted=Date()
    @State private var isVisible=false
    private var websiteVisible:Bool { showWebsite || needsLogin }
    var body:some View{
        VStack(spacing:0){
            HStack {
                Text(tr(initial == CaoLiao.manage ? "编辑页面二维码" : "发布二维码")).font(.headline)
                Spacer()
                Button(tr(showWebsite ? "收起网页" : "显示草料")) { showWebsite.toggle() }
                    .disabled(needsLogin)
                Button(tr("关闭")){dismiss()}.keyboardShortcut(.cancelAction)
            }.padding(12)
            Divider()
            ZStack {
            CaoLiaoWebView(web:web,url:initial,upload:upload) { url in
                guard existingPoster == nil else{return}
                do {
                    let value=try PosterCapture.publicCode(Data(contentsOf:url))
                    Task {await match(value)}
                } catch {status="可用「导入固定二维码」选择草料下载的二维码图片。"}
            }
            .accessibilityHidden(!websiteVisible)
            .allowsHitTesting(websiteVisible)
            if !websiteVisible {
                Color(nsColor:.windowBackgroundColor)
                VStack(spacing:12) {
                    if failed {Image(systemName:"exclamationmark.circle").font(.title)}
                    else {ProgressView().controlSize(.regular)}
                    Text(tr(status.isEmpty ? "正在连接草料…" : status))
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                }.padding(24)
            }
            }
            Divider()
            if showImport{
                HStack {
                    TextField(tr("草料公开扫码链接"),text:$raw)
                    Button(tr("选择固定二维码截图")){do{if let v=try Importer.file(){raw=v}}catch{status=error.localizedDescription}}
                    Button(tr("保存")){Task {await match(raw,report:true)}}.disabled(raw.isEmpty)
                }.padding(.horizontal,12).padding(.top,8)
            }
            HStack{
                if websiteVisible { Text(tr(status)).font(.callout).foregroundStyle(.secondary) }
                Spacer()
                if existingPoster == nil && !showImport{Button(tr("导入固定二维码…")){showImport=true}}
                if initial == CaoLiao.manage {
                    if failed {Button(tr("重试")){failed=false;attempt+=1}}

                }
            }.padding(12)
        }.frame(minWidth:740,minHeight:465).frame(idealWidth:860,idealHeight:580)
        .task(id:attempt) {
            let monitor=Task { @MainActor in
                while !Task.isCancelled {
                    let login=(try? await web.evaluateJavaScript("Array.from(document.querySelectorAll('iframe[src*=\"user.cli.im/login\"]')).some(e=>e.getBoundingClientRect().height>30)")) as? Bool ?? false
                    needsLogin=login || web.url?.host=="user.cli.im"
                    try? await Task.sleep(for:.seconds(1))
                }
            }
            defer {monitor.cancel()}
            if initial == CaoLiao.manage {
                guard let existingPoster,let previousTarget else {status="缺少原固定二维码。";failed=true;return}
                do {
                    try await PosterUpdate.run(web:web,poster:existingPoster,previous:previousTarget,group:group,upload:upload,status:{status=$0})
                    try Task.checkCancellation()
                    try attach(existingPoster);dismiss()
                } catch {if !Task.isCancelled {status=error.localizedDescription;failed=true}}
            } else {
                while !Task.isCancelled {
                    await checkVisibleResult()
                    if !showWebsite && !needsLogin { await advanceCreation() }
                    try? await Task.sleep(for:.seconds(2))
                }
            }
        }
        .onAppear { isVisible=true }
        .onDisappear {
            isVisible=false
            web.stopLoading()
            try? FileManager.default.removeItem(at:upload.deletingLastPathComponent())
        }
    }
    @MainActor private func advanceCreation() async {
        guard !web.isLoading, let page=web.url, CaoLiao.isUploadPage(page), page.host=="cli.im",page.path=="/img",
              web.url?.query?.contains("enterUrl=") != true else {return}
        if Date().timeIntervalSince(stageStarted)>35 {showWebsite=true;status="请在草料中继续。";return}
        let result=try? await web.callAsyncJavaScript(#"""
        const visible=e=>e.getBoundingClientRect().width>0 && e.getBoundingClientRect().height>0;
        const button=label=>[...document.querySelectorAll('button')].find(e=>visible(e)&&e.textContent.trim()===label&&!e.disabled);
        const files=[...document.querySelectorAll('[aria-label]')].filter(e=>visible(e)&&/^文件[：:]/.test(e.getAttribute('aria-label')));
        const matches=e=>(e.getAttribute('aria-label') || '').replace(/^文件[：:]\s*/,'')===filename;
        const overlays=[...document.querySelectorAll('[role=dialog]')].some(visible);
        if(stage<3 && files.length===1 && matches(files[0]) && !overlays && button('生成二维码')){
            button('生成二维码').click();return 3;
        }
        if(stage===0 && button('上传图片')){button('上传图片').click();return 1;}
        if(stage===1){
            const modal=[...document.querySelectorAll('[role=dialog],.ant-modal')].find(e=>visible(e)&&e.textContent.includes('选择图片'));
            const file=modal?.querySelector('input[type=file]');
            if(file){file.click();return 2;}
        }
        return stage;
        """#,arguments:["stage":createStage,"filename":upload.lastPathComponent],in:nil,contentWorld:.defaultClient)
        if let next=result as? Int,next != createStage {
            createStage=next;stageStarted=Date();status=next==3 ? "正在发布…" : "正在上传…"
        }
    }

    @MainActor private func match(_ code:String,report:Bool=false,editorID:String?=nil) async {
        do {
            let validated = try CaoLiao.poster(code,group:group)
            let target=try await PosterCapture.publishedTarget(validated)
            guard !Task.isCancelled, isVisible else{return}
            guard target == group.target else{
                if report {status="草料页面尚未显示新的二维码，请先在草料保存。"}
                return
            }
            try attach(validated)
            if let editorID {
                UserDefaults.standard.set("https://console.cli.im/nedit/"+editorID, forKey:"editor:"+validated)
            }
            dismiss()
        } catch {if report {status=error.localizedDescription}}
    }

    @MainActor private func checkVisibleResult() async {
        guard let host=web.url?.host,host=="cli.im" || host.hasSuffix(".cli.im"),
              !web.isLoading,web.window != nil else{return}
        // Scan only the result screen. A login page and the new-code form also contain QR images.
        let script = #"""
        (() => {
          const text=document.body?.innerText || "";
          const result=/下载二维码|下载活码|下载码图|生成成功|生码成功|保存二维码|美化二维码|下载图片/.test(text);
          return result || !!document.querySelector('canvas, img[alt*="二维码"], img[src*="qrcode"], iframe');
        })()
        """#
        guard (try? await web.evaluateJavaScript(script)) as? Bool == true else{return}
        if let page=web.url, let components=URLComponents(url:page,resolvingAgainstBaseURL:false),
           page.host=="cli.im", page.path=="/img",
           let code=components.queryItems?.first(where:{$0.name=="enterUrl"})?.value,
           let id=components.queryItems?.first(where:{$0.name=="id"})?.value, Int(id) != nil {
            await match(code,editorID:id)
            return
        }
        guard Date().timeIntervalSince(lastCheck)>5 else{return}
        lastCheck=Date()
        guard let code=await CaoLiao.visiblePoster(in:web) else{return}
        if !waitingForResult {waitingForResult=true;status="正在核对页面二维码…"}
        await match(code)
    }

}
