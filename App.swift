import SwiftUI
import UniformTypeIdentifiers

private struct BrandMark: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        if let image = BrandIcon.image(dark: scheme == .dark) {
            Image(nsImage: image).resizable().scaledToFit().accessibilityHidden(true)
        }
    }
}

private struct CodePreview: View {
    let text: String
    @Environment(\.liveLanguage) private var tr
    @State private var rendered: (String, CGImage)?
    var body: some View {
        Group {
            if let image = QR.cachedPreview(text) ?? (rendered?.0 == text ? rendered?.1 : nil) {
                Image(decorative: image, scale: 1).resizable().interpolation(.none).scaledToFit()
            } else {
                Color.white
            }
        }
        .accessibilityElement().accessibilityLabel(tr("二维码预览"))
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
private struct DetailID: Hashable { let domestic: Bool; let choice: Choice?; let selecting: Bool }
private enum Panel: Identifiable {
    case edit(GroupCode?, Bool, String), connect, account, domestic(GroupCode,URL,URL)
    var id: String {
        switch self { case let .edit(g,_,_): return g?.path ?? "new"; case .account: return "account"; case .connect: return "connect"; case .domestic: return "domestic" }
    }
}

@main struct LiveQRApp: App {
    @State private var dockIcon = DockIconController()
    @AppStorage(DockIconController.key) private var followsApp = false
    @StateObject private var library = Library()
    @AppStorage(LiveLanguage.key) private var language = LiveLanguage.chinese
    @AppStorage(LiveAppearance.key) private var appearance = LiveAppearance.system
    var body: some Scene {
        Window(language("活码台"), id:"library") {
            LibraryView(appearance: $appearance, language: $language)
                .environmentObject(library)
                .environment(\.liveLanguage, language)
                .environment(\.locale, language.locale)
                .onChange(of: appearance, initial: true) { _, value in value.apply() }
                .onChange(of: followsApp, initial: true) { _, value in
                    dockIcon.followApp(value)
                }
        }
            .defaultSize(width:880,height:560)
            .commands { CommandGroup(replacing:.newItem) {
                Button(language("新建固定二维码")) { NotificationCenter.default.post(name:.init("newGroupCode"),object:nil) }
                    .keyboardShortcut("n")
            } }
    }
}

private struct LibraryView: View {
    @Binding var appearance: LiveAppearance
    @Binding var language: LiveLanguage
    @Environment(\.liveLanguage) private var tr
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject var lib: Library
    @StateObject private var cn = DomesticLibrary()
    @StateObject private var account = CaoLiaoAccount()
    @State private var posterInbox = PosterInbox()
    @AppStorage("publishRegion") private var savedRegion = "国内"
    private var region: String { language.provider(saved: savedRegion) }
    private var watchPosters: Bool { region == "国内" && cn.items.contains { $0.poster == nil } }
    @State private var selection: Choice?
    private var overseasDrafts:[GroupCode] {
        let published = Set(lib.online.map(\.path))
        var result = lib.drafts.filter { !published.contains($0.path) }
        guard language.offersCaoLiao else { return result }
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
    private struct Deletion: Equatable {
        let choice: Choice
        let domestic: Bool
        let group: GroupCode
        let poster: String?
        let service: URL?
    }
    @State private var deletion: [Deletion] = []
    @State private var confirmDeletion = false
    private var availableChoices:[Choice] {
        if region == "国内" { return domesticGroups.map { Choice(path:$0.path,online:false) } }
        return lib.online.map { Choice(path:$0.path,online:true) } + overseasDrafts.map { Choice(path:$0.path,online:false) }
    }
    private func deletionItem(_ key:Choice) -> Deletion? {
        let domestic = region == "国内"
        let groups = domestic ? domesticGroups : (key.online ? lib.online : overseasDrafts)
        guard let group = groups.first(where: { $0.path == key.path }) else { return nil }
        return Deletion(choice:key, domestic:domestic, group:group,
                        poster:domestic ? cn.record(key.path)?.poster : nil,
                        service:key.online ? lib.hub?.root : nil)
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
            savedRegion = destination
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
                    if !live.isEmpty { Section(tr("已发布")) { rows(live,online:false) } }
                    Section(tr("本机草稿")) { rows(groups.filter { !published.contains($0.path) },online:false) }
                } else {
                    if !lib.online.isEmpty { Section(tr("已发布")) { rows(lib.online,online:true) } }
                    Section(tr("本机草稿")) {
                        rows(overseasDrafts,online:false)
                    }
                }
            }
            .safeAreaInset(edge:.top) {
                if language.offersCaoLiao { ProviderPicker(selection: regionPicker) }
            }
            .navigationTitle(tr("固定二维码"))
            .safeAreaInset(edge:.bottom) {
                let domestic = region == "国内"
                Button {
                    if domestic { panel = .account } else { pendingPublish = nil; panel = .connect }
                } label: {
                    HStack {
                        Image(systemName: domestic && account.connected ? "person.crop.circle.badge.checkmark" : (domestic ? "person.crop.circle" : "icloud"))
                        VStack(alignment:.leading, spacing:2) {
                            Text(tr(domestic ? "草料账号" : "Cloudflare 连接")).lineLimit(1)
                            if domestic { Text(tr(account.statusLabel)).font(.caption) }
                        }
                        Spacer()
                        Image(systemName:"chevron.right").font(.caption2)
                    }.padding(12).contentShape(Rectangle())
                }.buttonStyle(MotionStyle()).foregroundStyle(.secondary)
            }.navigationSplitViewColumnWidth(min:196,ideal:218,max:260)
        } detail: {
            Group {
                if let g = current, let s = detailChoice {
                    ScrollView(.vertical) {
                        if region == "国内" { domesticDetail(g) } else { detail(g, online:s.online).id(s) }
                    }.scrollBounceBehavior(.basedOnSize).defaultScrollAnchor(.center)
                } else if selecting {
                    Text(checked.isEmpty ? tr("选择二维码") : tr.format("已选 %ld 项", checked.count))
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing:16) {
                        BrandMark().frame(width:104,height:104).shadow(color:.black.opacity(0.08), radius:9,y:4)
                        Text(tr("添加二维码")).font(.title2.weight(.semibold))
                        Button { importingNewImage = true } label: {
                            Label(tr("选择二维码截图"), systemImage:"photo")
                        }.buttonStyle(LiveAction(primary:true, large:true)).padding(.top,4)
                    }.padding(36).frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }
            .id(DetailID(domestic: region == "国内", choice: detailChoice, selecting: selecting && detailChoice == nil))
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.978)))
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .animation(reduceMotion ? nil : .spring(duration: 0.27, bounce: 0.09), value: region)
            .animation(reduceMotion ? nil : .spring(duration: 0.27, bounce: 0.09), value: detailChoice)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selecting)
            .overlay { if hover { RoundedRectangle(cornerRadius:14).strokeBorder(Color.primary,style:StrokeStyle(lineWidth:3,dash:[7])).padding(10).allowsHitTesting(false) } }
            .onDrop(of:[UTType.fileURL, .image], isTargeted:$hover) { providers in
                guard !busy, panel == nil, !confirmDeletion, let p = providers.first else { return false }
                importDrop(p); return true
            }
            .toolbar {
                DisplayControls(appearance: $appearance, language: $language)
                Button(tr(selecting ? "完成" : "选择")) { checked.removeAll(); selecting.toggle() }
                    .accessibilityIdentifier("toggleSelection")
                if selecting {
                    Button(role:.destructive) {
                        deletion = availableChoices.filter { checked.contains($0) }.compactMap(deletionItem)
                        confirmDeletion = !deletion.isEmpty
                    } label: {
                        Image(systemName:"trash").frame(width:22,height:22).liveHover(strength:0.12)
                    }
                    .buttonBorderShape(.circle)
                    .help(tr("删除")).accessibilityLabel(tr("删除")).accessibilityIdentifier("deleteCodes")
                    .disabled(checked.isEmpty)
                } else {
                    Button { panel = .edit(nil,false,"") } label: {
                        Image(systemName:"plus").frame(width:22,height:22).liveHover(strength:0.1)
                    }.help(tr("新建固定二维码（⌘N）")).accessibilityLabel(tr("新建固定二维码")).accessibilityIdentifier("newCode")
                }
            }
        }
    }
    private var presented: some View {
        navigation.frame(minWidth:720,minHeight:486)
        .disabled(busy).overlay { if busy { ProgressView().padding(16).background(.regularMaterial,in:RoundedRectangle(cornerRadius:12)) } }
        .fileImporter(isPresented:$importingNewImage, allowedContentTypes:[.image]) { result in
            do { start(try Importer.image(result.get())) }
            catch let error as CocoaError where error.code == .userCancelled { return }
            catch { lib.problem = error.localizedDescription }
        }
        .sheet(item:$panel,content:sheetContent)
        .alert(tr("活码台"), isPresented:Binding(get:{lib.problem != nil},set:{if !$0 { lib.problem = nil }})) { Button(tr("好"), role:.cancel) {} } message:{ Text(tr(lib.problem ?? "")) }
        .alert(deletion.count == 1 ? tr.format("删除「%@」？", deletion.first.map { $0.group.name.isEmpty ? $0.group.path : $0.group.name } ?? "") : tr.format("删除选中的 %ld 个二维码？", deletion.count),
               isPresented:$confirmDeletion) {
            Button(tr("取消"),role:.cancel) {}
            Button(tr("删除"),role:.destructive) { remove(deletion) }
        } message: {
            let published = deletion.contains { $0.poster != nil || $0.choice.online }
            let names=deletion.count>1 ? deletion.map { $0.group.name.isEmpty ? $0.group.path : $0.group.name }.joined(separator:[.chinese,.japanese].contains(tr) ? "、" : ", ")+"\n" : ""
            Text(names + tr(published ? "删除后，已分享的固定二维码将失效。" : "所选草稿将从这台 Mac 删除。"))
        }
    }
    var body:some View {
        presented.onOpenURL { url in
            guard url.isFileURL, panel == nil, !busy, !confirmDeletion else { return }
            do {
                let data=try Data(contentsOf:url)
                if language.offersCaoLiao, let code=try? PosterCapture.publicCode(data) {
                    busy=true
                    Task {
                        defer { busy=false }
                        do {
                            let target=try await PosterCapture.publishedTarget(code)
                            let matches=cn.items.filter{$0.group.target==target}
                            guard matches.count==1,let group=matches.first?.group else {throw Problem("请选中对应的草稿，再点「导入固定二维码」。")}
                            try cn.save(group,poster:code)
                            checked.removeAll(); selecting=false; savedRegion="国内";selection=Choice(path:group.path,online:false)
                        } catch {lib.problem=error.localizedDescription}
                    }
                } else {start(try QR.read(data))}
            }
            catch { lib.problem = error.localizedDescription }
        }
        .onReceive(NotificationCenter.default.publisher(for:.init("newGroupCode"))) { _ in
            if panel == nil && !busy && !confirmDeletion && !importingNewImage { panel = .edit(nil,false,"") }
        }
        .task(id:watchPosters) {
            guard watchPosters else { return }
            while !Task.isCancelled {
                await posterInbox.scan(cn)
                try? await Task.sleep(for:.seconds(5))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            if region == "国内", panel == nil { Task { await account.refresh(ifStale:true) } }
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
        .onAppear { restoreChoice(); if language.offersCaoLiao, let issue=cn.issue {lib.problem=issue} }
        .onChange(of:language) { old, new in
            guard old.offersCaoLiao != new.offersCaoLiao else { return }
            let previous = old.provider(saved: savedRegion)
            regionSelection[previous] = selection
            selection = regionSelection[region] ?? selection
            selecting = false
            checked.removeAll()
            pendingPublish = nil
            notice = ""
            if !new.offersCaoLiao { account.cancelRefresh() }
            else if let issue = cn.issue { lib.problem = issue }
            restoreChoice()
        }
        .task(id:region) {
            guard region == "国外",lib.hub == nil, let url = UserDefaults.standard.string(forKey:"serviceURL"),
                  let secret = try? await Task.detached(operation:{try AccessStore.read(url)}).value, let h = try? Hub(address:url) else { return }
            do {
                try await h.login(secret)
                let groups = try await h.groups()
                guard !Task.isCancelled, region == "国外", lib.hub == nil else { return }
                lib.hub = h; lib.online = groups
                restoreChoice()
            } catch { if !Task.isCancelled && region == "国外" { notice = "暂时无法连接 Cloudflare 服务" } }
        }
        .onChange(of:selection) { _,_ in notice = "" }
    }
    @ViewBuilder private func sheetContent(_ p:Panel)->some View {
            switch p {
            case .account:
                let selected = current
                let published = selected.flatMap { cn.record($0.path)?.poster } != nil
                CaoLiaoAccountSheet(account: account, groupName: selected?.name,
                                    actionTitle: tr(selected == nil ? "新建固定二维码" : (published ? "编辑页面二维码…" : "发布二维码…"))) {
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
                checked.removeAll(); selecting=false; restoreChoice()
                panel = nil
                if let draft = pendingPublish {
                    pendingPublish=nil
                    if entries.contains(where: { $0.path == draft.path }) {
                        selection=Choice(path:draft.path,online:true)
                        notice="此二维码已发布"
                    } else { publish(draft) }
                }
            }
            case let .edit(old, online, seed):
                Editor(old:old, seed:seed, online:online || (region == "国内" && old.flatMap { cn.record($0.path)?.poster } != nil)) { entry in
                    if region == "国内" {
                        if let old, entry.target != old.target, let poster = cn.record(old.path)?.poster {
                            if let key = try? CaoLiao.posterIdentity(entry.target), key == (try CaoLiao.posterIdentity(poster)) {
                                throw Problem("请选择要显示在页面上的二维码截图，不能使用固定二维码本身。")
                            }
                            panel = try domesticPanel(entry, CaoLiao.manage)
                            return
                        }
                        try cn.save(entry)
                    } else if online {
                        guard let hub = lib.hub else { throw Problem("请先连接发布服务。") }
                        let saved = try await hub.save(entry,update:true,previous:old)
                        lib.online = lib.online.map { $0.path == saved.path ? saved : $0 }
                        verify(entry, path:entry.path, hub:hub)
                    } else { try lib.saveDraft(entry) }
                    selection = Choice(path:entry.path,online:online); checked.removeAll(); selecting=false; panel = nil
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
    private func remove(_ choices:[Deletion]) {
        guard !busy, !choices.isEmpty else { return }
        busy = true
        Task { @MainActor in
            defer { busy=false; restoreChoice() }
            do {
                for item in choices {
                    let choice = item.choice
                    guard deletionItem(choice) == item else {
                        throw Problem("所选二维码已改变，请重新确认删除。")
                    }
                    if item.domestic {
                        if let poster=item.poster {
                            try cn.checkOwnership(poster, for:choice.path)
                            try await DomesticRemoval.delete(poster:poster, name:item.group.name)
                            guard deletionItem(choice) == item else {throw Problem("所选二维码已改变。")}
                            UserDefaults.standard.removeObject(forKey:"editor:"+poster)
                        }
                        try cn.remove(choice.path)
                        domesticExcluded = try JSONEncoder().encode(excluded(domesticExcluded).union([choice.path]))
                    } else {
                        if choice.online {
                            guard let hub=lib.hub else { throw Problem("请先连接 Cloudflare 服务。") }
                            try await hub.delete(item.group)
                            lib.online = try await hub.groups()
                            guard !lib.online.contains(where:{$0.path==choice.path}) else { throw Problem("固定二维码仍可使用，请重新核对。") }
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
            try cn.checkOwnership(poster, for:group.path)
            busy=true
            Task {
                defer { busy=false }
                do {
                    guard try await PosterCapture.publishedTarget(poster) == group.target else {
                        throw Problem("页面上的二维码与所选草稿的链接不一致。")
                    }
                    guard domesticGroups.first(where: { $0.path == group.path }) == group else {
                        throw Problem("二维码记录已变化，请重新导入。")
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
        if url == CaoLiao.create {
            guard cn.record(g.path)?.poster == nil else { throw Problem("此二维码已发布，请打开原固定链接。") }
            try cn.save(g)
        } else {
            guard let poster = cn.record(g.path)?.poster else { throw Problem("找不到原固定二维码。") }
            try cn.checkOwnership(poster, for:g.path)
        }
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("LiveQR-Uploads").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let name=g.name.components(separatedBy: CharacterSet(charactersIn:"/:").union(.controlCharacters)).joined(separator:"-")
        let file=dir.appendingPathComponent(String(name.prefix(80)) + tr("-二维码.png"))
        do { try QR.png(g.target).write(to:file,options:.atomic) }
        catch {
            try? FileManager.default.removeItem(at:dir)
            throw error
        }
        return .domestic(g,url,file)
    }
    private func domesticDetail(_ g:GroupCode)->some View {
        let poster=cn.record(g.path)?.poster.flatMap(URL.init(string:))
        return VStack(spacing:15) {
            detailHeader(g, url:poster)
            LiveActions {
                if let poster {
                    publishedActions(poster, name:g.name+tr("-草料"))
                } else {
                    Button(tr("发布二维码…")){openDomestic(g,CaoLiao.create)}.buttonStyle(LiveAction(primary:true))
                    Button(tr("导入固定二维码…")){importDomesticPoster(g)}
                }
                Button(tr(poster == nil ? "编辑草稿…" : "编辑页面二维码…")){panel = .edit(g,false,"")}
            }
            if let poster {
                verification(g, url:poster) {
                    runCheck(g, url:poster) {
                        guard let target = try await PosterCapture.publishedTarget(poster.absoluteString) else {
                            throw Problem("无法识别草料页面上的二维码。")
                        }
                        guard target == g.target else {
                            throw Problem("页面上的二维码与本机保存的链接不一致。")
                        }
                    }
                }
            }
            Text(tr(notice)).font(.caption).foregroundStyle(.secondary)
                .lineLimit(2).frame(minHeight:15).contentTransition(.opacity)
                .animation(reduceMotion ? nil : .easeOut(duration:0.18), value:notice)
        }.padding(20).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    @ViewBuilder private func detailHeader(_ group:GroupCode, url:URL?) -> some View {
        CodePreview(text:url?.absoluteString ?? group.target)
            .frame(width:172,height:172).padding(12)
            .background(.white,in:RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).stroke(.secondary.opacity(0.15)))
        Text(group.name.isEmpty ? group.path : group.name).font(.title2.weight(.semibold)).lineLimit(2).multilineTextAlignment(.center).truncationMode(.middle)
        if let url {
            Text(url.absoluteString).font(.callout.monospaced()).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
    }
    @ViewBuilder private func publishedActions(_ url:URL, name:String) -> some View {
        Button(tr("保存固定二维码…")) { export(url, name:name) }.buttonStyle(LiveAction(primary:true))
        Button(tr("复制固定链接")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString,forType:.string)
            notice = "固定链接已复制"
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
                    Label {
                        Text(g.name.isEmpty ? g.path : g.name).lineLimit(1)
                    } icon: {
                        Image(systemName:"qrcode").foregroundStyle(.secondary)
                    }
                }
            }.tag(key)
        }
    }
    private func detail(_ g:GroupCode, online:Bool) -> some View {
        let url = online ? lib.hub?.root.appendingPathComponent(g.path) : nil
        return VStack(spacing:15) {
            detailHeader(g, url:url)
            if let url {
                if !g.enabled || !g.expiry.isEmpty { Text(!g.enabled ? tr("此二维码已停用") : tr.format("有效期至 %@", g.expiry)).font(.caption).foregroundStyle(.orange) }
                LiveActions {
                    publishedActions(url, name:g.name)
                    Button(tr("编辑页面二维码…")) { panel = .edit(g,true,"") }
                }
                if let hub = lib.hub {
                    verification(g, url:url) { verify(g, path:g.path, hub:hub) }
                }
            } else {
                LiveActions {
                    Button(tr(lib.hub == nil ? "开通并发布…" : "发布二维码")) {
                        if lib.hub == nil { pendingPublish=g; panel = .connect } else { publish(g) }
                    }.buttonStyle(LiveAction(primary:true))
                    Button(tr("编辑草稿…")) { panel = .edit(g,false,"") }
                }
            }
            Text(tr(notice)).font(.caption).foregroundStyle(.secondary)
                .lineLimit(2).frame(minHeight:15).contentTransition(.opacity)
                .animation(reduceMotion ? nil : .easeOut(duration:0.18), value:notice)
        }.padding(20).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    @ViewBuilder private func verification(_ group: GroupCode, url: URL, action: @escaping () -> Void) -> some View {
        if let check = checks[url], check.target == group.target {
            switch check.status {
            case .checking:
                HStack { ProgressView().controlSize(.small); Text(tr("正在核对…")) }
            case .verified:
                HStack {
                    Label(tr("已核对"), systemImage:"checkmark.circle")
                    Button(tr("再次核对"), action:action).buttonStyle(MotionStyle())
                }
            case .failed(let reason):
                VStack {
                    Text(tr(reason)).font(.caption).lineLimit(3).multilineTextAlignment(.center).textSelection(.enabled).help(tr(reason))
                    Button(tr("重新核对"), action:action).buttonStyle(MotionStyle())
                }
            }
        } else {
            Button(action:action) {
                Label(tr("核对页面二维码"), systemImage:"checkmark.shield").foregroundStyle(.secondary)
            }.buttonStyle(MotionStyle())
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
                if lib.drafts.contains(where: { $0.path == g.path }) { try lib.store(lib.drafts.filter { $0.path != g.path }) }
            } catch { lib.problem = error.localizedDescription }
        }
    }
    private func export(_ url:URL,name:String) {
        let p = NSSavePanel(); p.allowedContentTypes = [.png]
        let safeName = name.components(separatedBy: CharacterSet(charactersIn:"/:").union(.controlCharacters)).joined(separator:"-")
        p.nameFieldStringValue = (safeName.isEmpty ? tr("二维码") : String(safeName.prefix(60))) + tr("-固定二维码.png")
        p.directoryURL = FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask).first
        guard p.runModal() == .OK, let dest = p.url else { return }
        do { try QR.png(url.absoluteString).write(to:dest, options:.atomic); notice = "固定二维码已保存" } catch { lib.problem = error.localizedDescription }
    }
    private func start(_ text:String) {
        guard panel == nil, !busy, !confirmDeletion else { return }
        panel = .edit(nil,false,text)
    }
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
        let p = NSOpenPanel(); p.allowedContentTypes = [.image]; p.title = LiveLanguage.current("选择固定二维码截图"); p.prompt = LiveLanguage.current("读取二维码")
        guard p.runModal() == .OK, let url = p.url else { return nil }
        return try QR.read(Data(contentsOf:url))
    }
    @MainActor static func paste() throws -> String {
        let pb = NSPasteboard.general
        if let img = NSImage(pasteboard:pb), let data = img.tiffRepresentation { return try QR.read(data) }
        if let items = pb.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL], let u = items.first { return try QR.read(Data(contentsOf:u)) }
        if let text = pb.string(forType:.string) { return try QR.link(text) }
        throw Problem("请先复制二维码截图或网页链接。")
    }
}

private struct Editor: View {
    @Environment(\.liveLanguage) private var tr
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
            Text(tr(old == nil ? "新建固定二维码" : (online ? "编辑页面二维码" : "编辑草稿"))).font(.title2.bold())
            TextField(tr("二维码名称"),text:$name).textFieldStyle(.roundedBorder).accessibilityLabel(tr("二维码名称"))
                .focused($nameFocused)
            HStack(spacing:15) {
                ZStack {
                    RoundedRectangle(cornerRadius:10).fill(target.isEmpty ? Color.secondary.opacity(0.08) : .white)
                    if !target.isEmpty {
                        CodePreview(text:target).padding(4)
                    } else { BrandMark().frame(width:64,height:64) }
                }.frame(width:90,height:90)
                VStack(alignment:.leading,spacing:9) {
                    Button(tr("选择二维码截图")) { choosingImage = true }.buttonStyle(LiveAction(expanded:true))
                    Button(tr("粘贴截图或链接")) { load { try Importer.paste() } }.buttonStyle(LiveAction(expanded:true))
                }
            }
            if !target.isEmpty {
                VStack(alignment:.leading, spacing:4) {
                    Text(tr("二维码指向的网页")).font(.caption.weight(.medium))
                    Text(target).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled).help(target)
                }
            }
            if !message.isEmpty { Text(tr(message)).font(.callout).foregroundStyle(.red) }
            Divider()
            HStack {
                Spacer(); Button(tr("取消")) { dismiss() }.buttonStyle(LiveAction()).keyboardShortcut(.cancelAction)
                Button(tr(online && old?.target != target ? "更新页面二维码" : (old == nil ? "保存草稿" : "保存"))) {
                    busy = true
                    Task { @MainActor in
                        defer { busy = false }
                        do {
                            var g = old ?? GroupCode(path:"g-" + UUID().uuidString.lowercased(),name:"",target:"")
                            g.name = name.trimmingCharacters(in:.whitespacesAndNewlines); g.target = try QR.link(target)
                            try await commit(g)
                        } catch { message = error.localizedDescription }
                    }
                }.buttonStyle(LiveAction(primary:true)).keyboardShortcut(.defaultAction).disabled(target.isEmpty || name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || (old?.target == target && old?.name == name.trimmingCharacters(in:.whitespacesAndNewlines)))
            }
        }.padding(24).frame(width:470).disabled(busy).interactiveDismissDisabled(busy)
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
        catch { target = ""; message = error.localizedDescription }
    }
}

private struct ConnectSheet: View {
    @Environment(\.liveLanguage) private var tr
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
            HStack(spacing:8) { BrandMark().frame(width:34,height:34); Text(tr("连接 Cloudflare 服务")).font(.title2.bold()) }
            if task == nil {
                DisclosureGroup(tr("已有自己的服务"),isExpanded:$manual) {
                    VStack(spacing:8) {TextField(tr("服务网址"),text:$address); SecureField(tr("管理密码"),text:$password)}
                        .textFieldStyle(.roundedBorder).padding(.top,6)
                }
            } else {
                HStack {ProgressView().controlSize(.small); Text(tr(publisher.progress)).font(.callout)}
            }
            if !message.isEmpty { Text(tr(message)).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
            Divider()
            HStack {
                Button(tr("取消")) {task?.cancel(); publisher.cancel(); dismiss()}.buttonStyle(LiveAction()).keyboardShortcut(.cancelAction)
                Spacer()
                if task == nil {
                    Button(tr(manual ? "连接" : (publisher.managedURL != nil ? "登录 Cloudflare 并更新服务" : "用 Cloudflare 登录并开通"))) {
                        message=""
                        publisher.progress=manual ? "正在连接…" : "准备授权…"
                        task=Task { @MainActor in
                            defer { task=nil }
                            do {
                                let pair:(Hub,[GroupCode])
                                if manual {
                                    let h=try Hub(address:address); try await h.login(password)
                                    let groups=try await h.groups()
                                    try Task.checkCancellation()
                                    try AccessStore.write(password,key:h.root.absoluteString)
                                    UserDefaults.standard.set(h.root.absoluteString,forKey:"serviceURL")
                                    pair=(h,groups)
                                } else { pair=try await publisher.create() }
                                if !Task.isCancelled { connected(pair.0,pair.1) }
                            } catch { if !Task.isCancelled {message=error.localizedDescription} }
                        }
                    }.buttonStyle(LiveAction(primary:true)).keyboardShortcut(.defaultAction).disabled(manual && (password.isEmpty || address.isEmpty))
                }
            }
        }.padding(24).frame(width:500).interactiveDismissDisabled(task != nil)
    }
}
