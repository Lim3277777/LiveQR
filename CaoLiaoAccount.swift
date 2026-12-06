import SwiftUI
import WebKit

@MainActor final class CaoLiaoAccount: ObservableObject {
    enum State: Equatable { case checking, signedOut, connected(String), offline }
    @Published private(set) var state:State = .checking
    private var checking=false
    static func browser() -> WKWebView {
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .default()
        return WKWebView(frame:CGRect(x:0,y:0,width:800,height:540),configuration:config)
    }
    private lazy var probe=CaoLiaoAccount.browser()
    private var lastSuccessfulCheck: Date?
    var label:String {
        switch state {
        case .connected(let name):return name
        case .signedOut:return "微信登录草料"
        default:return "草料账号"
        }
    }
    var connected:Bool { if case .connected = state {return true};return false }

    func refresh(ifStale: Bool = false) async {
        if ifStale, let lastSuccessfulCheck, Date().timeIntervalSince(lastSuccessfulCheck) < 60 { return }
        guard !Task.isCancelled, !checking else {return}
        checking=true
        defer { checking=false; if Task.isCancelled { probe.stopLoading() } }
        var request=URLRequest(url:CaoLiao.create)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        probe.load(request)
        let deadline=Date().addingTimeInterval(16)
        var guestSince:Date?
        while !Task.isCancelled,Date()<deadline {
            do {try await Task.sleep(for:.milliseconds(400))} catch {return}
            guard !probe.isLoading, probe.url?.host=="cli.im" else {continue}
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
            if result != "guest" { guard !Task.isCancelled else {return}; lastSuccessfulCheck=Date(); state = .connected(result);return }
            if guestSince==nil { guestSince=Date() }
            if let guestSince,Date().timeIntervalSince(guestSince)>1.5 {guard !Task.isCancelled else {return}; lastSuccessfulCheck=Date(); state = .signedOut;return}
        }
        if !Task.isCancelled {state = .offline}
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
    @Environment(\.dismiss) private var dismiss
    @State private var signIn=false
    @State private var refreshing=false
    @State private var manage=false
    var body:some View {
        VStack(spacing:0) {
            HStack {
                Text("草料账号").font(.headline)
                Spacer()
                Button("完成"){dismiss()}.keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            if signIn || manage {
                AccountPage(url:manage ? CaoLiao.manage : URL(string:"https://user.cli.im/login")!).frame(minWidth:680,minHeight:440)
            } else {
                VStack(spacing:16) {
                    Image(systemName:account.connected ? "person.crop.circle.badge.checkmark" : "person.crop.circle")
                        .font(.system(size:38)).foregroundStyle(.secondary)
                    if refreshing {ProgressView().controlSize(.small)}
                    else if account.connected {
                        Text(account.label).font(.headline)
                        Button("打开草料后台"){manage=true}
                    } else {
                        Button("微信登录"){signIn=true}.buttonStyle(.borderedProminent)
                    }
                    if account.state == .offline && !refreshing {Button("重新连接"){Task { await account.refresh() }}}
                }.frame(width:380,height:190)
            }
        }
        .task {
            refreshing=true;await account.refresh();refreshing=false
            if account.state == .signedOut {signIn=true}
        }
        .task(id:signIn) {
            guard signIn else{return}
            while !Task.isCancelled {
                do {try await Task.sleep(for:.seconds(4))} catch {return}
                await account.refresh()
                if account.connected {dismiss();return}
            }
        }
    }
}
