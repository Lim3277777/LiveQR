import SwiftUI
import UniformTypeIdentifiers

private struct BrandMark: View {
    private static let image = Bundle.main.url(forResource:"Brand",withExtension:"png").flatMap { NSImage(contentsOf:$0) }
    var body: some View {
        if let image = Self.image { Image(nsImage:image).resizable().scaledToFit().accessibilityHidden(true) }
    }
}

private struct CodePreview: View {
    let text: String
    @State private var rendered: (String, CGImage)?
    var body: some View {
        Group {
            if let image = QR.cachedPreview(text) ?? (rendered?.0 == text ? rendered?.1 : nil) {
                Image(decorative: image, scale: 1).resizable().interpolation(.none).scaledToFit()
            } else {
                Color.white
            }
        }
        .accessibilityElement().accessibilityLabel("二维码预览")
        .task(id: text) {
            guard !text.isEmpty, rendered?.0 != text else { return }
            if let ready = QR.cachedPreview(text) {
                rendered = (text, ready)
                return
            }
            let value = text
            let result = await Task.detached(priority: .userInitiated) { try? QR.preview(value) }.value
            guard !Task.isCancelled, let result else { return }
            rendered = (value, result)
        }
    }
}

private struct Choice: Hashable { let path: String; let online: Bool }
private enum Panel: Identifiable {
    case edit(GroupCode?, Bool, String), connect, account, domestic(GroupCode,URL,URL)
    var id: String {
        switch self { case let .edit(g,_,_): return g?.path ?? "new"; case .account: return "account"; case .connect: return "connect"; case .domestic: return "domestic" }
    }
}

@main struct LiveQRApp: App {
    @StateObject private var library = Library()
    var body: some Scene {
        Window("活码台", id:"library") { LibraryView().environmentObject(library) }
            .defaultSize(width:850,height:540)
            .commands { CommandGroup(replacing:.newItem) {
                Button("新建群活码") { NotificationCenter.default.post(name:.init("newGroupCode"),object:nil) }
                    .keyboardShortcut("n")
            } }
    }
}

