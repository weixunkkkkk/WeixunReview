import AppKit
import ReviewCore

// Slow or detached media must never block the save queue or the first home render.
private let previews:OperationQueue = {
    let q=OperationQueue()
    q.qualityOfService = .utility
    q.maxConcurrentOperationCount=2
    return q
}()
func readPreview<T>(_ f:@escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { c in
        previews.addOperation{c.resume(with:Result{try autoreleasepool(invoking:f)})}
    }
}
extension ReviewApp {
    // Only accept IDs in the local index or a folder returned by NSOpenPanel.
    // No import, history writes or media switches are needed for comparison.
    func handleComparison(_ op:String,body:[String:Any],store:ReviewStore,
                          done:@escaping(Any)->Void,fail:@escaping(Error)->Void) {
        let lib=library, current=currentID
        Task {
            do {
                switch op {
                case "compareList":
                    let rows=try await fileTask {
                        try lib.items().filter{$0.id != current && !$0.notes.isEmpty}.map{$0.payload()}
                    }
                    done(rows)
                case "compareOpen":
                    let folder:URL
                    if let raw=body["id"] as? String,let id=UUID(uuidString:raw),id != current {
                        folder=try await fileTask{try lib.item(id).folder}
                    } else if body["pick"] as? Bool == true, !isTesting {
                        let panel=NSOpenPanel()
                        panel.canChooseFiles=false
                        panel.canChooseDirectories=true
                        panel.message="选择旧版 .review 文件夹，只读取已提交的批注和截图"
                        panel.prompt="对照核片"
                        guard await panel.beginSheetModal(for:window) == .OK,let url=panel.url else {done(false);return}
                        folder=url
                    } else {throw Issue("请选择旧版审片记录")}
                    let (source,text)=try await readPreview {
                        let source=try store.reference(at:folder)
                        return (source,String(decoding:try JSONEncoder().encode(source.notes),as:UTF8.self))
                    }
                    guard self.store === store else {throw Issue("视频已经切换")}
                    reference=source
                    done(["key":source.key,"name":source.name,"notes":text])
                default:
                    guard let source=reference,source.key==body["key"] as? String,let id=body["id"] as? Int else {
                        throw Issue("旧版记录已经切换")
                    }
                    done(try await readPreview{try source.preview(id:id)})
                }
            } catch {fail(error)}
        }
    }

