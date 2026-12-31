import Foundation
import ReviewCore
import AppKit
import AVFoundation

func check(_ value: Bool, line: Int = #line) {
    guard value else { fatalError("Check failed at line \(line)") }
}
func expectFailure<T>(_ body: () throws -> T, line: Int = #line){
    do { _=try body(); fatalError("Expected error at line \(line)") } catch {}
}

final class ReviewCoreTests {
    var temporary:[URL]=[]
    deinit {for url in temporary {try? FileManager.default.removeItem(at:url)}}
    func folder() throws -> URL {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        temporary.append(root)
        return root
    }
    let draft = #"{"nextId":1,"notes":[],"draft":{"kind":"画面/位置调整","text":"未提交","seconds":10.2,"shapes":[]}}"#
    let sample = ##"{"nextId":5,"notes":[{"id":4,"time":"00:12.03","frame":363,"seconds":12.1,"text":"替换特写","kind":"画面/位置调整","status":"open","mark":{"x":0.15,"y":0.1,"w":0.25,"h":0.2},"transcript":{"text":"测试口播"},"shapes":[{"type":"rect","color":"#ff4d4f","x1":0.15,"y1":0.1,"x2":0.4,"y2":0.3}]}]}"##
    func testLibraryAndIdentity() throws {
        let root=try folder()
        let movie=root.appendingPathComponent("测试_新版.mp4")
        let old=Data(repeating:0x5a,count:1024)
        try old.write(to:movie)
        let s=ReviewStore(movie:movie,fps:30)
        _=try s.load()
        _=try s.save(draft)
        let destination=root.appendingPathComponent("library")
        let lib=ReviewLibrary(root:destination)
        let item=try lib.importFolder(s.folder)
        check(item.playable && item.hasDraft)
        try item.verifyForTrash()
        let next=ReviewLibrary(root:destination)
        let fromDisk=try next.item(item.id)
        check(fromDisk.shareURL==item.shareURL && fromDisk.playable)
        let duplicate=try next.importFolder(s.folder)
        check(duplicate.id==item.id)
        check(try next.items().count==1)
        check(try FileManager.default.contentsOfDirectory(atPath:destination.path)==["history.json"])
        let alt=root.appendingPathComponent("移动后.mp4")
        try FileManager.default.moveItem(at:movie,to:alt)
        check(!fromDisk.playable)
        expectFailure {try fromDisk.verifyForTrash()}
        try Data(repeating:0x42,count:1024).write(to:movie)
        expectFailure {try item.verifyForTrash()}
        let relinkedStore=ReviewStore(movie:alt,fps:30,linked:fromDisk)
        check(try relinkedStore.load().contains("未提交"))
        let names=try FileManager.default.contentsOfDirectory(atPath:root.path)
        check(!names.contains("移动后.review"))
        check(try Data(contentsOf:alt)==old)
        check(try Data(contentsOf:movie) != old)
    }
    func testSelectedHistoryOpen() throws {
        let root=try folder(), index=root.appendingPathComponent("index")
        let lib=ReviewLibrary(root:index)
        func makeReview(_ name:String) throws -> ReviewStore {
            let movie=root.appendingPathComponent(name+".mp4")
            try Data(name.utf8).write(to:movie)
            let store=ReviewStore(movie:movie,fps:30)
            _=try store.load()
            _=try store.save(draft.replacingOccurrences(of:"未提交",with:name))
            return store
        }
        let first=try makeReview("第一份"), second=try makeReview("第二份")
        let old=try lib.importFolder(first.folder)
        var moved=old
        moved.video=second.movie
        moved.stamp=FileStamp.read(second.movie)
        try lib.saveOpened(moved,replacing:old,relinking:true)
        expectFailure {try lib.find(first.movie,selected:old)}
        let other=try lib.importFolder(second.folder)
        expectFailure {try lib.find(second.movie)}
        expectFailure {try lib.find(second.movie,selected:moved,relinking:true)}
        expectFailure {try lib.find(first.movie,selected:other)}
        for selected in [other,moved] {
            let found=try lib.find(second.movie,selected:selected)!
            check(found.id==selected.id && found.folder==selected.folder)
            let session=try ReviewStore(movie:second.movie,fps:30,linked:found).load()
            check(session.contains(selected.id==other.id ? "第二份":"第一份"))
            try lib.saveOpened(found,replacing:selected)
        }
        let pending=try lib.find(first.movie,selected:moved,relinking:true)!
        _=try lib.removeRecords([pending.id])
        expectFailure {try lib.saveOpened(old,replacing:pending,relinking:true)}
        let remaining=try ReviewLibrary(root:index).items()
        check(remaining.map(\.id)==[other.id])
        check(try lib.find(second.movie)?.id==other.id)
        check(try first.load().contains("第一份"))
    }
    func testRelinkRangeAndRate() throws {
        var entry=HistoryItem(store:ReviewStore(movie:try folder().appendingPathComponent("片段.mp4"),fps:30))
        let range=sample.replacingOccurrences(of:#""id":4"#,with:#""id":4,"endSeconds":18.5,"endFrame":555,"endTime":"00:18.15""#)
        // The import has only a frame rate and its first note starts at 12.1 s.
        expectFailure {try entry.update(range,matching:(15,30))}
        expectFailure {try entry.update(range,matching:(20,25))}
        check(entry.notes.isEmpty)
        try entry.update(range,matching:(18.5,30))
        check(entry.notes.first?.endTime=="00:18.15")
        entry.duration=20
        expectFailure {try entry.update(range,matching:(19,30))}
        try entry.update(range,matching:(20,29.97))
    }
    func testCachedPosterOffline() throws {
        let root=try folder()
        let src=root.appendingPathComponent("片子.mp4")
        let store=ReviewStore(movie:src,fps:30)
        let dest=root.appendingPathComponent("index")
        let lib=ReviewLibrary(root:dest)
        let shots=store.folder.appendingPathComponent("shots")
        try FileManager.default.createDirectory(at:shots,withIntermediateDirectories:true)
        try Data("mock".utf8).write(to:src)
        let bitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:640,pixelsHigh:360,bitsPerSample:8,
          samplesPerPixel:3,hasAlpha:false,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        let jpeg=bitmap.representation(using:.jpeg,properties:[:])!
        try jpeg.write(to:shots.appendingPathComponent("4.jpg"))
        _=try store.load()
        _=try store.save(sample)
        let row=try lib.importFolder(store.folder)
        check(ReviewLibrary.cachedPoster(row,root:dest).isEmpty)
        try ReviewLibrary.preparePoster(row,root:dest)
        let before=ReviewLibrary.cachedPoster(row,root:dest)
        check(before.hasPrefix("data:image/jpeg;base64,"))
        let image=NSBitmapImageRep(data:Data(base64Encoded:String(before.split(separator:",").last!))!)
        check(image?.pixelsWide==440)
        let second=ReviewLibrary(root:dest)
        _=try second.removeRecords([row.id])
        try ReviewLibrary.preparePoster(row,root:dest)
        try second.discardPosterIfRemoved(row.id)
        check(ReviewLibrary.cachedPoster(row,root:dest).isEmpty)
        check(try Data(contentsOf:shots.appendingPathComponent("4.jpg"))==jpeg)
        try second.put(row)
        try ReviewLibrary.preparePoster(row,root:dest)
        try second.discardPosterIfRemoved(row.id)
        try FileManager.default.moveItem(at:src,to:root.appendingPathComponent("away.mp4"))
        try FileManager.default.moveItem(at:store.folder,to:root.appendingPathComponent("away.review"))
        let offline=try ReviewLibrary(root:dest).item(row.id)
        check(!offline.playable && offline.notes.count==1)
        check(ReviewLibrary.cachedPoster(offline,root:dest)==before)
        check(try FileManager.default.contentsOfDirectory(atPath:dest.path).sorted()==[row.id.uuidString+".jpg","history.json"].sorted())
    }
    func testRemoveRecords() throws {
        let root=try folder(), fm=FileManager.default
        let index=root.appendingPathComponent("library")
        let lib=ReviewLibrary(root:index)
        let movie=root.appendingPathComponent("样片.mp4"), subtitle=root.appendingPathComponent("样片.srt")
        try Data("movie".utf8).write(to:movie)
        try Data("caption".utf8).write(to:subtitle)
        let store=ReviewStore(movie:movie,fps:30)
        _=try store.load()
        _=try store.save(sample)
        try store.saveDraftOnly(draft)
        var live=try lib.importFolder(store.folder)
        live.subtitle=subtitle
        try lib.put(live)
        let originals=[movie,subtitle]+["notes.json","REVIEW.md",".weixun-state.json"].map{store.folder.appendingPathComponent($0)}
        let stamps=originals.map(FileStamp.read)
        check(!stamps.contains(nil))
        func add(_ title:String) throws -> HistoryItem {
            let entry=HistoryItem(store:ReviewStore(movie:root.appendingPathComponent(title),fps:30))
            try lib.put(entry)
            return entry
        }
        let offline=try add("离线.mov"), other=try add("旧版.mov"), keep=try add("保留.mov")
        func poster(_ row:HistoryItem)->URL {index.appendingPathComponent(row.id.uuidString+".jpg")}
        try Data("poster".utf8).write(to:poster(live))
        try Data("keep".utf8).write(to:poster(keep))
        try fm.createSymbolicLink(at:poster(offline),withDestinationURL:movie)
        let nested=poster(other).appendingPathComponent("preserve")
        try fm.createDirectory(at:poster(other),withIntermediateDirectories:false)
        try Data("nested".utf8).write(to:nested)
        let ids:Set<UUID>=[live.id,offline.id,other.id]
        let removed=try lib.removeRecords(ids)
        check(Set(removed.map(\.id))==ids)
        check(try lib.items().map(\.id)==[keep.id])
        check(try ReviewLibrary(root:index).items().map(\.id)==[keep.id])
        check(!fm.fileExists(atPath:poster(live).path))
        check(try fm.destinationOfSymbolicLink(atPath:poster(offline).path)==movie.path)
        check(try Data(contentsOf:nested)==Data("nested".utf8))
        check(try Data(contentsOf:poster(keep))==Data("keep".utf8))
        check(originals.map(FileStamp.read)==stamps)
        let restored=try lib.importFolder(store.folder)
        check(restored.id != live.id && restored.notes.count==1 && restored.hasDraft)
    }
    func testRemoveRecordsFailure() throws {
        let root=try folder(), fm=FileManager.default
        let index=root.appendingPathComponent("library")
        let lib=ReviewLibrary(root:index)
        let entry=HistoryItem(store:ReviewStore(movie:root.appendingPathComponent("原片.mp4"),fps:30))
        try lib.put(entry)
        let file=index.appendingPathComponent("history.json")
        let poster=index.appendingPathComponent(entry.id.uuidString+".jpg")
        try Data("poster".utf8).write(to:poster)
        let before=[file,poster].map(FileStamp.read)
        expectFailure {try lib.removeRecords([])}
        expectFailure {try lib.removeRecords([entry.id,UUID()])}
        if geteuid() != 0 {
            try fm.setAttributes([.posixPermissions:0o500],ofItemAtPath:index.path)
            defer {try? fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:index.path)}
            expectFailure {try lib.removeRecords([entry.id])}
        }
        check([file,poster].map(FileStamp.read)==before)
        check(try lib.item(entry.id).id==entry.id)
        let concurrent=ReviewLibrary(root:index)
        try concurrent.put(HistoryItem(store:ReviewStore(movie:root.appendingPathComponent("新片.mp4"),fps:30)))
        let changed=[file,poster].map(FileStamp.read)
        expectFailure {try lib.verifyIndexUnchanged()}
        try concurrent.verifyIndexUnchanged()
        expectFailure {try lib.removeRecords([entry.id])}
        check([file,poster].map(FileStamp.read)==changed)
        check(try lib.item(entry.id).id==entry.id)
        check(try ReviewLibrary(root:index).items().count==2)
        try lib.refreshForHome()
        check(try lib.items().count==2)
        try lib.verifyIndexUnchanged()
        check([file,poster].map(FileStamp.read)==changed)
    }
    func testMissingNotesPreventsTrash() throws {
        let root=try folder()
        let movie=root.appendingPathComponent("测试.mp4")
        try Data("stub".utf8).write(to:movie)
        let s=ReviewStore(movie:movie,fps:30)
        _=try s.load()
        _=try s.save(draft)
        var item=HistoryItem(store:s)
        try item.update(sample)
        expectFailure {try item.verifyForTrash()}
        check(try String(contentsOf:movie)=="stub")
    }
    func testDraftDoesNotBecomeInstruction() throws {
        let root=try folder()
        let store=ReviewStore(movie:root.appendingPathComponent("demo.v2.mp4"),fps:30)
        _=try store.load()
        _=try store.save(draft)
        check(store.folder.lastPathComponent == "demo.v2.review")
        let state=try store.load()
        check(state.contains("未提交"))
        check(false == (try store.text()).contains("未提交"))
        let json=try String(contentsOf:store.folder.appendingPathComponent("notes.json"))
        check(false == json.contains("未提交"))
    }
    func testMissingFrameStillSavesAndRestores() throws {
        let root=try folder()
        let s=ReviewStore(movie:root.appendingPathComponent("测试 空格.mp4"),fps:30)
        _=try s.load()
        let result=try s.save(sample)
        check(result.missing == [4])
        let state=try s.load()
        let restored=try JSONSerialization.jsonObject(with:Data(state.utf8)) as! [String:Any]
        let shapes=(restored["notes"] as! [[String:Any]])[0]["shapes"] as! [[String:Any]]
        check(shapes.first?["type"] as? String == "rect")
        check(restored["nextId"] as? Int == 5)
        let text=try s.text()
        check(text.contains("测试口播"))
        check(false == text.contains("shots/4.jpg"))
        let doc=try String(contentsOf:s.folder.appendingPathComponent("notes.json"))
        check(false == doc.contains("shapes"))
        check(doc.contains("替换特写"))
        _=try s.save(sample.replacingOccurrences(of:"open",with:"done"))
        let done=try s.text()
        check(!done.contains("替换特写") && !done.contains("测试口播") && !done.contains("## #4"))
        let full=try JSONSerialization.jsonObject(with:Data(s.load().utf8)) as! [String:Any]
        check((full["notes"] as? [[String:Any]])?.first?["status"] as? String == "done")
        _=try s.save(sample)
        check(try s.text().contains("替换特写"))
    }
    func testEmptyPendingDelivery() throws {
        let s=ReviewStore(movie:try folder().appendingPathComponent("Demo.mp4"),fps:30)
        _=try s.load()
        let other=try folder()
        for raw in [draft,sample.replacingOccurrences(of:"open",with:"done")] {
            expectFailure {try s.pendingText(raw:raw)}
            expectFailure {try s.export(to:other,raw:raw)}
            check(try FileManager.default.contentsOfDirectory(atPath:other.path).isEmpty)
        }
        let copy=try s.backup(to:other,raw:draft)
        check(FileManager.default.fileExists(atPath:copy.appendingPathComponent("notes.json").path))
        check(try ReviewStore(movie:other.appendingPathComponent("Demo.mp4"),fps:30).load().contains("未提交"))
        expectFailure {try s.backup(to:other,raw:draft)}
    }
    private func mixedSession() throws -> (ReviewStore,String) {
        let store=ReviewStore(movie:try folder().appendingPathComponent("Demo.mp4"),fps:30)
        let raw=##"""
        {"nextId":10,"notes":[
          {"id":4,"time":"00:12.03","frame":363,"seconds":12.1,"endTime":"00:18.15","endFrame":555,"endSeconds":18.5,
           "text":"修改区间","kind":"画面","status":"open","mark":{"x":0.1,"y":0.2},"transcript":{"text":"区间口播"},
           "shot":"shots/4.jpg","shapes":[{"type":"rect","color":"#ff4d4f","x1":0.1,"y1":0.2}]},
          {"id":7,"time":"00:09.00","frame":270,"seconds":9,"text":"旧意见","kind":"声音","status":"done",
           "mark":{"x":0.3,"y":0.4},"transcript":{"text":"旧版台词"},"shot":"shots/7.jpg",
           "shapes":[{"type":"arrow","color":"#ff4d4f","x1":0.3,"y1":0.4}]},
          {"id":9,"time":"00:04.00","frame":120,"seconds":4,"text":"修改片头","kind":"字幕","status":"open",
           "mark":{"x":0.5,"y":0.6},"shot":"shots/9.jpg","shapes":[]}
        ],"draft":{"kind":"字幕","text":"新建草稿","seconds":3,"shapes":[]},
          "editDraft":{"kind":"声音","text":"编辑草稿","editingId":7,"seconds":9,"shapes":[]},
          "verified":{"other-cut":[7]}}
        """##
        let shots=store.folder.appendingPathComponent("shots")
        try FileManager.default.createDirectory(at:shots,withIntermediateDirectories:true)
        for id in [4,7,9] {
            try Data("image-\(id)".utf8).write(to:shots.appendingPathComponent("\(id).jpg"))
        }
        _=try store.load()
        _=try store.save(raw)
        return (store,raw)
    }
    func testPendingDelivery() throws {
        let (store,raw)=try mixedSession()
        let parent=try folder(), fm=FileManager.default
        let files=["notes.json","REVIEW.md",".weixun-state.json","shots/4.jpg","shots/7.jpg","shots/9.jpg"]
            .map{store.folder.appendingPathComponent($0)}
        let before=files.map(FileStamp.read)
        let output=try store.export(to:parent,raw:raw)
        let shots=output.appendingPathComponent("shots")
        check(try fm.contentsOfDirectory(atPath:shots.path).sorted()==["4.jpg","9.jpg"])
        for id in [4,9] {
            check(try Data(contentsOf:shots.appendingPathComponent("\(id).jpg"))==Data("image-\(id)".utf8))
        }
        let data=try Data(contentsOf:output.appendingPathComponent("notes.json"))
        let doc=try JSONSerialization.jsonObject(with:data) as! [String:Any]
        let notes=doc["notes"] as! [[String:Any]]
        check(doc["schemaVersion"] as? Int==1 && notes.count==2)
        check(notes.allSatisfy{$0["status"] as? String=="open" && $0["shapes"]==nil})
        check(!String(decoding:data,as:UTF8.self).contains("草稿"))
        check(notes.compactMap{$0["id"] as? Int}.sorted()==[4,9])
        guard let range=notes.first(where:{$0["id"] as? Int==4}) else{throw Issue("区间批注缺失")}
        check(range["endFrame"] as? Int==555 && range["shot"] as? String=="shots/4.jpg")
        let state=try Data(contentsOf:output.appendingPathComponent(".weixun-state.json"))
        let details=try JSONSerialization.jsonObject(with:state) as! [String:Any]
        let shapes=details["shapes"] as! [String:Any]
        check((details["nextId"] as? Int ?? 0)>9)
        check(shapes["4"] != nil && shapes["7"]==nil && String(decoding:state,as:UTF8.self).contains("rect"))
        check(details["draft"]==nil && details["editDraft"]==nil && details["verified"]==nil)
        let md=try String(contentsOf:output.appendingPathComponent("REVIEW.md"))
        for text in [try store.text(),try store.pendingText(raw:raw),md] {
            check(text.contains("修改片头") && text.contains("修改区间") && text.contains("区间口播"))
            check(text.contains("00:12.03 → 00:18.15") && text.contains("shots/4.jpg"))
            guard let first=text.range(of:"## #9 "),let last=text.range(of:"## #4 ") else{throw Issue("批注编号缺失")}
            check(first.lowerBound < last.lowerBound)
            check(!text.contains("旧意见") && !text.contains("旧版台词") && !text.contains("shots/7.jpg") && !text.contains("草稿"))
        }
        expectFailure {try store.export(to:parent,raw:raw)}
        check(files.map(FileStamp.read)==before)
        let review=try ReviewStore(movie:store.movie,fps:30).load()
        check(review.contains("旧意见") && review.contains("编辑草稿") && review.contains("other-cut"))
        let reader=ReviewStore(movie:parent.appendingPathComponent("Next.mp4"),fps:30)
        let ref=try reader.reference(at:store.folder)
        check(ref.notes.map(\.id)==[9,7,4] && ref.notes[1].status=="done")
        check(try reader.reference(at:output).notes.map(\.id)==[9,4])
        // A missing screenshot on a completed note must not block delivery.
        try fm.moveItem(at:store.folder.appendingPathComponent("shots/7.jpg"),to:parent.appendingPathComponent("offline.jpg"))
        _=try store.export(to:folder(),raw:raw)
    }
    func testUnreadableShotBackup() throws {
        let (store,raw)=try mixedSession(), parent=try folder(), fm=FileManager.default
        let broken=store.folder.appendingPathComponent("shots/4.jpg")
        try fm.moveItem(at:broken,to:parent.appendingPathComponent("original.jpg"))
        try fm.createDirectory(at:broken,withIntermediateDirectories:false)
        let kept=broken.appendingPathComponent("keep")
        try Data("keep".utf8).write(to:kept)
        func decode(_ store:ReviewStore)throws -> [String:Any] {
            try JSONSerialization.jsonObject(with:Data(store.load().utf8)) as! [String:Any]
        }
        let restored=try decode(store)["notes"] as! [[String:Any]]
        check(restored.first{$0["id"] as? Int==4}?["shot"]==nil)
        do {
            _=try store.backup(to:parent,raw:raw)
            throw Issue("expected partial backup")
        } catch {check(error.localizedDescription.contains("草稿已备份"))}
        let target=ReviewStore(movie:parent.appendingPathComponent("Demo.mp4"),fps:30)
        let copy=try decode(target), notes=copy["notes"] as! [[String:Any]]
        check(notes.count==3 && (copy["draft"] as? [String:Any])?["text"] as? String=="新建草稿")
        check((copy["editDraft"] as? [String:Any])?["editingId"] as? Int==7)
        check(notes.first{$0["id"] as? Int==4}?["shot"]==nil && notes.first{$0["id"] as? Int==7}?["shot"] != nil)
        check(try String(contentsOf:kept)=="keep")
    }
    func testBackupAfterConflict() throws {
        let (store,raw)=try mixedSession()
        let md=store.folder.appendingPathComponent("REVIEW.md")
        try Data("旧意见".utf8).write(to:md)
        let latest=raw.replacingOccurrences(of:"修改片头",with:"刚提交的修改")
        expectFailure {try store.save(latest)}
        let text=try store.pendingText(raw:latest)
        check(text.contains("刚提交的修改") && !text.contains("旧意见"))
        let parent=try folder()
        let copy=try store.backup(to:parent,raw:latest)
        let reopened=try ReviewStore(movie:parent.appendingPathComponent("Demo.mp4"),fps:30).load()
        for value in ["刚提交的修改","旧意见","arrow","新建草稿","编辑草稿","other-cut"] {
            check(reopened.contains(value))
        }
        check(try FileManager.default.contentsOfDirectory(atPath:copy.appendingPathComponent("shots").path).sorted()==["4.jpg","7.jpg","9.jpg"])
        check(try String(contentsOf:md)=="旧意见")
    }
    func testExternalChangeAndMalformedFiles() throws {
        let s=ReviewStore(movie:try folder().appendingPathComponent("a.mp4"),fps:30)
        _=try s.load()
        _=try s.save(draft)
        let json=s.folder.appendingPathComponent("notes.json")
        try Data("external".utf8).write(to:json)
        expectFailure { try s.save(draft) }
        expectFailure { try s.load() }
        check(try String(contentsOf:json) == "external")
    }
    func testRejectsSymlinksAndUnexpectedPaths() throws {
        let r=try folder()
        let s=ReviewStore(movie:r.appendingPathComponent("b.mp4"),fps:30)
        _=try s.load()
        expectFailure { try s.save(sample.replacingOccurrences(of:"\"id\":4",with:"\"id\":4,\"shot\":\"../other.jpg\"")) }
        try FileManager.default.createSymbolicLink(at:s.folder,withDestinationURL:r)
        expectFailure { try s.save(sample) }
        expectFailure { try s.load() }
    }
    func testDraftOnly() throws {
        let root=try folder()
        let store=ReviewStore(movie:root.appendingPathComponent("Draft.mp4"),fps:30)
        _=try store.load()
        try store.saveDraftOnly(draft)
        let sidecar=store.folder.appendingPathComponent(".weixun-state.json")
        check(try FileManager.default.contentsOfDirectory(atPath:store.folder.path)==[".weixun-state.json"])
        check(try store.load().contains("未提交"))
        _=try store.save(sample)
        let json=store.folder.appendingPathComponent("notes.json")
        let md=store.folder.appendingPathComponent("REVIEW.md")
        let before=[FileStamp.read(json),FileStamp.read(md)]
        let update=##"{"draft":{"text":"未提交草稿","kind":"隐私打码","seconds":1,"inPoint":1,"outPoint":2,"shapes":[{"type":"circle","color":"#ff4d4f"}]},"verified":{"old":[4]}}"##
        try store.saveDraftOnly(update)
        check(before==[FileStamp.read(json),FileStamp.read(md)])
        let raw=try store.load()
        let decoded=try JSONSerialization.jsonObject(with:Data(raw.utf8)) as! [String:Any]
        check(decoded["nextId"] as? Int == 5 && raw.contains("rect") && raw.contains("circle"))
        check((decoded["verified"] as? [String:[Int]])?["old"] == [4])
        _=try store.save(raw)
        for file in [json,md] {
            let text=try String(contentsOf:file)
            check(!text.contains("草稿") && !text.contains("verified") && !text.contains("shapes"))
        }
        // A draft update must not depend on externally edited published files.
        try Data("external".utf8).write(to:json)
        try store.saveDraftOnly(#"{"draft":null}"#)
        check(try String(contentsOf:json)=="external")
        expectFailure {try store.save(raw)}
        try Data("conflict".utf8).write(to:sidecar)
        expectFailure {try store.saveDraftOnly(update)}
        check(try String(contentsOf:sidecar)=="conflict")
    }
    func testRangeCompatibility() throws {
        let store=ReviewStore(movie:try folder().appendingPathComponent("Range.mp4"),fps:30)
        _=try store.load()
        let file=store.folder.appendingPathComponent("notes.json")
        func record() throws -> [String:Any] {
            let obj=try JSONSerialization.jsonObject(with:Data(contentsOf:file)) as! [String:Any]
            check(obj["schemaVersion"] as? Int == 1)
            let note=(obj["notes"] as! [[String:Any]])[0]
            check(note["shapes"]==nil && note["shot"] is NSNull)
            return note
        }
        _=try store.save(sample)
        check(Set(try record().keys)==Set(["id","time","frame","seconds","kind","status","text","mark","transcript","shot"]))
        let range=sample.replacingOccurrences(of:#""id":4"#,with:#""id":4,"endSeconds":18.5,"endFrame":555,"endTime":"00:18.15""#)
        _=try store.save(range)
        let n=try record()
        check(n["endFrame"] as? Int==555 && n["endTime"] as? String=="00:18.15" && n["endSeconds"] as? Double==18.5)
        check(try store.text().contains("00:12.03 → 00:18.15"))
        _=try store.save(store.load())
        check(try record()["endFrame"] as? Int==555)
        expectFailure {try store.save(range.replacingOccurrences(of:"18.5",with:"12.1"))}
        expectFailure {try store.save(sample.replacingOccurrences(of:#""id":4"#,with:#""id":4,"endFrame":555"#))}
    }
    func testRefreshShots() throws {
        let movie=try folder().appendingPathComponent("Edited.mov")
        // A real, single-frame asset exercises AVAssetImageGenerator and JPEG replacement.
        let writer=try AVAssetWriter(outputURL:movie,fileType:.mov)
        let input=AVAssetWriterInput(mediaType:.video,outputSettings:[
            AVVideoCodecKey:AVVideoCodecType.jpeg, AVVideoWidthKey:320, AVVideoHeightKey:180])
        let adaptor=AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:nil)
        writer.add(input)
        check(writer.startWriting())
        writer.startSession(atSourceTime:.zero)
        var pixel:CVPixelBuffer?
        check(CVPixelBufferCreate(nil,320,180,kCVPixelFormatType_32BGRA,nil,&pixel)==kCVReturnSuccess)
        let buffer=pixel!
        CVPixelBufferLockBaseAddress(buffer,[])
        memset(CVPixelBufferGetBaseAddress(buffer),0,CVPixelBufferGetBytesPerRow(buffer)*180)
        CVPixelBufferUnlockBaseAddress(buffer,[])
        check(adaptor.append(buffer,withPresentationTime:.zero))
        writer.endSession(atSourceTime:CMTime(value:1,timescale:30))
        input.markAsFinished()
        let complete=DispatchSemaphore(value:0)
        writer.finishWriting{complete.signal()}
        check(complete.wait(timeout:.now()+10) == .success && writer.status == .completed)
        let raw=sample.replacingOccurrences(of:"12.1",with:"0").replacingOccurrences(of:"363",with:"0")
            .replacingOccurrences(of:"00:12.03",with:"00:00.00")
        let store=ReviewStore(movie:movie,fps:30)
        _=try store.load()
        check(try store.save(raw).ids==[4])
        let shot=store.folder.appendingPathComponent("shots/4.jpg")
        let bytes=try Data(contentsOf:shot), thumb=try store.thumbnail(id:4)
        let changed=raw.replacingOccurrences(of:"#ff4d4f",with:"#00ff00")
        _=try store.save(changed)
        check(try Data(contentsOf:shot)==bytes)
        check(try store.save(changed,refreshShots:[4]).ids==[4])
        check(try Data(contentsOf:shot) != bytes)
        check(try store.thumbnail(id:4) != thumb)
        let updated=try Data(contentsOf:shot)
        try FileManager.default.moveItem(at:movie,to:movie.appendingPathExtension("offline"))
        check(try store.save(raw,refreshShots:[4]).missing==[4])
        check(try Data(contentsOf:shot)==updated)
        let reloaded=try store.load()
        let destination=try folder()
        expectFailure {try store.export(to:destination,raw:reloaded)}
        check(!FileManager.default.fileExists(atPath:destination.appendingPathComponent("Edited.review/shots/4.jpg").path))
        check(try store.save(raw).missing==[4])
    }
    func testReadOnlyComparison() throws {
        let root=try folder()
        let old=ReviewStore(movie:root.appendingPathComponent("V1.mp4"),fps:30)
        let current=ReviewStore(movie:root.appendingPathComponent("V2.mp4"),fps:30)
        _=try old.load()
        _=try old.save(sample)
        try old.saveDraftOnly(draft)
        let doc=old.folder.appendingPathComponent("notes.json")
        let before=FileStamp.read(doc)
        _=try current.load()
        let ref=try current.reference(at:old.folder)
        check(ref.notes.count==1 && ref.notes.first?.id==4)
        check(try !String(decoding:JSONEncoder().encode(ref.notes),as:UTF8.self).contains("未提交"))
        try current.saveDraftOnly(#"{"verified":{"\#(ref.key)":[4]}}"#)
        _=try current.save(current.load())
        check(before==FileStamp.read(doc))
        check(try !current.text().contains("替换特写"))
        expectFailure {try current.reference(at:current.folder)}
    }
}


@main struct StoreSuite {
    static func main() throws {
        let suite=ReviewCoreTests()
        try suite.testDraftDoesNotBecomeInstruction()
        try suite.testMissingFrameStillSavesAndRestores()
        try suite.testEmptyPendingDelivery()
        try suite.testPendingDelivery()
        try suite.testUnreadableShotBackup()
        try suite.testBackupAfterConflict()
        try suite.testExternalChangeAndMalformedFiles()
        try suite.testRejectsSymlinksAndUnexpectedPaths()
        try suite.testLibraryAndIdentity()
        try suite.testSelectedHistoryOpen()
        try suite.testRelinkRangeAndRate()
        try suite.testMissingNotesPreventsTrash()
        try suite.testCachedPosterOffline()
        try suite.testRemoveRecords()
        try suite.testRemoveRecordsFailure()
        try suite.testDraftOnly()
        try suite.testRangeCompatibility()
        try suite.testRefreshShots()
        try suite.testReadOnlyComparison()
        print("PASS 19 storage tests including record selection, relinking, pending-only delivery and complete backup")
    }
}
