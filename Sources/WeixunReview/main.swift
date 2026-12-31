import AppKit
import WebKit
import AVFoundation
import UniformTypeIdentifiers
import ReviewCore

let supportedMovies = ["mp4","mov","m4v","mkv","webm","mxf","avi"]
let supportedCaptions = ["srt","vtt"]
let appTitle = "微醺审片台"
let storageQueue = DispatchQueue(label:"studio.weixun.review.io",qos:.userInitiated)
func fileTask<T>(_ block:@escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        storageQueue.async {
            continuation.resume(with:Result{ try autoreleasepool(invoking:block) })
        }
    }
}

final class DropWebView: WKWebView {
    var onDrop: (([URL])->Void)?
    func urls(_ sender:NSDraggingInfo) -> [URL] {
        let items=sender.draggingPasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL] ?? []
        return items.filter{ (supportedMovies+supportedCaptions).contains($0.pathExtension.lowercased()) }
    }
    override func draggingEntered(_ sender:NSDraggingInfo) -> NSDragOperation {
        if urls(sender).isEmpty { return super.draggingEntered(sender) }
        evaluateJavaScript("window.draggingFiles?.(true)")
        return .copy
    }
    override func draggingUpdated(_ sender:NSDraggingInfo) -> NSDragOperation {
        urls(sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }
    override func draggingExited(_ sender:NSDraggingInfo?) {
        evaluateJavaScript("window.draggingFiles?.(false)")
        super.draggingExited(sender)
    }
    override func prepareForDragOperation(_ sender:NSDraggingInfo) -> Bool {
        !urls(sender).isEmpty || super.prepareForDragOperation(sender)
    }
    override func performDragOperation(_ sender:NSDraggingInfo) -> Bool {
        evaluateJavaScript("window.draggingFiles?.(false)")
        let list=urls(sender)
        guard !list.isEmpty else {return super.performDragOperation(sender)}
        onDrop?(list)
        return true
    }
}

