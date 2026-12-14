import SwiftUI
import WebKit

@MainActor final class CaoLiaoAccount: ObservableObject {
    enum State: Equatable { case checking, signedOut, connected(String?), offline }
    @Published private(set) var state:State = .checking
    private var inFlight: Task<Void,Never>?
    static func browser() -> WKWebView {
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .default()
        return WKWebView(frame:CGRect(x:0,y:0,width:800,height:540),configuration:config)
    }
    private var lastSuccessfulCheck: Date?
    var statusLabel: String {
        switch state {
        case .connected: return "已登录"
        case .signedOut: return "未登录"
        case .checking: return "正在检查…"
        case .offline: return "暂时无法验证"
        }
    }
    var connected:Bool { if case .connected = state {return true};return false }

    func cancelRefresh() { inFlight?.cancel() }

    func refresh(ifStale: Bool = false) async {
        guard !Task.isCancelled else { return }
        if let inFlight {
            await inFlight.value
            return
        }
        if ifStale, let lastSuccessfulCheck, Date().timeIntervalSince(lastSuccessfulCheck) < 60 { return }
        let task = Task { await checkLogin() }
        inFlight = task
        await task.value
        inFlight = nil
    }

    private func checkLogin() async {
        // A failed navigation on a reused web view can leave the previous profile in its DOM.
        let probe = Self.browser()
        defer { probe.stopLoading() }
        var request=URLRequest(url:CaoLiao.create)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        probe.load(request)
        let deadline=Date().addingTimeInterval(16)
        var guestSince:Date?
        while !Task.isCancelled,Date()<deadline {
            do {try await Task.sleep(for:.milliseconds(400))} catch {return}
            guard !probe.isLoading, let page=probe.url, CaoLiao.isUploadPage(page), page.host=="cli.im" else {continue}
            let script = #"""
                (() => {
                    const links=Array.from(document.links);
                    const profile=links.find(a=>a.hostname==="console.cli.im" && a.pathname==="/setting/user");
                    const logout=links.some(a=>a.hostname==="user.cli.im" && a.pathname.includes("/login/out"));
                    if(profile && logout){
                        const digits=profile.textContent.match(/1[3-9]\d{9}/);
                        return digits ? digits[0].slice(0,3)+"••••"+digits[0].slice(-4) : "已连接草料";
                    }
                    return links.some(a=>a.hostname==="user.cli.im" && a.pathname==="/login")?"guest":"";
                })()
                """#
            guard let result=(try? await probe.evaluateJavaScript(script)) as? String,!result.isEmpty else{continue}
            if result != "guest" { guard !Task.isCancelled else {return}; lastSuccessfulCheck=Date(); state = .connected(result == "已连接草料" ? nil : result);return }
            if guestSince==nil { guestSince=Date() }
            if let guestSince,Date().timeIntervalSince(guestSince)>1.5 {guard !Task.isCancelled else {return}; lastSuccessfulCheck=Date(); state = .signedOut;return}
        }
        if !Task.isCancelled { lastSuccessfulCheck=nil; state = .offline }
    }
}

private struct AccountPage:NSViewRepresentable {
    let url:URL
    func makeNSView(context:Context)->WKWebView {
        let web=CaoLiaoAccount.browser()
        web.load(URLRequest(url:url))
        return web
    }
    func updateNSView(_ view:WKWebView,context:Context){}
}

struct CaoLiaoAccountSheet:View {
    @ObservedObject var account:CaoLiaoAccount
    let groupName: String?
    let actionTitle: String
    let nextAction: () -> Void
    @Environment(\.liveLanguage) private var tr
    @Environment(\.dismiss) private var dismiss
    @State private var signIn=false
    @State private var refreshing=false
    @State private var manage=false
    var body:some View {
        VStack(spacing:0) {
            HStack {
                if signIn || manage {
                    Button { signIn = false; manage = false } label: { Image(systemName:"chevron.left") }
                        .accessibilityLabel(tr("返回账号"))
                }
                Text(tr("草料账号")).font(.headline)
                Spacer()
                Button(tr("完成")){dismiss()}.keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            if signIn || manage {
                AccountPage(url:manage ? CaoLiao.manage : URL(string:"https://user.cli.im/login")!)
                    .id(manage).frame(minWidth:680,minHeight:440)
            } else {
                VStack(spacing:16) {
                    Image(systemName:account.connected ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                        .font(.system(size:38)).foregroundStyle(.secondary)
                    Text(tr(account.statusLabel)).font(.headline)
                    if refreshing || account.state == .checking {
                        ProgressView().controlSize(.small)
                    } else if account.connected {
                        if case .connected(let identifier?) = account.state {
                            Text(identifier).foregroundStyle(.secondary)
                        }
                        if let groupName { Text(groupName).lineLimit(1).truncationMode(.middle) }
                        HStack {
                            Button(actionTitle, action:nextAction).buttonStyle(LiveAction(primary:true))
                            Button(tr("打开草料后台")){manage=true}
                        }
                    } else if account.state == .offline {
                        Button(tr("重新检查")){ Task { refreshing=true; await account.refresh(); refreshing=false } }
                    } else {
                        Button(tr("微信登录")){signIn=true}.buttonStyle(LiveAction(primary:true))
                    }
                }.padding(.horizontal,20).frame(width:448,height:245)
            }
        }
        .task {
            refreshing=true;await account.refresh();refreshing=false
        }
        .onChange(of:manage) { _, open in
            if !open { Task { refreshing=true; await account.refresh(); refreshing=false } }
        }
        .onDisappear {
            if manage || signIn { Task { await account.refresh() } }
        }
        .task(id:signIn) {
            guard signIn else{return}
            while !Task.isCancelled {
                do {try await Task.sleep(for:.seconds(4))} catch {return}
                await account.refresh()
                if account.connected { signIn=false;return }
            }
        }
    }
}