    func preparePoster(_ item:HistoryItem, compatibility:Bool=false) {
        let lib=library, root=lib.root
        Task { [weak self] in
            try? await readPreview { try ReviewLibrary.preparePoster(item,root:root,compatibility:compatibility) }
            // A record can be removed while its first frame is being decoded.
            try? await fileTask { try lib.discardPosterIfRemoved(item.id) }
            if let self, self.store==nil {
                self.web.callAsyncJavaScript("window.updateCover(id)",arguments:["id":item.id.uuidString],in:nil,in:.page,completionHandler:nil)
            }
        }
    }
    @objc func goHome() { Task{await switchMovie(nil)} }
    func showHistory() async {
        let lib=library
        do {
            let rows=try await fileTask{
                try lib.refreshForHome()
                return try lib.items().map{$0.payload()}
            }
            guard store==nil else{return}
            _=try await js("window.showLibrary(rows)",args:["rows":rows])
        } catch {showError(error)}
    }
    @objc func pickRecords() {
        guard !isTesting else{return}
        let panel=NSOpenPanel()
        panel.allowsMultipleSelection=true
        panel.canChooseFiles=false;panel.canChooseDirectories=true
        panel.message="选择一个或多个 .review 文件夹，原视频与批注留在原处"
        panel.prompt="关联审片记录"
        panel.beginSheetModal(for:window){[weak self] response in
            guard response == .OK,let self else{return}
            Task{await self.importRecords(panel.urls)}
        }
    }
    func importRecords(_ urls:[URL]) async {
        let lib=library
        guard !switching,!exiting else{return}
        beginNavigation()
        if store != nil {await switchMovie(nil)}
        guard store==nil else{return}
        var count=0
        for url in urls {
            do {
                let item=try await fileTask{try lib.importFolder(url)}
                preparePoster(item)
                count+=1
            }catch{showError(error);break}
        }
        await showHistory()
        if count>0 {notify("已关联 \(count) 份审片记录，没有复制视频")}
    }
    func openEntry(_ id:UUID,notesOnly:Bool=false) async {
        let lib=library
        guard !switching,!exiting else{return}
        let request=beginNavigation()
        do {
            let entry=try await fileTask{try lib.item(id)}
            guard request==navigationRequest else{return}
            #if REVIEW_QA
            await beforeEntryCheck?(id)
            #endif
            let available=await Task.detached(priority:.userInitiated){entry.playable}.value
            guard request==navigationRequest,!switching,!exiting else{return}
            if !notesOnly && available {
                if currentID==id {window.makeKeyAndOrderFront(nil);return}
                await switchMovie(entry.video,selected:entry,request:request)
                return
            }
            if store != nil {await switchMovie(nil,request:request)}
            guard store==nil,request==navigationRequest else{return}
            // Closing the active editor may have committed newer notes.
            let latest=try await fileTask{try lib.item(id)}
            guard request==navigationRequest,!switching,!exiting else{return}
            let text=String(decoding:try JSONEncoder().encode(latest.notes),as:UTF8.self)
            _=try await js("window.showRecord(row,JSON.parse(notes))",args:["row":latest.payload(available:available),"notes":text])
        }catch{if request==navigationRequest {showError(error)}}
    }
    func handleLibrary(_ body:[String:Any], done:@escaping(Any)->Void, fail:@escaping(Error)->Void) {
        let action=body["action"] as? String
        if action=="home" {done(true);goHome();return}
        if action=="import" {done(true);pickRecords();return}
        if action=="list" {done(true);Task{await showHistory()};return}
        if action=="availability",store==nil {
            let lib=library
            Task {
                do {
                    let snapshot=try await fileTask{try lib.items().filter{!$0.removed}}
                    // One background operation, independent of the save queue. Do not decode posters.
                    let result=try await readPreview {
                        Dictionary(uniqueKeysWithValues:snapshot.map{($0.id.uuidString,$0.playable)})
                    }
                    done(result)
                }catch{fail(error)}
            }
            return
        }
        if action=="deleteRecords" {
            guard let raw=body["ids"] as? [String],!raw.isEmpty else {fail(Issue("请先勾选要删除的记录"));return}
            let ids=Set(raw.compactMap(UUID.init(uuidString:)))
            guard ids.count==raw.count else {fail(Issue("选择的记录无效，请重新选择"));return}
            Task {
                do {done(try await self.deleteRecords(ids))}
                catch {fail(error)}
            }
            return
        }
        guard store==nil, let raw=body["id"] as? String, let id=UUID(uuidString:raw) else{
            fail(Issue("请先返回首页"));return
        }
        let lib=library
        Task {
            do {
                switch action {
                case "poster":
                    let item=try await fileTask{try lib.item(id)}
                    let root=lib.root
                    let cover=await Task.detached(priority:.utility){ReviewLibrary.cachedPoster(item,root:root)}.value
                    done(cover)
                    if body["checkLive"] as? Bool == true,let token=body["page"] as? Int,!item.removed {
                        let live=try await readPreview{item.playable}
                        if !live {web.callAsyncJavaScript("window.unavailable(id,token)",arguments:["id":id.uuidString,"token":token],in:nil,in:.page,completionHandler:nil)}
                    }
                case "image":
                    let number=body["number"] as? Int ?? -1
                    let item=try await fileTask{try lib.item(id)}
                    done(try await readPreview{try ReviewLibrary.shot(item,number:number)})
                case "open","notes":
                    await openEntry(id,notesOnly:action=="notes")
                    done(true)
                case "link":
                    let item=try await fileTask{try lib.item(id)}
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.shareURL.absoluteString,forType:.string)
                    notify("已复制本机审片链接")
                    done(true)
                case "find":
                    let item=try await fileTask{try lib.item(id)}
                    if FileManager.default.fileExists(atPath:item.folder.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([item.folder])
                    }else if item.playable {
                        NSWorkspace.shared.activateFileViewerSelecting([item.video])
                    }else{throw Issue("原文件夹暂时不可用")}
                    done(true)
                case "relink":
                    guard !switching,!exiting else {done(false);return}
                    let request=beginNavigation()
                    let item=try await fileTask{try lib.item(id)}
                    guard request==navigationRequest,store==nil else {done(false);return}
                    done(true);relink(item,request:request)
                case "trash":
                    guard !switching,!exiting else {done(false);return}
                    let request=beginNavigation()
                    let item=try await fileTask{try lib.item(id)}
                    try await fileTask{try item.verifyForTrash()}
                    guard request==navigationRequest,store==nil else {done(false);return}
                    done(true)
                    askToTrash(item)
                default: throw Issue("无法执行此操作")
                }
            }catch{fail(error)}
        }
    }
    // Removing a library entry is independent of the separate movie-to-Trash flow.
    private func deleteRecords(_ ids:Set<UUID>) async throws -> Bool {
        guard store==nil,!switching,!exiting,window.attachedSheet==nil else {throw Issue("请先返回审片首页")}
        beginNavigation()
        switching=true
        defer { finishSwitch() }
        let lib=library
        let rows=try await fileTask {try lib.items().filter{ids.contains($0.id)}}
        guard rows.count==ids.count else {throw Issue("记录已变化，请重新选择")}
        let alert=NSAlert()
        alert.alertStyle = .warning
        alert.messageText="删除选中的 \(rows.count) 条审片记录？"
        let names=rows.prefix(3).map(\.name).joined(separator:"\n")+(rows.count>3 ? "\n……等 \(rows.count) 条":"")
        alert.informativeText=names+"\n\n将从首页和「最近审片」移除，原审片链接会失效。视频、字幕和 .review 文件夹中的批注与截图都会保留。"
        if rows.contains(where:{!$0.notes.isEmpty || $0.hasDraft}) {
            alert.informativeText+="\n\n如果原 .review 文件夹已丢失，删除后无法再查看本机保存的批注摘要。"
        }
        alert.addButton(withTitle:"取消")
        alert.addButton(withTitle:"删除记录").hasDestructiveAction=true
        guard await alert.beginSheetModal(for:window) == .alertSecondButtonReturn else {return false}
        guard store==nil,!exiting else {throw Issue("审片状态已变化，请重新选择")}
        let paths=try await fileTask {
            let current=try lib.items()
            let removed=try lib.removeRecords(ids)
            let remaining=current.filter{!ids.contains($0.id)}.map{$0.video.path}
            return Set(removed.map{$0.video.path}).subtracting(remaining)
        }
        defaults.set(recentPaths.filter{!paths.contains($0)},forKey:"videos")
        for key in ["positions","captions"] {
            if let values=defaults.dictionary(forKey:key) {
                defaults.set(values.filter{!paths.contains($0.key)},forKey:key)
            }
        }
        refreshHistory()
        return true
    }
    func relink(_ item:HistoryItem,request:UUID){
        guard !isTesting else{return}
        let panel=NSOpenPanel()
        panel.canChooseFiles=true;panel.canChooseDirectories=false
        panel.prompt="重新关联"
        panel.message="请选择「\(item.name)」的同版视频，原批注和时间码将保留"
        panel.beginSheetModal(for:window){[weak self] result in
            guard let self,result == .OK,let url=panel.url,request==self.navigationRequest else{return}
            Task {
                do {
                    guard request==self.navigationRequest,self.store==nil else{return}
                    guard supportedMovies.contains(url.pathExtension.lowercased()) else{ throw Issue("请选择本地视频文件") }
                    if item.name != url.lastPathComponent {
                        let a=NSAlert()
                        a.messageText="确认与原记录为同版剪辑？"
                        a.informativeText="原记录\n\(item.name)\n\n新视频\n\(url.lastPathComponent)\n\n批注文件夹仍保留在原处。"
                        a.addButton(withTitle:"取消")
                        a.addButton(withTitle:"关联同版视频")
                        guard a.runModal() == .alertSecondButtonReturn else{return}
                    }
                    await self.switchMovie(url,selected:item,relinking:true,request:request)
                }catch{self.showError(error)}
            }
        }
    }
    @objc func toggleTrash(_ sender:NSButton){
        trashButton?.isEnabled=sender.state == .on
    }
    func askToTrash(_ item:HistoryItem) {
        guard !isTesting,store==nil,let stamp=item.stamp else{return}
        let bytes=ByteCountFormatter.string(fromByteCount:stamp.size,countStyle:.file)
        let alert=NSAlert()
        alert.alertStyle = .warning
        alert.messageText="仅将这个视频移到废纸篓？"
        alert.informativeText="\(item.video.path)\n\n\(bytes)  ·  \(item.notes.count) 条批注\n原文件将离开当前位置，引用它的剪辑工程可能会离线。保留字幕、批注、截图和首页链接。清空废纸篓后才会释放磁盘空间。"
        alert.addButton(withTitle:"取消")
        let confirm=alert.addButton(withTitle:"移到废纸篓")
        confirm.hasDestructiveAction=true
        let box=NSButton(checkboxWithTitle:"确认这个文件是可清理的审片副本",target:self,action:#selector(toggleTrash(_:)))
        box.sizeToFit()
        alert.accessoryView=box
        confirm.isEnabled=false
        trashButton=confirm
        alert.beginSheetModal(for:window){ [weak self] result in
            guard let self, result == .alertSecondButtonReturn,box.state == .on,self.store==nil else{return}
            Task {
                do {
                    let lib=self.library
                    try await fileTask {
                        var fresh=try lib.item(item.id)
                        guard fresh.video==item.video, fresh.stamp==stamp else {throw Issue("关联已变更，请重新核对文件")}
                        try fresh.verifyForTrash()
                        guard FileStamp.read(fresh.video)==stamp else{throw Issue("文件已变更，已取消清理")}
                        try lib.verifyIndexUnchanged()
                        try FileManager.default.trashItem(at:fresh.video,resultingItemURL:nil)
                        fresh.removed=true
                        try lib.put(fresh)
                    }
                    await self.showHistory()
                    self.notify("视频已移到废纸篓，审片记录和字幕已保留")
                }catch{self.showError(error)}
            }
        }
    }
}