@MainActor final class ReviewApp: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    var window:NSWindow!
    var web:DropWebView!
    let film=Movie()
    var store:ReviewStore?
    var phoneShare:PhoneShare?
    var reference:ReviewReference?
    lazy var resumeAfterNote = isTesting ? true : (defaults.object(forKey:"resumeAfterNote") as? Bool ?? true)
    var currentID:UUID?
    lazy var library:ReviewLibrary = {
        let fm=FileManager.default
        let root=isTesting ? fm.temporaryDirectory.appendingPathComponent("review-index-"+UUID().uuidString)
               : fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("WeixunReview")
        return ReviewLibrary(root:root)
    }()
    var project=""
    var scriptReady=false, switching=false, exiting=false
    // File availability can take seconds on detached volumes. Later actions
    // supersede these checks without making the user wait for the old disk.
    private(set) var navigationRequest=UUID()
    @discardableResult func beginNavigation()->UUID {
        navigationRequest=UUID()
        return navigationRequest
    }
    var pending:[URL]=[]
    var srtURL:URL?
    var timerInFlight=false
    #if REVIEW_QA
    let reviewPasteboard = NSPasteboard.withUniqueName()
    var testExportFolder:URL?
    var beforeEntryCheck:((UUID) async -> Void)?
    #else
    var reviewPasteboard:NSPasteboard { .general }
    #endif
    let defaults=UserDefaults.standard
    enum Theme:String { case light,dark }
    enum LibraryLayout:String { case list,grid }
    var theme:Theme { Theme(rawValue:defaults.string(forKey:"reviewTheme") ?? "") ?? .light }
    var libraryLayout:LibraryLayout { LibraryLayout(rawValue:defaults.string(forKey:"libraryLayout") ?? "") ?? .list }
    var animationsEnabled:Bool { !defaults.bool(forKey:"disableMotion") }
    @objc func toggleMotion(_ item:NSMenuItem) {
        let enabled = !animationsEnabled
        defaults.set(!enabled,forKey:"disableMotion")
        item.state=enabled ? .on:.off
        web.callAsyncJavaScript("window.reviewMotion?.setEnabled(enabled)",arguments:["enabled":enabled],in:nil,in:.page,completionHandler:nil)
    }
    func applyTheme() {
        NSApp.appearance=NSAppearance(named:theme == .light ? .aqua:.darkAqua)
    }
    var recentMenu=NSMenu()
    weak var trashButton:NSButton?
    var isTesting:Bool {
        #if REVIEW_QA
        return true
        #else
        return false
        #endif
    }
    func applicationDidFinishLaunching(_ notification:Notification){
        NSApp.setActivationPolicy(.regular)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(phoneSleep(_:)),name:NSWorkspace.willSleepNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(phoneSleep(_:)),name:NSWorkspace.sessionDidResignActiveNotification,object:nil)
        DistributedNotificationCenter.default().addObserver(self,selector:#selector(phoneSleep(_:)),name:Notification.Name("com.apple.screenIsLocked"),object:nil)
        applyTheme()
        setupMenus()
        let screen=NSScreen.main?.visibleFrame ?? NSRect(x:0,y:0,width:1440,height:900)
        let w=min(1580,max(900,screen.width-54))
        let h=min(1000,max(590,screen.height-84))
        window=NSWindow(contentRect:NSRect(x:0,y:0,width:w,height:h),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
        window.title=isTesting ? appTitle+" · 静音自动测试":appTitle
        if isTesting {
            window.ignoresMouseEvents=true
            window.isRestorable=false
        }
        window.minSize=NSSize(width:880,height:568)
        window.delegate=self
        window.isReleasedWhenClosed=false
        window.center()
        // This surface shows through the transparent player around the movie.
        window.backgroundColor=NSColor(srgbRed:0.047,green:0.047,blue:0.063,alpha:1)
        window.collectionBehavior.insert(.fullScreenPrimary)
        if !isTesting {window.setFrameAutosaveName("ReviewWindow")}
        let root=window.contentView!
        root.wantsLayer=true
        film.layer.isHidden=true
        root.layer!.addSublayer(film.layer)
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(self,contentWorld:.page,name:"review")
        config.preferences.javaScriptCanOpenWindowsAutomatically=false
        web=DropWebView(frame:root.bounds,configuration:config)
        web.setValue(false,forKey:"drawsBackground")
        web.autoresizingMask=[.width,.height]
        web.navigationDelegate=self
        web.registerForDraggedTypes([.fileURL])
        web.onDrop={ [weak self] urls in self?.accept(urls) }
        root.addSubview(web)
        film.onTime={ [weak self] t,ended in self?.sendClock(t,ended) }
        film.onError={ [weak self] message in self?.notify(message) }
        film.onSwitch={ [weak self] info in
            guard let self else{return}
            self.web.callAsyncJavaScript("window.setMovieEngine(meta,rate,duration,ratio)",
                arguments:["meta":info.summary,"rate":info.fps,"duration":info.duration,"ratio":Double(info.width)/Double(info.height)],
                in:nil,in:.page,completionHandler:nil)
            self.notify("已自动切换至兼容播放")
        }
        if isTesting {window.orderBack(nil)}
        else {
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(web)
            NSApp.activate(ignoringOtherApps:true)
        }
        if pending.isEmpty {
            pending=CommandLine.arguments.dropFirst().filter{$0.hasPrefix("/")}.map{URL(fileURLWithPath:$0)}
        }
        mount()
        if !isTesting,CommandLine.arguments.contains("--show-phone-certificate") {revealPhoneCertificate()}
    }
    func mount(){
        do {
            guard let dir=Bundle.main.resourceURL else { throw Issue("应用资源目录不存在") }
            let page=try String(contentsOf:dir.appendingPathComponent("index.html"),encoding:.utf8)
            let drawing=try String(contentsOf:dir.appendingPathComponent("drawing.js"),encoding:.utf8)
            let js=try String(contentsOf:dir.appendingPathComponent("review.js"),encoding:.utf8)
            let home=try String(contentsOf:dir.appendingPathComponent("library.js"),encoding:.utf8)
            let motion=try String(contentsOf:dir.appendingPathComponent("motion.js"),encoding:.utf8)
            let style=try String(contentsOf:dir.appendingPathComponent("motion.css"),encoding:.utf8)
            // WKWebView is ephemeral. Restore the two validated settings before first paint.
            let html=page.replacingOccurrences(of:"__THEME__",with:theme.rawValue)
                         .replacingOccurrences(of:"__LAYOUT__",with:libraryLayout.rawValue)
                         .replacingOccurrences(of:"__MOTION__",with:animationsEnabled ? "on":"off")
                         .replacingOccurrences(of:"/*MOTION_STYLE*/",with:style)
                         .replacingOccurrences(of:"/*REVIEW_SCRIPT*/",with:[motion,drawing,js,home].joined(separator:"\n"))
            web.loadHTMLString(html,baseURL:nil)
        } catch { showError(error) }
    }
    func webView(_ webView:WKWebView,decidePolicyFor action:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void) {
        decisionHandler(action.request.url?.absoluteString=="about:blank" && action.targetFrame?.isMainFrame==true ? .allow:.cancel)
    }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView) {
        beginNavigation()
        stopPhone()
        _=film.pause()
        scriptReady=false
        pending=[store?.movie,srtURL].compactMap{$0}
        rememberTime()
        project="";store=nil;currentID=nil;reference=nil;film.unload()
        mount()
    }
    func application(_ application:NSApplication,open urls:[URL]){
        accept(urls)
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool {
        guard !isTesting else{return false}
        if window?.isMiniaturized==true {window.deminiaturize(nil)}
        window?.makeKeyAndOrderFront(nil)
        return true
    }
    func windowDidEnterFullScreen(_ notification:Notification){ web.evaluateJavaScript("fullScreenState(true)") }
    func windowDidExitFullScreen(_ notification:Notification){ web.evaluateJavaScript("fullScreenState(false)") }
    func windowShouldClose(_ sender:NSWindow)->Bool {
        guard !switching,!exiting else{return false}
        if store != nil { goHome() }
        else { beginNavigation(); sender.orderOut(nil) }
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool {false}
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        if switching || exiting {return .terminateCancel}
        stopPhone()
        guard scriptReady, store != nil else {return .terminateNow}
        exiting=true
        Task {
            do {
                try await flushPage()
                rememberTime()
                film.unload()
                sender.reply(toApplicationShouldTerminate:true)
            } catch {
                exiting=false
                unlock()
                let alert=NSAlert()
                alert.messageText="还有批注未能保存"
                alert.informativeText="可以返回审片台，在右上角「⋯」选择「备份全部记录」，保留批注和草稿。"
                alert.addButton(withTitle:"返回审片台")
                alert.addButton(withTitle:"放弃未保存的修改并退出")
                sender.reply(toApplicationShouldTerminate:alert.runModal() == .alertSecondButtonReturn)
            }
        }
        return .terminateLater
    }
    func js(_ expression:String,args:[String:Any]=[:]) async throws -> Any? {
        try await web.callAsyncJavaScript(expression,arguments:args,contentWorld:.page)
    }
    func sendClock(_ t:Double,_ ended:Bool) {
        guard scriptReady,!project.isEmpty,!timerInFlight || ended else {return}
        timerInFlight=true
        web.evaluateJavaScript("window.tick('\(project)',\(t),\(ended))"){[weak self] _,_ in self?.timerInFlight=false}
    }
    func notify(_ message:String){
        web.callAsyncJavaScript("window.appToast?.(msg,4000)",arguments:["msg":message],in:nil,in:.page,completionHandler:nil)
    }
    func showError(_ error:Error) {
        if isTesting { NSLog("Review QA error %@",error.localizedDescription);return }
        let alert=NSAlert()
        alert.messageText="微醺审片台"
        alert.informativeText=error.localizedDescription
        alert.beginSheetModal(for:window)
    }
    func flushPage() async throws {
        if !scriptReady {return}
        _=try await js("window.lockReview(true);return await window.finishEditing()")
    }
    func unlock(){
        web.evaluateJavaScript("""
        window.lockReview(false);
        Boolean(!document.body.matches('.saving,.blocked') && !document.querySelector('.shell').inert &&
             ['btnPlay','btnAddNote','btnSaveFolder','noteInput'].every(id=>!document.getElementById(id).disabled))
        """) { [weak self] value,_ in
            if let self, !self.isTesting {self.defaults.set(value as? Bool ?? false,forKey:"reviewControlsReady")}
        }
    }
    func rememberTime(){
        guard let url=store?.movie,!isTesting else{return}
        var history=defaults.dictionary(forKey:"positions") as? [String:Double] ?? [:]
        history[url.path]=film.time
        if history.count>80 { history=history.filter{recentPaths.contains($0.key)} }
        defaults.set(history,forKey:"positions")
    }
    var recentPaths:[String]{ defaults.stringArray(forKey:"videos") ?? [] }
    func addRecent(_ url:URL){
        guard !isTesting else{return}
        let list=([url.path]+recentPaths.filter{$0 != url.path}).prefix(16)
        defaults.set(Array(list),forKey:"videos")
        defaults.set(url.path,forKey:"lastMovie")
        refreshHistory()
    }
    func accept(_ urls:[URL]){
        guard !isTesting else{return}
        if !scriptReady { pending+=urls; return }
        guard !exiting else{return}
        if switching { pending=urls;return }
        NSApp.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
        if urls.contains(where:{$0.scheme=="weixunreview" && $0.host=="home"}) {
            goHome()
            return
        }
        if let link=urls.first(where:{$0.scheme=="weixunreview" && $0.host=="item"}),let id=UUID(uuidString:link.lastPathComponent) {
            Task{await openEntry(id)}
            return
        }
        let folders=urls.filter{$0.isFileURL && $0.pathExtension=="review"}
        if !folders.isEmpty {
            Task {
                await importRecords(folders)
                let rest=urls.filter{$0.pathExtension != "review"}
                if !rest.isEmpty {accept(rest)}
            }
            return
        }
        let movie=urls.first{$0.isFileURL && supportedMovies.contains($0.pathExtension.lowercased())}
        let captions=urls.first{$0.isFileURL && supportedCaptions.contains($0.pathExtension.lowercased())}
        if let movie,store?.movie != movie {
            Task {await switchMovie(movie,caption:captions)}
        } else if let captions {
            Task {await attach(captions)}
        } else if movie==nil {notify("请选择本地视频或 SRT、VTT 字幕")}
    }
    func readSRT(_ url:URL) throws -> String {
        let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard size<16*1024*1024 else {throw Issue("字幕文件过大")}
        let data=try Data(contentsOf:url)
        guard let s=String(data:data,encoding:.utf8) ?? String(data:data,encoding:.utf16),s.contains("-->") else {throw Issue("字幕格式无效，请使用 UTF-8 的 SRT 或 VTT")}
        return s
    }
    func attach(_ url:URL) async {
        do {
            let text=try readSRT(url)
            guard !switching else {notify("视频正在切换，请稍后挂载字幕");return}
            let session=project
            guard store != nil else {
                let valid=try await js("return window.validCaptions(text,Infinity)",args:["text":text]) as? Bool
                guard session==project,!switching else{return}
                guard valid==true else {notify("没有找到可用的字幕");return}
                srtURL=url;notify("已选择字幕，接下来请打开视频");return
            }
            let n=try await js("return window.useCaptions(text,id)",args:["text":text,"id":session]) as? Int ?? 0
            if n>0,session==project {srtURL=url; rememberCaption()}
        }catch{ showError(error) }
    }
    func rememberCaption(){
        guard !isTesting,let url=store?.movie else{return}
        if let id=currentID {
            let lib=library, sub=srtURL
            Task {
                try? await fileTask {
                    var e=try lib.item(id)
                    guard e.subtitle != sub else{return}
                    e.subtitle=sub
                    try lib.put(e)
                }
            }
        }
        var dict=defaults.dictionary(forKey:"captions") as? [String:String] ?? [:]
        dict[url.path]=srtURL?.path
        defaults.set(dict.filter{recentPaths.contains($0.key)},forKey:"captions")
    }
    func finishSwitch(){
        switching=false
        if !pending.isEmpty && !isTesting {
            let queued=pending
            pending=[]
            accept(queued)
        }
    }
    func switchMovie(_ url:URL?,caption:URL?=nil,selected:HistoryItem?=nil,
                     relinking:Bool=false,request:UUID?=nil) async {
        guard !switching,!exiting else{return}
        #if REVIEW_QA
        if let url, !url.deletingLastPathComponent().lastPathComponent.hasPrefix("review-qa-"){return}
        #endif
        let navigation=request ?? beginNavigation()
        guard navigation==navigationRequest else{return}
        stopPhone()
        switching=true
        defer{
            unlock()
            finishSwitch()
        }
        do {
            try await flushPage()
            guard navigation==navigationRequest else{return}
            rememberTime()
            guard let url else {
                film.unload()
                project="";store=nil;srtURL=nil;currentID=nil;reference=nil
                _=try await js("return window.loadProject(null)")
                if !isTesting {defaults.removeObject(forKey:"lastMovie");defaults.removeObject(forKey:"reviewCueCount")}
                await showHistory()
                return
            }
            let stamp=await Task.detached(priority:.userInitiated){FileStamp.read(url)}.value
            if relinking && stamp==nil {throw Issue("请选择本地视频文件")}
            let info=try await MovieInfo.read(url)
            guard navigation==navigationRequest else{return}
            let lib=library
            let record=try await fileTask{try lib.find(url,selected:selected,relinking:relinking)}
            if let record,!relinking,!isTesting,(record.removed || (record.stamp != nil && record.stamp != stamp)) {
                throw Issue("原路径下的视频已更换。请从首页重新关联，防止批注错位")
            }
            let newStore=ReviewStore(movie:url,fps:info.fps,linked:record)
            let session=try await fileTask{try newStore.load()}
            if let record, (!record.notes.isEmpty && !FileManager.default.fileExists(atPath:record.folder.appendingPathComponent("notes.json").path))
                || (record.hasDraft && !FileManager.default.fileExists(atPath:record.folder.appendingPathComponent(".weixun-state.json").path)) {
                throw Issue("原批注文件夹暂时不可用，请在首页查看保留的记录")
            }
            let matching=supportedCaptions.map{url.deletingPathExtension().appendingPathExtension($0)}
            let previous=record?.subtitle ?? (defaults.dictionary(forKey:"captions")?[url.path] as? String).map{URL(fileURLWithPath:$0)}
            let preferred=caption ?? (store==nil ? srtURL:nil)
            var chosen:URL?, srt="", warning="", tried=Set<URL>()
            let candidates=[preferred,previous].compactMap{$0}+matching
            for candidate in candidates where tried.insert(candidate).inserted {
                if candidate != preferred && !FileManager.default.fileExists(atPath:candidate.path){continue}
                do {
                    let text=try readSRT(candidate)
                    let valid=try await js("return window.validCaptions(text,duration)",args:["text":text,"duration":info.duration]) as? Bool
                    guard valid==true else {throw Issue("字幕中没有本片可用的时间段")}
                    chosen=candidate;srt=text
                    if !warning.isEmpty {warning="所选字幕不可用，已挂载 "+candidate.lastPathComponent}
                    break
                }catch{warning=error.localizedDescription}
            }
            let last=isTesting ? 0 : record?.time ?? (defaults.dictionary(forKey:"positions")?[url.path] as? Double ?? 0)
            let start=last < info.lastFrame-0.1 ? max(0,last):0
            var entry=record ?? HistoryItem(store:newStore)
            let checkMedia=relinking || record?.duration==0
            try entry.update(session,matching:checkMedia ? (info.duration,info.fps):nil)
            entry.video=url;entry.stamp=stamp;entry.removed=false
            entry.subtitle=srt.isEmpty ? nil:chosen
            entry.lastSeen=Date()
            entry.duration=info.duration;entry.fps=info.fps;entry.width=info.width;entry.height=info.height
            let saved=entry
            guard navigation==navigationRequest else{return}
            try await fileTask {
                guard FileStamp.read(url)==stamp else{throw Issue("视频已变化，请重新打开")}
                try lib.saveOpened(saved,replacing:record,relinking:relinking)
            }
            guard navigation==navigationRequest else{return}
            currentID=entry.id
            project=UUID().uuidString
            store=newStore
            reference=nil
            srtURL=srt.isEmpty ? nil:chosen
            film.load(info,start:start)
            let payload:[String:Any]=["id":project,"name":url.lastPathComponent,"meta":info.summary,"duration":info.duration,"fps":info.fps,
                "ratio":Double(info.width)/Double(info.height),"srt":srt,"session":session,"position":start,
                "resumeAfterNote":resumeAfterNote,"volume":film.player.volume,"muted":film.player.isMuted]
            _=try await js("return window.loadProject(payload)",args:["payload":payload])
            preparePoster(saved,compatibility:info.compatibility)
            addRecent(url);rememberCaption()
            if !isTesting {
                let subtitleCount=(try? await js("return Number(document.getElementById('ccText').textContent.match(/[0-9]+/)?.[0] || 0)")) as? Int ?? 0
                defaults.set(subtitleCount,forKey:"reviewCueCount")
            }
            if !warning.isEmpty {notify(warning)}
            window.makeFirstResponder(web)
        }catch{showError(error)}
    }
}