private struct LibraryView: View {
    @EnvironmentObject var lib: Library
    @StateObject private var cn = DomesticLibrary()
    @StateObject private var account = CaoLiaoAccount()
    @State private var posterInbox = PosterInbox()
    @AppStorage("publishRegion") private var region = "国内"
    @State private var selection: Choice?
    private var overseasDrafts:[GroupCode] {
        var result=lib.drafts
        var ids=Set((result+lib.online).map(\.path))
        let hidden = excluded(overseasExcluded)
        for record in cn.items where !hidden.contains(record.group.path) && ids.insert(record.group.path).inserted {result.append(record.group)}
        return result
    }
    private var domesticGroups:[GroupCode] {
        var groups=cn.items.map(\.group)
        var ids=Set(groups.map(\.path))
        let hidden = excluded(domesticExcluded)
        for g in lib.drafts+lib.online where !hidden.contains(g.path) && ids.insert(g.path).inserted {groups.append(g)}
        return groups
    }
    @State private var panel: Panel?
    @State private var busy = false
    @State private var pendingPublish:GroupCode?
    private enum PosterStatus {
        case checking, verified, failed(String)
    }
    private struct PosterCheck {
        let id = UUID()
        let target: String
        var status: PosterStatus
    }
    @State private var checks: [URL:PosterCheck] = [:]
    @State private var notice = ""
    @State private var selecting = false
    @State private var checked = Set<Choice>()
    @State private var deletion: [Choice] = []
    @State private var confirmDeletion = false
    private var availableChoices:[Choice] {
        if region == "国内" { return domesticGroups.map { Choice(path:$0.path,online:false) } }
        return lib.online.map { Choice(path:$0.path,online:true) } + overseasDrafts.map { Choice(path:$0.path,online:false) }
    }
    private func name(_ key:Choice) -> String {
        let groups = region == "国内" ? domesticGroups : (key.online ? lib.online : overseasDrafts)
        return groups.first { $0.path == key.path }?.name ?? key.path
    }
    @AppStorage("domesticExcluded") private var domesticExcluded = Data()
    @AppStorage("overseasExcluded") private var overseasExcluded = Data()
    private func excluded(_ data: Data) -> Set<String> { (try? JSONDecoder().decode(Set<String>.self, from:data)) ?? [] }
    @State private var importingNewImage = false
    @State private var hover = false
    private var detailChoice:Choice? { selecting ? (checked.count==1 ? checked.first : nil) : selection }
    private var current: GroupCode? {
        guard let s = detailChoice else { return nil }
        if region == "国内" { return domesticGroups.first{$0.path==s.path} }; return (s.online ? lib.online : overseasDrafts).first { $0.path == s.path }
    }
    @State private var regionSelection: [String: Choice] = [:]
    private var regionPicker: Binding<String> {
        Binding(get: { region }, set: { destination in
            guard region != destination else { return }
            regionSelection[region] = selection
            let previous = selection
            region = destination
            selecting = false
            checked.removeAll()
            notice = ""
            selection = regionSelection[destination] ?? previous
            restoreChoice()
        })
    }
    private var navigation: some View {
        NavigationSplitView {
            List(selection:$selection) {
                if region == "国内" {
                    let published = Set(cn.items.compactMap { $0.poster == nil ? nil : $0.group.path })
                    let groups = domesticGroups
                    let live = groups.filter { published.contains($0.path) }
                    if !live.isEmpty { Section("已发布") { rows(live,online:false) } }
                    Section("本机草稿") { rows(groups.filter { !published.contains($0.path) },online:false) }
                } else {
                    if !lib.online.isEmpty { Section("已发布") { rows(lib.online,online:true) } }
                    Section("本机草稿") {
                        rows(overseasDrafts,online:false)
                    }
                }
            }
            .safeAreaInset(edge:.top) {
                Picker("发布地区",selection:regionPicker) {
                    Text("国内").tag("国内"); Text("国外").tag("国外")
                }.pickerStyle(.segmented).labelsHidden().padding(.horizontal,10).padding(.vertical,8)
            }
            .navigationTitle("群活码")
            .safeAreaInset(edge:.bottom) {
                let domestic = region == "国内"
                Button {
                    if domestic { panel = .account } else { pendingPublish = nil; panel = .connect }
                } label: {
                    HStack {
                        Image(systemName: domestic && account.connected ? "person.crop.circle.badge.checkmark" : (domestic ? "person.crop.circle" : "icloud"))
                        VStack(alignment:.leading, spacing:2) {
                            Text(domestic ? "草料账号" : "Cloudflare 连接")
                            if domestic { Text(account.statusLabel).font(.caption) }
                        }
                        Spacer()
                        Image(systemName:"chevron.right").font(.caption2)
                    }.padding(12).contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.secondary)
            }.navigationSplitViewColumnWidth(min:175,ideal:200,max:250)
        } detail: {
            Group {
                if let g = current, let s = detailChoice {
                    if region == "国内" { domesticDetail(g) } else { detail(g, online:s.online).id(s) }
                } else if selecting {
                    Text(checked.isEmpty ? "选择二维码" : "已选 \(checked.count) 项")
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing:16) {
                        BrandMark().frame(width:112,height:112)
                        Text("添加微信群二维码").font(.title2.weight(.semibold))
                        Button("选择群码截图…") { importingNewImage = true }.buttonStyle(.borderedProminent).controlSize(.large)
                    }.padding(36).frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }.overlay { if hover { RoundedRectangle(cornerRadius:14).strokeBorder(Color.primary,style:StrokeStyle(lineWidth:3,dash:[7])).padding(10).allowsHitTesting(false) } }
            .onDrop(of:[UTType.fileURL, .image], isTargeted:$hover) { providers in
                guard !busy, panel == nil, let p = providers.first else { return false }
                importDrop(p); return true
            }
            .toolbar {
                Button(selecting ? "完成" : "选择") { checked.removeAll(); selecting.toggle() }
                if selecting {
                    Button(role:.destructive) {
                        deletion = availableChoices.filter { checked.contains($0) }
                        confirmDeletion = !deletion.isEmpty
                    } label: { Label("删除",systemImage:"trash") }
                    .disabled(checked.isEmpty)
                }
                Button { panel = .edit(nil,false,"") } label:{ Label("新建群活码",systemImage:"plus") }.help("新建群活码（⌘N）")
            }
        }
    }
    private var presented: some View {
        navigation.frame(minWidth:690,minHeight:450)
        .disabled(busy).overlay { if busy { ProgressView().padding(16).background(.regularMaterial,in:RoundedRectangle(cornerRadius:12)) } }
        .fileImporter(isPresented:$importingNewImage, allowedContentTypes:[.image]) { result in
            do { start(try Importer.image(result.get())) }
            catch let error as CocoaError where error.code == .userCancelled { return }
            catch { lib.problem = error.localizedDescription }
        }
        .sheet(item:$panel,content:sheetContent)
        .alert("活码台", isPresented:Binding(get:{lib.problem != nil},set:{if !$0 { lib.problem = nil }})) { Button("好", role:.cancel) {} } message:{ Text(lib.problem ?? "") }
        .alert(deletion.count == 1 ? "删除「" + (deletion.first.map(name) ?? "") + "」？" : "删除选中的 \(deletion.count) 个二维码？",
               isPresented:$confirmDeletion) {
            Button("取消",role:.cancel) {}
            Button("删除",role:.destructive) { remove(deletion) }
        } message: {
            let published = deletion.contains { region == "国内" ? cn.record($0.path)?.poster != nil : $0.online }
            let names=deletion.count>1 ? deletion.map(name).joined(separator:"、")+"\n" : ""
            Text(names + (published ? "已分享的固定码将失效。" : "所选草稿将从这台 Mac 删除。"))
        }
    }
    var body:some View {
        presented.onOpenURL { url in
            guard url.isFileURL, panel == nil, !busy else { return }
            do {
                let data=try Data(contentsOf:url)
                if let code=try? PosterCapture.publicCode(data) {
                    Task {
                        do {
                            let target=try await PosterCapture.publishedTarget(code)
                            let matches=cn.items.filter{$0.group.target==target}
                            guard matches.count==1,let group=matches.first?.group else {throw Problem("请在对应的群详情中选择「导入固定码」。")}
                            if let previous=cn.record(group.path)?.poster,previous != code {throw Problem("这个群已有另一个固定二维码。")}
                            try cn.save(group,poster:code)
                            checked.removeAll(); selecting=false; region="国内";selection=Choice(path:group.path,online:false)
                        } catch {lib.problem=error.localizedDescription}
                    }
                } else {start(try QR.read(data))}
            }
            catch { lib.problem = error.localizedDescription }
        }
        .onReceive(NotificationCenter.default.publisher(for:.init("newGroupCode"))) { _ in
            if panel == nil && !busy { panel = .edit(nil,false,"") }
        }
        .task(id: cn.items.contains { $0.poster == nil }) {
            guard cn.items.contains(where:{ $0.poster == nil }) else { return }
            while !Task.isCancelled {
                await posterInbox.scan(cn)
                try? await Task.sleep(for:.seconds(5))
            }
        }
        .task(id:region == "国内") {
            guard region == "国内" else {return}
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            await account.refresh(ifStale: true)
            if account.state == .offline {
                try? await Task.sleep(for:.seconds(3))
                if !Task.isCancelled {await account.refresh()}
            }
        }
        .onAppear { restoreChoice(); if let issue=cn.issue {lib.problem=issue} }
        .task(id:region) {
            guard region == "国外",lib.hub == nil, let url = UserDefaults.standard.string(forKey:"serviceURL"),
                  let secret = try? await Task.detached(operation:{try AccessStore.read(url)}).value, let h = try? Hub(address:url) else { return }
            do {
                try await h.login(secret)
                let groups = try await h.groups()
                guard !Task.isCancelled, region == "国外", lib.hub == nil else { return }
                lib.hub = h; lib.online = groups
                if selection == nil { restoreChoice() }
            } catch { if !Task.isCancelled && region == "国外" { notice = "暂时无法连接固定网址" } }
        }
        .onChange(of:selection) { _,_ in notice = "" }
    }
    @ViewBuilder private func sheetContent(_ p:Panel)->some View {
            switch p {
            case .account:
                let selected = current
                let published = selected.flatMap { cn.record($0.path)?.poster } != nil
                CaoLiaoAccountSheet(account: account, groupName: selected?.name,
                                    actionTitle: selected == nil ? "新建群活码" : (published ? "更换群码…" : "发布二维码…")) {
                    if let selected, !published { openDomestic(selected, CaoLiao.create) }
                    else { panel = .edit(selected, false, "") }
                }
            case let .domestic(group,url,file):
                DomesticPublishing(group:group,initial:url,upload:file,existingPoster:cn.record(group.path)?.poster,previousTarget:cn.record(group.path)?.group.target){ entry in
                    let same=cn.record(group.path)?.group.target == group.target
                    try cn.save(group,poster:entry)
                    if url == CaoLiao.manage {notice = same ? "已核对" : "已更新"}
                    else {notice = "固定二维码已保存"}
                }
                    .onDisappear { Task {await account.refresh()} }
                    .onChange(of:cn.record(group.path)?.poster) { old, new in
                        if old == nil,new != nil,url == CaoLiao.create { panel=nil }
                    }
            case .connect: ConnectSheet { hub, entries in
                lib.hub = hub; lib.online = entries
                if selection == nil, let g = entries.first { selection = Choice(path:g.path, online:true) }
                panel = nil
                if let draft = pendingPublish { pendingPublish=nil; publish(draft) }
            }
            case let .edit(old, online, seed):
                Editor(old:old, seed:seed, online:online || (region == "国内" && old.flatMap { cn.record($0.path)?.poster } != nil)) { entry in
                    if region == "国内" {
                        if let old, entry.target != old.target {
                            guard let url = URL(string:entry.target), url.host?.lowercased() == "weixin.qq.com",
                                  ["g","g2"].contains(url.pathComponents.dropFirst().first ?? "") else {
                                throw Problem("请选择微信「群二维码」截图。")
                            }
                            if cn.record(old.path)?.poster != nil {
                                panel = try domesticPanel(entry, CaoLiao.manage)
                                return
                            }
                        }
                        try cn.save(entry)
                    } else if online {
                        guard let hub = lib.hub else { throw Problem("请先连接发布服务。") }
                        let saved = try await hub.save(entry,update:true,previous:old)
                        lib.online = lib.online.map { $0.path == saved.path ? saved : $0 }
                        verify(entry, path:entry.path, hub:hub)
                    } else { try lib.saveDraft(entry) }
                    selection = Choice(path:entry.path,online:online); panel = nil
                }
            }
        }
    private func restoreChoice() {
        if region == "国内" {
            let g=domesticGroups.first{$0.path==selection?.path} ?? domesticGroups.first
            selection=g.map{Choice(path:$0.path,online:false)}
        } else {
            let available=lib.online.map{Choice(path:$0.path,online:true)}+overseasDrafts.map{Choice(path:$0.path,online:false)}
            selection=available.first{$0.path==selection?.path} ?? available.first
        }
    }
    private func remove(_ choices:[Choice]) {
        let domestic = region == "国内"
        busy = true
        Task { @MainActor in
            defer { busy=false; restoreChoice() }
            do {
                for choice in choices {
                    if domestic {
                        if let poster=cn.record(choice.path)?.poster {
                            try await DomesticRemoval.delete(poster:poster, name:name(choice))
                            guard cn.record(choice.path)?.poster == poster else {throw Problem("所选活码已改变。")}
                            UserDefaults.standard.removeObject(forKey:"editor:"+poster)
                        }
                        try cn.remove(choice.path)
                        domesticExcluded = try JSONEncoder().encode(excluded(domesticExcluded).union([choice.path]))
                    } else {
                        if choice.online {
                            guard let hub=lib.hub else { throw Problem("请连接国外服务。") }
                            _ = try await hub.request("api/mapping",method:"DELETE",body:JSONEncoder().encode(["path":choice.path]))
                            lib.online = try await hub.groups()
                            guard !lib.online.contains(where:{$0.path==choice.path}) else { throw Problem("固定码仍在使用。") }
                        } else if lib.drafts.contains(where:{$0.path==choice.path}) {
                            try lib.store(lib.drafts.filter{$0.path != choice.path})
                        }
                        overseasExcluded = try JSONEncoder().encode(excluded(overseasExcluded).union([choice.path]))
                    }
                    checked.remove(choice)
                }
                selecting=false
            } catch is CancellationError { return } catch { lib.problem=error.localizedDescription }
        }
    }
    private func importDomesticPoster(_ group:GroupCode) {
        do {
            guard let raw = try Importer.file() else {return}
            let poster = try CaoLiao.poster(raw, group:group)
            Task {
                do {
                    guard try await PosterCapture.publishedTarget(poster) == group.target else {
                        throw Problem("这个固定码里的群邀请与所选群不一致。")
                    }
                    try cn.save(group,poster:poster)
                    notice = "固定二维码已保存"
                } catch { lib.problem = error.localizedDescription }
            }
        } catch {lib.problem=error.localizedDescription}
    }
    private func openDomestic(_ g:GroupCode,_ url:URL) {
        do { panel = try domesticPanel(g,url) } catch { lib.problem = error.localizedDescription }
    }
    private func domesticPanel(_ g:GroupCode, _ url:URL) throws -> Panel {
        if url == CaoLiao.create { try cn.save(g) }
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("LiveQR-Uploads").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let name=g.name.components(separatedBy: CharacterSet(charactersIn:"/:").union(.controlCharacters)).joined(separator:"-")
        let file=dir.appendingPathComponent(String(name.prefix(80)) + "-群码.png")
        try QR.png(g.target).write(to:file,options:.atomic)
        return .domestic(g,url,file)
    }
    private func domesticDetail(_ g:GroupCode)->some View {
        let poster=cn.record(g.path)?.poster.flatMap(URL.init(string:))
        return VStack(spacing:15) {
            detailHeader(g, url:poster)
            HStack {
                if let poster {
                    publishedActions(poster, name:g.name+"-国内")
                } else {
                    Button("发布二维码…"){openDomestic(g,CaoLiao.create)}.buttonStyle(.borderedProminent)
                    Button("导入固定码…"){importDomesticPoster(g)}
                }
                Button("更换群码…"){panel = .edit(g,false,"")}
            }
            if let poster {
                verification(g, url:poster) {
                    runCheck(g, url:poster) {
                        guard let target = try await PosterCapture.publishedTarget(poster.absoluteString) else {
                            throw Problem("无法从草料页面读取群码。")
                        }
                        guard target == g.target else {
                            throw Problem("固定码显示的群邀请与本机记录不一致。")
                        }
                    }
                }
            }
            Text(notice).font(.caption).foregroundStyle(.secondary).frame(height:13)
        }.padding(20).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    @ViewBuilder private func detailHeader(_ group:GroupCode, url:URL?) -> some View {
        CodePreview(text:url?.absoluteString ?? group.target)
            .frame(width:172,height:172).padding(12)
            .background(.white,in:RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).stroke(.secondary.opacity(0.15)))
        Text(group.name.isEmpty ? group.path : group.name).font(.title2.weight(.semibold))
        if let url {
            Text(url.absoluteString).font(.callout.monospaced()).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
    }
    @ViewBuilder private func publishedActions(_ url:URL, name:String) -> some View {
        Button("保存二维码…") { export(url, name:name) }.buttonStyle(.borderedProminent)
        Button("复制链接") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString,forType:.string)
            notice = "链接已复制"
        }
    }
    @ViewBuilder private func rows(_ groups:[GroupCode], online:Bool) -> some View {
        ForEach(groups) { g in
            let key=Choice(path:g.path,online:online)
            HStack {
                if selecting {
                    Toggle(g.name,isOn:Binding(get:{checked.contains(key)},set:{ value in
                        if value { checked.insert(key) } else { checked.remove(key) }
                    })).toggleStyle(.checkbox).lineLimit(1)
                } else {
                    Label(g.name.isEmpty ? g.path : g.name,systemImage:"person.2").lineLimit(1)
                }
            }.tag(key)
        }
    }
    private func detail(_ g:GroupCode, online:Bool) -> some View {
        let url = online ? lib.hub?.root.appendingPathComponent(g.path) : nil
        return VStack(spacing:15) {
            detailHeader(g, url:url)
            if let url {
                if !g.enabled || !g.expiry.isEmpty { Text(!g.enabled ? "服务端已停用" : "服务端截止日期 " + g.expiry).font(.caption).foregroundStyle(.orange) }
                HStack {
                    publishedActions(url, name:g.name)
                    Button("更换群码…") { panel = .edit(g,true,"") }
                }
                if let hub = lib.hub {
                    verification(g, url:url) { verify(g, path:g.path, hub:hub) }
                }
            } else {
                HStack {
                    Button(lib.hub == nil ? "开通并发布…" : "发布二维码") {
                        if lib.hub == nil { pendingPublish=g; panel = .connect } else { publish(g) }
                    }.buttonStyle(.borderedProminent)
                    Button("更换群码…") { panel = .edit(g,false,"") }
                }
            }
            Text(notice).font(.caption).foregroundStyle(.secondary).frame(height:13)
        }.padding(20).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    @ViewBuilder private func verification(_ group: GroupCode, url: URL, action: @escaping () -> Void) -> some View {
        if let check = checks[url], check.target == group.target {
            switch check.status {
            case .checking:
                HStack { ProgressView().controlSize(.small); Text("正在核对…") }
            case .verified:
                HStack {
                    Label("已核对", systemImage:"checkmark.circle")
                    Button("再次核对", action:action)
                }
            case .failed(let reason):
                VStack {
                    Text(reason).font(.caption).textSelection(.enabled)
                    Button("重新核对", action:action)
                }
            }
        } else {
            Button("核对固定码", action:action)
        }
    }
    private func verify(_ group:GroupCode, path:String, hub:Hub) {
        runCheck(group, url:hub.root.appendingPathComponent(path)) {
            try await hub.verifyPoster(path:path, target:group.target)
        }
    }
    private func runCheck(_ group:GroupCode, url:URL, read: @escaping () async throws -> Void) {
        let check = PosterCheck(target:group.target, status:.checking)
        checks[url] = check
        Task { @MainActor in
            let result: PosterStatus
            do {
                try await read()
                result = .verified
            } catch { result = .failed(error.localizedDescription) }
            if checks[url]?.id == check.id { checks[url]?.status = result }
        }
    }
    private func publish(_ g:GroupCode) {
        guard let hub = lib.hub, !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let result = try await hub.save(g,update:false)
                lib.online.insert(result,at:0)
                verify(g, path:g.path, hub:hub)
                selection = Choice(path:g.path,online:true)
                try lib.store(lib.drafts.filter { $0.path != g.path })
            } catch { lib.problem = error.localizedDescription }
        }
    }
    private func export(_ url:URL,name:String) {
        let p = NSSavePanel(); p.allowedContentTypes = [.png]; p.nameFieldStringValue = (name.isEmpty ? "微信群" : name) + "-海报码.png"
        p.directoryURL = FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask).first
        guard p.runModal() == .OK, let dest = p.url else { return }
        do { try QR.png(url.absoluteString).write(to:dest, options:.atomic); notice = "二维码已保存" } catch { lib.problem = error.localizedDescription }
    }
    private func start(_ text:String) { panel = .edit(nil,false,text) }
    private func importDrop(_ provider:NSItemProvider) {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadDataRepresentation(forTypeIdentifier:UTType.fileURL.identifier) { data,_ in
                Task { @MainActor in
                    do {
                        guard let data, let url = URL(dataRepresentation:data, relativeTo:nil), url.isFileURL else { throw Problem("无法读取拖入的文件。") }
                        start(try QR.read(Data(contentsOf:url)))
                    } catch { lib.problem = error.localizedDescription }
                }
            }
        } else {
            provider.loadDataRepresentation(forTypeIdentifier:UTType.image.identifier) { data,_ in
                Task { @MainActor in
                    do { guard let data else { throw Problem("无法读取图片。") }; start(try QR.read(data)) }
                    catch { lib.problem = error.localizedDescription }
                }
            }
        }
    }
}

