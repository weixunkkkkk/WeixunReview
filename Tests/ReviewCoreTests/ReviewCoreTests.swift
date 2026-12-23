import Foundation
import ReviewCore
import AppKit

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
        try FileManager.default.moveItem(at:src,to:root.appendingPathComponent("away.mp4"))
        try FileManager.default.moveItem(at:store.folder,to:root.appendingPathComponent("away.review"))
        let offline=try ReviewLibrary(root:dest).item(row.id)
        check(!offline.playable && offline.notes.count==1)
        check(ReviewLibrary.cachedPoster(offline,root:dest)==before)
        check(try FileManager.default.contentsOfDirectory(atPath:dest.path).sorted()==[row.id.uuidString+".jpg","history.json"].sorted())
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
        check(try s.text().contains("已完成"))
        let other=try folder()
        let copy=try s.export(to:other,raw:draft)
        check(FileManager.default.fileExists(atPath:copy.appendingPathComponent("notes.json").path))
        expectFailure { try s.export(to:other,raw:draft) }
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
}


@main struct StoreSuite {
    static func main() throws {
        let suite=ReviewCoreTests()
        try suite.testDraftDoesNotBecomeInstruction()
        try suite.testMissingFrameStillSavesAndRestores()
        try suite.testExternalChangeAndMalformedFiles()
        try suite.testRejectsSymlinksAndUnexpectedPaths()
        try suite.testLibraryAndIdentity()
        try suite.testMissingNotesPreventsTrash()
        try suite.testCachedPosterOffline()
        print("PASS 7 storage tests: draft, recovery, conflict, paths, links, trash preconditions, offline poster")
    }
}