extension ReviewApp {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?,String?)->Void) {
        guard message.frameInfo.isMainFrame, let body=message.body as? [String:Any],
              let op=body["op"] as? String, let id=body["project"] as? String else {
            replyHandler(nil,"无效的本地操作"); return
        }
        let done: (Any)->Void = { replyHandler($0,nil) }
        let fail: (Error)->Void = { replyHandler(nil,$0.localizedDescription) }
        switch op {
        case "ready":
            scriptReady=true
            if !isTesting { defaults.set(window.windowNumber,forKey:"reviewWindow") }
            done(true)
            #if REVIEW_QA
            Task{await self.checkApp()}
            #else
            let urls=pending
            pending=[]
            if !urls.isEmpty {accept(urls)} else {Task{await showHistory()}}
            #endif
            return
        case "display":
            guard let value=body["value"] as? String else {replyHandler(nil,"缺少显示设置");return}
            switch body["key"] as? String {
            case "theme" where Theme(rawValue:value) != nil:
                defaults.set(value,forKey:"reviewTheme")
                applyTheme()
            case "layout" where LibraryLayout(rawValue:value) != nil:
                defaults.set(value,forKey:"libraryLayout")
            default:replyHandler(nil,"无效的显示设置");return
            }
            done(true)
            return
        case "open","subtitles":
            done(true)
            pick(captions:op=="subtitles")
            return
        case "library":
            handleLibrary(body,done:done,fail:fail)
            return
        case "fullscreen": window.toggleFullScreen(nil);done(true);return
        case "closeMovie":done(true);Task{await switchMovie(nil)};return
        case "pause" where store==nil:done(0);return
        default:break
        }
        guard let store, id==project else{replyHandler(nil,"视频已经切换");return}
        switch op {
        case "phoneStart","phoneUseOriginal":
            Task {
                guard id==project else{fail(Issue("视频已经切换"));return}
                let replace=op=="phoneUseOriginal"
                if replace {
                    guard phoneShare?.percent != nil else{fail(Issue("预览会话已结束"));return}
                    // Changing which file is shared always invalidates the old
                    // pairing. A phone cannot upgrade its own access.
                    stopPhone(notify:false)
                }
                do {
                    done(try await startPhone(preview:!replace && body["preview"] as? Bool==true,
                                              renew:!replace && body["renew"] as? Bool==true))
                } catch {fail(error)}
            }
        case "phoneProgress":
            guard let share=phoneShare else{fail(Issue("共享已停止"));return}
            done(share.progress ?? ["percent":100])
        case "phoneStop":stopPhone(notify:false);done(true)
        case "phoneCertificate":
            Task {
                do {done(try await phoneCertificate(renew:body["renew"] as? Bool==true))}
                catch {fail(error)}
            }
        case "bounds":
            if let x=body["x"] as? Double,let y=body["y"] as? Double,let w=body["w"] as? Double,let h=body["h"] as? Double {
                let origin=web.convert(NSPoint(x:x,y:y+h),to:window.contentView)
                let rect=NSRect(x:origin.x,y:origin.y,width:w,height:h)
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                film.display(in:rect)
                CATransaction.commit()
            }
            done(true)
        case "pause":done(film.pause())
        case "resumeAfterNote":
            guard let enabled=body["enabled"] as? Bool else {replyHandler(nil,"无效的续播设置");return}
            resumeAfterNote=enabled
            if !isTesting {defaults.set(enabled,forKey:"resumeAfterNote")}
            done(true)
        case "audio":
            guard let volume=body["volume"] as? Double, (0...1).contains(volume), let muted=body["muted"] as? Bool else {
                replyHandler(nil,"无效音量");return
            }
            film.setAudio(volume:Float(volume),muted:isTesting || muted)
            done(film.player.isMuted)
        case "play","speed":
            guard let r=body["rate"] as? Double, [0.5,1.0,1.25,1.5,2.0,2.5,3.0].contains(r) else {
                replyHandler(nil,"无效播放倍速");return
            }
            if op=="play" || film.playing {film.play(Float(r))}
            done(true)
        case "seek":
            film.seek(to:body["time"] as? Double ?? 0, preview: body["preview"] as? Bool ?? false){ t in done(t) }
        case "compareList","compareOpen","compareImage":
            handleComparison(op,body:body,store:store,done:done,fail:fail)
        case "saveDraft":
            guard let raw=body["raw"] as? String else{replyHandler(nil,"草稿数据不完整");return}
            Task {
                do { try await fileTask{try store.saveDraftOnly(raw)};done(true) }
                catch {fail(error)}
            }
        case "save":
            guard let raw=body["raw"] as? String else{replyHandler(nil,"批注数据不完整");return}
            let refresh=Set(body["refreshShots"] as? [Int] ?? [])
            let archive=library, current=currentID, compatibility=film.alternate != nil, time=film.time
            Task {
                do {
                    let (result,indexSaved)=try await fileTask {
                        let receipt=try store.save(raw,compatibility:compatibility,refreshShots:refresh)
                        // The review folder is already durable. A stale home index must
                        // not trap the editor in a retry loop on close or quit.
                        if let current {
                            do {
                                var item=try archive.item(current)
                                guard item.folder==store.folder,item.video==store.movie else{return (receipt,false)}
                                item.time=time
                                try item.update(raw,readyShots:receipt.ids)
                                try archive.put(item)
                            }catch{return (receipt,false)}
                        }
                        return (receipt,true)
                    }
                    done(["ids":result.ids,"missing":result.missing,"indexSaved":indexSaved])
                }catch{fail(error)}
            }
        case "thumbnail":
            guard let number=body["id"] as? Int else{replyHandler(nil,"无效编号");return}
            Task {
                do {done(try await readPreview{try store.thumbnail(id:number)})}catch{fail(error)}
            }
        case "reveal":
            NSWorkspace.shared.activateFileViewerSelecting([store.folder.appendingPathComponent("notes.json")])
            done(true)
        case "copy":
            guard let raw=body["raw"] as? String else {replyHandler(nil,"需要批注内容");return}
            Task{
                do{
                    let text=try await fileTask{try store.pendingText(raw:raw)}
                    guard id==project else {throw Issue("视频已经切换")}
                    reviewPasteboard.clearContents()
                    guard reviewPasteboard.setString(text,forType:.string) else {throw Issue("复制失败，请重试")}
                    done(true)
                }catch{fail(error)}
            }
        case "export","backup":
            guard let raw=body["raw"] as? String else {replyHandler(nil,"需要批注内容");return}
            let backup=op=="backup", compatibility=film.alternate != nil
            let refresh=Set(body["refreshShots"] as? [Int] ?? [])
            Task {
                guard let url=await copyDestination(backup:backup) else {done(false);return}
                guard id==project else {replyHandler(nil,"视频已经切换");return}
                do {
                    let target=try await fileTask{
                        if backup {return try store.backup(to:url,raw:raw,compatibility:compatibility,refreshShots:refresh)}
                        return try store.export(to:url,raw:raw,compatibility:compatibility,refreshShots:refresh)
                    }
                    if !isTesting {NSWorkspace.shared.activateFileViewerSelecting([target])}
                    done(true)
                }catch{fail(error)}
            }
        default: replyHandler(nil,"未知操作")
        }
    }
    private func copyDestination(backup:Bool) async -> URL? {
        #if REVIEW_QA
        return testExportFolder
        #else
        let panel=NSOpenPanel()
        panel.canChooseDirectories=true
        panel.canChooseFiles=false
        panel.canCreateDirectories=true
        panel.prompt=backup ? "备份全部记录":"导出待改意见"
        panel.message=backup ? "备份全部批注、截图和草稿，供自己恢复记录。"
                             : "只导出待改意见和对应截图。已完成的批注和草稿留在本机。"
        guard await panel.beginSheetModal(for:window) == .OK else{return nil}
        return panel.url
        #endif
    }
    func pick(captions:Bool){
        guard !isTesting else {return}
        let p=NSOpenPanel()
        p.canChooseDirectories=false
        p.allowsMultipleSelection = !captions
        p.message=captions ? "选择 SRT 或 VTT 字幕":"选择审片视频，可同时选择一份字幕"
        p.allowedContentTypes=(captions ? supportedCaptions:supportedMovies+supportedCaptions).compactMap { UTType(filenameExtension:$0) }
        p.directoryURL=store?.movie.deletingLastPathComponent()
        p.beginSheetModal(for:window){[weak self] result in if result == .OK {self?.accept(p.urls)} }
    }
    @objc func chooseMovie(){pick(captions:false)}
    @objc func chooseSRT(){pick(captions:true)}
    @objc func saveNotes(){web.evaluateJavaScript("document.getElementById('btnSaveFolder').click()")}
    @objc func revealNotes(){web.evaluateJavaScript("document.getElementById('btnReveal').click()")}
    @objc func findCaption(){web.evaluateJavaScript("window.findCaption?.()")}
    @objc func undoReview(){
        web.evaluateJavaScript("window.undoReview?.()"){handled,_ in
            if handled as? Bool != true {NSApp.sendAction(NSSelectorFromString("undo:"),to:nil,from:nil)}
        }
    }
    @objc func showKeys(){web.evaluateJavaScript("document.getElementById('btnKeys').click()")}
    @objc func recentClick(_ sender:NSMenuItem){
        if let url=sender.representedObject as? URL {accept([url])}
    }
    func refreshHistory(){
        recentMenu.removeAllItems()
        for path in recentPaths {
            let url=URL(fileURLWithPath:path)
            let item=recentMenu.addItem(withTitle:url.lastPathComponent,action:#selector(recentClick(_:)),keyEquivalent:"")
            item.target=self
            item.representedObject=url
            item.toolTip=path
        }
    }
    func setupMenus(){
        let menu=NSMenu()
        func group(_ title:String)->NSMenu {
            let sub=NSMenu(title:title)
            menu.addItem(withTitle:title,action:nil,keyEquivalent:"").submenu=sub
            return sub
        }
        let a=group(appTitle)
        a.addItem(withTitle:"关于"+appTitle,action:#selector(NSApp.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        a.addItem(.separator())
        a.addItem(withTitle:"隐藏"+appTitle,action:#selector(NSApp.hide(_:)),keyEquivalent:"h")
        a.addItem(withTitle:"退出"+appTitle,action:#selector(NSApp.terminate(_:)),keyEquivalent:"q")
        let f=group("文件")
        f.addItem(withTitle:"返回审片首页",action:#selector(goHome),keyEquivalent:"1").target=self
        f.addItem(withTitle:"导入审片记录…",action:#selector(pickRecords),keyEquivalent:"i").target=self
        f.addItem(withTitle:"打开视频…",action:#selector(chooseMovie),keyEquivalent:"o").target=self
        f.addItem(withTitle:"挂载字幕…",action:#selector(chooseSRT),keyEquivalent:"O").target=self
        f.addItem(withTitle:"在访达显示手机审片证书",action:#selector(revealPhoneCertificate),keyEquivalent:"").target=self
        f.addItem(withTitle:"最近审片",action:nil,keyEquivalent:"").submenu=recentMenu
        refreshHistory()
        f.addItem(withTitle:"保存审片记录",action:#selector(saveNotes),keyEquivalent:"s").target=self
        let reveal=f.addItem(withTitle:"在访达中显示审片文件夹",action:#selector(revealNotes),keyEquivalent:"r")
        reveal.target=self
        reveal.keyEquivalentModifierMask=[.command,.shift]
        f.addItem(.separator())
        f.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        let e=group("编辑")
        e.addItem(withTitle:"撤销",action:#selector(undoReview),keyEquivalent:"z").target=self
        for (name,action,key) in [("重做","redo:","Z"),("剪切","cut:","x"),("复制","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")] {
            e.addItem(withTitle:name,action:NSSelectorFromString(action),keyEquivalent:key)
        }
        e.addItem(withTitle:"字幕稿检索",action:#selector(findCaption),keyEquivalent:"f").target=self
        let v=group("窗口")
        let effects=v.addItem(withTitle:"界面动效",action:#selector(toggleMotion(_:)),keyEquivalent:"")
        effects.target=self
        effects.state=animationsEnabled ? .on:.off
        v.addItem(.separator())
        v.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        v.addItem(withTitle:"切换全屏",action:#selector(NSWindow.toggleFullScreen(_:)),keyEquivalent:"f").keyEquivalentModifierMask=[.control,.command]
        v.addItem(withTitle:"快捷键",action:#selector(showKeys),keyEquivalent:"?").target=self
        NSApp.mainMenu=menu
        NSApp.windowsMenu=v
    }
}

MainActor.assumeIsolated {
    let app=NSApplication.shared
    let delegate=ReviewApp()
    app.delegate=delegate
    withExtendedLifetime(delegate) { app.run() }
}