enum Importer {
    static func image(_ url:URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try QR.read(Data(contentsOf:url))
    }
    @MainActor static func file() throws -> String? {
        let p = NSOpenPanel(); p.allowedContentTypes = [.image]; p.prompt = "识别群码"
        guard p.runModal() == .OK, let url = p.url else { return nil }
        return try QR.read(Data(contentsOf:url))
    }
    @MainActor static func paste() throws -> String {
        let pb = NSPasteboard.general
        if let img = NSImage(pasteboard:pb), let data = img.tiffRepresentation { return try QR.read(data) }
        if let items = pb.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL], let u = items.first { return try QR.read(Data(contentsOf:u)) }
        if let text = pb.string(forType:.string) { return try QR.link(text) }
        throw Problem("剪贴板里没有群码截图或群链接。")
    }
}

private struct Editor: View {
    @Environment(\.dismiss) var dismiss
    let old:GroupCode?
    let online:Bool
    let commit:(GroupCode) async throws -> Void
    @FocusState private var nameFocused: Bool
    @State private var choosingImage = false
    @State private var name:String
    @State private var target:String
    @State private var message = ""
    @State private var busy = false
    init(old:GroupCode?,seed:String,online:Bool,commit:@escaping (GroupCode) async throws -> Void) {
        self.old = old; self.online = online; self.commit = commit
        _name = State(initialValue:old?.name ?? ""); _target = State(initialValue:seed.isEmpty ? old?.target ?? "" : seed)
    }
    var body: some View {
        VStack(alignment:.leading, spacing:16) {
            Text(old == nil ? "新建群活码" : "更换群码").font(.title2.bold())
            TextField("群名称",text:$name).textFieldStyle(.roundedBorder).accessibilityLabel("群名称")
                .focused($nameFocused)
            HStack(spacing:15) {
                ZStack {
                    RoundedRectangle(cornerRadius:10).fill(target.isEmpty ? Color.secondary.opacity(0.08) : .white)
                    if !target.isEmpty {
                        CodePreview(text:target).padding(4)
                    } else { BrandMark().frame(width:64,height:64) }
                }.frame(width:90,height:90)
                VStack(alignment:.leading,spacing:9) {
                    Button("选择群码截图…") { choosingImage = true }
                    Button("从剪贴板粘贴") { load { try Importer.paste() } }
                }
            }
            if !target.isEmpty { Text(target).font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled) }
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.red) }
            Divider()
            HStack {
                Spacer(); Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(online ? "更新群码" : (old == nil ? "保存草稿" : "保存")) {
                    busy = true
                    Task { @MainActor in
                        defer { busy = false }
                        do {
                            var g = old ?? GroupCode(path:"g-" + UUID().uuidString.lowercased(),name:"",target:"")
                            g.name = name.trimmingCharacters(in:.whitespacesAndNewlines); g.target = try QR.link(target)
                            try await commit(g)
                        } catch { message = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction).disabled(target.isEmpty || name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }
        }.padding(24).frame(width:410).disabled(busy).interactiveDismissDisabled(busy)
        .defaultFocus($nameFocused, true)
        .onAppear { nameFocused = true }
        .fileImporter(isPresented:$choosingImage, allowedContentTypes:[.image]) { result in
            load { try Importer.image(result.get()) }
        }
        .onChange(of:choosingImage) { _, open in
            if !open { nameFocused = true }
        }
    }
    private func load(_ block:() throws -> String?) {
        defer { nameFocused = true }
        do { if let text = try block() { target = text; message = "" } }
        catch let error as CocoaError where error.code == .userCancelled { return }
        catch { message = error.localizedDescription }
    }
}

private struct ConnectSheet: View {
    @Environment(\.dismiss) var dismiss
    @StateObject private var publisher=Publisher()
    let connected:(Hub,[GroupCode])->Void
    @State private var address=UserDefaults.standard.string(forKey:"serviceURL") ?? ""
    @State private var password=""
    @State private var manual=false
    @State private var message=""
    @State private var task:Task<Void,Never>?
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            HStack(spacing:8) { BrandMark().frame(width:34,height:34); Text("开通固定网址").font(.title2.bold()) }
            if task == nil {
                DisclosureGroup("已有自己的服务",isExpanded:$manual) {
                    VStack(spacing:8) {TextField("服务网址",text:$address); SecureField("管理密码",text:$password)}
                        .textFieldStyle(.roundedBorder).padding(.top,6)
                }
            } else {
                HStack {ProgressView().controlSize(.small); Text(publisher.progress).font(.callout)}
            }
            if !message.isEmpty { Text(message).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
            Divider()
            HStack {
                Button("取消") {task?.cancel(); publisher.cancel(); dismiss()}.keyboardShortcut(.cancelAction)
                Spacer()
                if task == nil {
                    Button(manual ? "连接" : (publisher.managedURL != nil ? "登录 Cloudflare 并更新服务" : "用 Cloudflare 登录并开通")) {
                        message=""
                        publisher.progress=manual ? "正在连接…" : "准备授权…"
                        task=Task { @MainActor in
                            defer { task=nil }
                            do {
                                let pair:(Hub,[GroupCode])
                                if manual {
                                    let h=try Hub(address:address); try await h.login(password)
                                    let groups=try await h.groups()
                                    try AccessStore.write(password,key:h.root.absoluteString)
                                    UserDefaults.standard.set(h.root.absoluteString,forKey:"serviceURL")
                                    pair=(h,groups)
                                } else { pair=try await publisher.create() }
                                if !Task.isCancelled { connected(pair.0,pair.1) }
                            } catch { if !Task.isCancelled {message=error.localizedDescription} }
                        }
                    }.keyboardShortcut(.defaultAction).disabled(manual && (password.isEmpty || address.isEmpty))
                }
            }
        }.padding(24).frame(width:440).interactiveDismissDisabled(task != nil)
    }
}
