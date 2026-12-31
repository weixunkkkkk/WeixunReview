import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import CryptoKit

public struct Issue: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

struct Point: Codable { var x: Double; var y: Double }
struct Shape: Codable {
    var type: String
    var color: String
    var x1, y1, x2, y2: Double?
    var points: [Point]?
}
struct Mark: Codable { var x, y: Double; var w, h: Double? }
struct Transcript: Codable { var text: String }
struct Note: Codable {
    var id: Int
    var seconds: Double
    var frame: Int
    var time, kind, text, status: String
    var endSeconds: Double?
    var endFrame: Int?
    var endTime: String?
    var mark: Mark
    var transcript: Transcript?
    var shapes: [Shape]?
    var shot: String?
    var imageName: String { "shots/\(id).jpg" }
    var isPending: Bool { status != "done" }
}
struct Draft: Codable {
    var text, kind: String
    var seconds: Double
    var shapes: [Shape]
    var inPoint, outPoint: Double?
    var kindLocked: Bool?
    var editingId: Int?
}
// The draft bridge never needs to ship the committed notes or their strokes.
private struct DraftUpdate: Decodable {
    var draft, editDraft: Draft?
    var verified: [String:[Int]]?
}
struct Session: Codable {
    var notes = [Note]()
    var nextId = 1
    var draft: Draft?
    var editDraft: Draft?
    var verified: [String:[Int]]?

    /// Keep original IDs and timecodes. Drafts and comparison progress are private.
    func pendingOnly() throws -> Session {
        let pending = notes.filter(\.isPending)
        guard !pending.isEmpty else { throw Issue("当前没有待改意见") }
        return Session(notes:pending, nextId:nextId)
    }
}
struct Document: Codable {
    var schemaVersion = 1
    var video: String
    var fps: Double
    var savedAt: String
    var notes: [Note]
}
private struct Details: Codable {
    var nextId: Int
    var draft, editDraft: Draft?
    var verified: [String:[Int]]?
    var shapes: [Int:[Shape]]
    var pendingShots: [Int]?
}
public struct Saved {
    public let ids: [Int]
    public let missing: [Int]
}
/// Read-only projection. The source movie and the old private drafts are never opened.
public struct ReviewReference {
    public let name:String
    public let key:String
    public let notes:[CardNote]
    fileprivate let source:ReviewStore

    public func preview(id:Int) throws -> String {
        guard notes.contains(where:{$0.id==id && $0.shot}) else {throw Issue("无对应截图")}
        let bytes=try source.thumbnailBytes(id:id,maxSize:540)
        return "data:image/jpeg;base64," + bytes.base64EncodedString()
    }
}
private let files = FileManager.default

/// All operations on an instance are run on the same serial I/O queue.
public final class ReviewStore {
    public let movie: URL
    public let folder: URL
    public let fps: Double
    public let recordName: String
    private var json: URL { folder.appendingPathComponent("notes.json") }
    private var markdown: URL { folder.appendingPathComponent("REVIEW.md") }
    private var details: URL { folder.appendingPathComponent(".weixun-state.json") }
    private var shots: URL { folder.appendingPathComponent("shots", isDirectory:true) }
    private var original: [URL:Data] = [:]
    private var state = Details(nextId:1,shapes:[:])
    private var loaded = false
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        return e
    }()
    public init(movie: URL, fps: Double, linked: HistoryItem? = nil) {
        self.movie = movie
        self.fps = fps
        self.folder = linked?.folder ?? movie.deletingPathExtension().appendingPathExtension("review")
        self.recordName = linked?.name ?? movie.lastPathComponent
    }
    private func check(_ url: URL) throws {
        if (try? files.destinationOfSymbolicLink(atPath:url.path)) != nil {
            throw Issue("审片文件夹含符号链接，已停止写入以保护原文件")
        }
    }
    private func read(_ url: URL) throws -> Data? {
        try check(url)
        guard files.fileExists(atPath:url.path) else { return nil }
        let v = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard v.isRegularFile == true, (v.fileSize ?? 0) < 64 * 1024 * 1024 else {
            throw Issue("审片记录格式或大小异常，保留了原文件")
        }
        return try Data(contentsOf:url)
    }
    private func hasShot(_ url:URL) -> Bool {
        guard let size=FileStamp.read(url)?.size else{return false}
        return size>0 && size<64*1024*1024
    }
    private func validate(_ s: Session) throws {
        guard s.nextId>0, s.nextId<1_000_000_000, s.notes.allSatisfy({ $0.id > 0 && $0.id < 1_000_000_000 && $0.seconds >= 0 && $0.seconds < 1e8
            && ($0.shot == nil || $0.shot == $0.imageName) }),
            Set(s.notes.map(\.id)).count == s.notes.count else {
            throw Issue("批注编号、时间或截图路径异常，已保留原文件")
        }
        for n in s.notes where n.endSeconds != nil || n.endFrame != nil || n.endTime != nil {
            guard let end=n.endSeconds, end>n.seconds, end<1e8,
                  let frame=n.endFrame, frame>n.frame, let label=n.endTime, !label.isEmpty else {
                throw Issue("区间出点必须晚于入点，且包含时间、帧号和时间码")
            }
        }
    }
    private func snapshot() throws -> [URL:Data] {
        try check(folder)
        try check(shots)
        var out = [URL:Data]()
        for f in [json, markdown, details] { out[f] = try read(f) }
        return out
    }
    public func load() throws -> String {
        loaded=false
        original = try snapshot()
        state = Details(nextId:1,shapes:[:])
        var s = Session()
        let decoder = JSONDecoder()
        if let data = original[json] {
            let doc = try decoder.decode(Document.self,from:data)
            guard doc.video == recordName && doc.schemaVersion == 1 else {
                throw Issue("旁边的审片记录属于其他视频或版本，已保留原文件")
            }
            s.notes = doc.notes
        } else if original[markdown] != nil {
            throw Issue("仅发现旧版 REVIEW.md，已停止自动写入以保护原意见")
        }
        if let data = original[details] {
            state = try decoder.decode(Details.self, from:data)
            s.nextId = state.nextId
            s.draft = state.draft
            s.editDraft = state.editDraft
            s.verified = state.verified
            for i in s.notes.indices { s.notes[i].shapes = state.shapes[s.notes[i].id] ?? [] }
        }
        try validate(s)
        let stale = Set(state.pendingShots ?? [])
        for i in s.notes.indices {
            let path = folder.appendingPathComponent(s.notes[i].imageName)
            try check(path)
            if stale.contains(s.notes[i].id) || !hasShot(path) { s.notes[i].shot = nil }
        }
        let imageIDs = (try? files.contentsOfDirectory(atPath:shots.path))?.compactMap {
            $0.hasSuffix(".jpg") ? Int($0.dropLast(4)) : nil
        }.filter { $0 > 0 && $0 < 1_000_000_000 } ?? []
        s.nextId = max(1,s.nextId,(s.notes.map(\.id).max() ?? 0)+1,(imageIDs.max() ?? 0)+1)
        state.nextId = s.nextId
        loaded = true
        return String(decoding:try encoder.encode(s),as:UTF8.self)
    }
    private func write(_ bytes: Data, to url: URL) throws {
        guard bytes != original[url] else { return }
        try check(url)
        try bytes.write(to:url,options:.atomic)
        original[url] = bytes
    }
    private func writeState(_ next:Details) throws {
        try write(try encoder.encode(next),to:details)
        state=next
    }
    public func saveDraftOnly(_ raw:String) throws {
        try check(folder)
        guard loaded, try read(details) == original[details] else {
            throw Issue("草稿已在外部更改，已暂停保存。请先备份全部记录再重新打开")
        }
        let update=try JSONDecoder().decode(DraftUpdate.self,from:Data(raw.utf8))
        var next=state
        next.draft=update.draft
        next.editDraft=update.editDraft
        next.verified=update.verified ?? state.verified
        try files.createDirectory(at:folder,withIntermediateDirectories:true)
        try writeState(next)
    }
    private func commit(_ s: Session, stale:Set<Int>) throws {
        let exported = s.notes.map { note -> Note in
            var n = note
            n.shapes = nil
            return n
        }
        let doc = Document(video:recordName, fps:fps, savedAt:ISO8601DateFormatter().string(from:Date()), notes:exported)
        let d = Details(nextId:s.nextId, draft:s.draft, editDraft:s.editDraft, verified:s.verified,
                        shapes:Dictionary(uniqueKeysWithValues:s.notes.map{($0.id, $0.shapes ?? [])}),
                        pendingShots:stale.isEmpty ? nil : stale.sorted())
        guard var object = try JSONSerialization.jsonObject(with:encoder.encode(doc)) as? [String:Any],
              var records=object["notes"] as? [[String:Any]] else { throw Issue("批注编码失败") }
        for i in records.indices {
            for key in ["transcript","shot"] where records[i][key] == nil { records[i][key]=NSNull() }
        }
        object["notes"]=records
        let bytes = try JSONSerialization.data(withJSONObject:object,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        try writeState(d)
        try write(Data(makeMarkdown(exported).utf8),to:markdown)
        try write(bytes,to:json)
    }
    public func save(_ raw: String, compatibility:Bool=false) throws -> Saved {
        try save(raw,compatibility:compatibility,refreshShots:[])
    }
    /// Commit text and strokes before extraction. Keep a failed replacement
    /// on disk but never advertise the obsolete JPEG as the edited frame.
    public func save(_ raw:String, compatibility:Bool=false, refreshShots:Set<Int>) throws -> Saved {
        try saveSession(decodedSession(raw),compatibility:compatibility,refreshShots:refreshShots)
    }
    private func saveSession(_ session:Session, compatibility:Bool, refreshShots:Set<Int>) throws -> Saved {
        guard loaded, try snapshot() == original else { throw Issue("审片记录已在外部更改，已暂停保存。请先备份全部记录再重新打开") }
        var s = session
        try files.createDirectory(at:shots, withIntermediateDirectories:true)
        var stale=refreshShots.union(state.pendingShots ?? []).intersection(s.notes.map(\.id))
        for i in s.notes.indices {
            let path = folder.appendingPathComponent(s.notes[i].imageName)
            try check(path)
            s.notes[i].shot = !stale.contains(s.notes[i].id) && hasShot(path) ? s.notes[i].imageName : nil
        }
        try commit(s,stale:stale)
        let pending = s.notes.indices.filter { s.notes[$0].shot == nil }
        if !pending.isEmpty {
            let generator = compatibility ? nil:AVAssetImageGenerator(asset:AVURLAsset(url:movie))
            generator?.appliesPreferredTrackTransform = true
            generator?.maximumSize = CGSize(width:1280,height:1280)
            generator?.requestedTimeToleranceBefore = .zero
            generator?.requestedTimeToleranceAfter = .zero
            for i in pending {
                let note = s.notes[i]
                do {
                    try autoreleasepool {
                        let data = try Shot.render(note, movie:movie, generator:generator)
                        let path = folder.appendingPathComponent(note.imageName)
                        try check(shots)
                        try check(path)
                        try data.write(to:path,options:.atomic)
                    }
                    s.notes[i].shot = note.imageName
                    stale.remove(note.id)
                } catch { continue }
            }
            guard try snapshot() == original else { throw Issue("审片文件已被外部修改，保留本次截图") }
            try commit(s,stale:stale)
        }
        return Saved(ids:s.notes.filter{$0.shot != nil}.map(\.id),missing:s.notes.filter{$0.shot == nil}.map(\.id))
    }
    private func makeMarkdown(_ notes: [Note]) -> String {
        let pending = notes.filter(\.isPending)
        var lines = ["# 视频审片修改意见："+recordName,"",
                     "- 帧率：\u{60}\(String(format:"%g",fps)) fps\u{60}",
                     "- 待改条数：\(pending.count)","","---",""]
        for n in pending.sorted(by:{($0.seconds,$0.id)<($1.seconds,$1.id)}) {
            let mark = n.mark
            var box = "x=\(mark.x), y=\(mark.y)"
            if let w=mark.w, let h=mark.h { box += ", w=\(w), h=\(h)" }
            let times = n.time + (n.endTime.map { " → " + $0 } ?? "")
            let frames = String(n.frame) + (n.endFrame.map { "–\($0)" } ?? "")
            lines += ["## #\(n.id) [\(times) · 第 \(frames) 帧] \(n.kind)",
                      "- **修改意见**：\(n.text)","- **画面位置（归一化 0~1）**：\u{60}\(box)\u{60}"]
            if let t=n.transcript?.text { lines.append("- **当时口播**："+t) }
            if let path=n.shot { lines.append("- **标注截图**：\u{60}"+path+"\u{60}") }
            lines.append("")
        }
        return lines.joined(separator:"\n")
    }
    public func text() throws -> String {
        // A document written by older versions can have completed notes in REVIEW.md.
        guard let data=try read(json) else { throw Issue("请先添加批注") }
        let doc = try JSONDecoder().decode(Document.self, from:data)
        return makeMarkdown(doc.notes)
    }
    private func decodedSession(_ raw:String) throws -> Session {
        let session = try JSONDecoder().decode(Session.self,from:Data(raw.utf8))
        try validate(session)
        return session
    }
    public func pendingText(raw:String) throws -> String {
        let session = try decodedSession(raw).pendingOnly()
        return makeMarkdown(session.notes)
    }
    public func thumbnail(id:Int) throws -> String {
        "data:image/jpeg;base64," + (try thumbnailBytes(id:id,maxSize:260)).base64EncodedString()
    }
    public func reference(at url:URL) throws -> ReviewReference {
        let dir=url.standardizedFileURL
        guard dir.isFileURL, dir.pathExtension.lowercased()=="review" else {throw Issue("请选择旧版 .review 文件夹")}
        try check(dir)
        let path=dir.resolvingSymlinksInPath().path
        guard path != folder.standardizedFileURL.resolvingSymlinksInPath().path else {throw Issue("请选择其他版本的审片记录")}
        guard let data=try read(dir.appendingPathComponent("notes.json")) else {throw Issue("旧版批注暂时不可用")}
        let doc=try JSONDecoder().decode(Document.self,from:data)
        guard doc.schemaVersion==1, doc.fps>0, !doc.video.isEmpty, !doc.video.contains("/"),
              ![".",".."].contains(doc.video) else {throw Issue("无法识别这份旧版记录")}
        try validate(Session(notes:doc.notes))
        let source=ReviewStore(movie:dir.deletingLastPathComponent().appendingPathComponent(doc.video),fps:doc.fps,output:dir)
        // Keep local paths out of the new sidecar. Identical note numbers in different cuts are independent.
        let key=Data(SHA256.hash(data:Data((path+"\n"+doc.video).utf8))).base64EncodedString()
        let notes=doc.notes.map(CardNote.init).sorted{($0.seconds,$0.id)<($1.seconds,$1.id)}
        return ReviewReference(name:doc.video,key:key,notes:notes,source:source)
    }
    func thumbnailBytes(id:Int,maxSize:Int) throws -> Data {
        guard id > 0 else { throw Issue("无效编号") }
        try check(folder)
        try check(shots)
        let url=shots.appendingPathComponent("\(id).jpg")
        try check(url)
        return try Shot.thumbnail(url,maxSize:maxSize)
    }
    public func export(to parent:URL, raw:String, compatibility:Bool=false, refreshShots:Set<Int> = []) throws -> URL {
        let pending = try decodedSession(raw).pendingOnly()
        return try writeCopy(to:parent, session:pending, compatibility:compatibility, refreshShots:refreshShots,backup:false)
    }
    public func backup(to parent:URL, raw:String, compatibility:Bool=false, refreshShots:Set<Int> = []) throws -> URL {
        let full = try decodedSession(raw)
        return try writeCopy(to:parent, session:full, compatibility:compatibility, refreshShots:refreshShots,backup:true)
    }
    private func writeCopy(to parent:URL, session:Session, compatibility:Bool, refreshShots:Set<Int>,backup:Bool) throws -> URL {
        let dest = ReviewStore(movie:parent.appendingPathComponent(movie.lastPathComponent), fps:fps)
        guard !files.fileExists(atPath:dest.folder.path) else { throw Issue("此文件夹中已有同名审片记录，请另选目录") }
        try check(folder)
        try check(shots)
        try files.createDirectory(at:dest.folder,withIntermediateDirectories:false)
        let export = ReviewStore(movie:movie, fps:fps, output:dest.folder)
        _ = try export.load()
        try files.createDirectory(at:export.shots,withIntermediateDirectories:false)
        let stale=refreshShots.union(state.pendingShots ?? [])
        for n in session.notes where n.shot == n.imageName && !stale.contains(n.id) {
            let src=folder.appendingPathComponent(n.imageName)
            // Treat an unreadable source as missing. saveSession commits text and
            // private drafts before trying to regenerate unavailable frames.
            if hasShot(src),let bytes=try? read(src) {
                try bytes.write(to:export.folder.appendingPathComponent(n.imageName),options:.withoutOverwriting)
            }
        }
        let saved = try export.saveSession(session,compatibility:compatibility,refreshShots:[])
        if !saved.missing.isEmpty { throw Issue(backup ? "记录和草稿已备份，部分截图未生成" : "已导出待改意见，部分截图未生成") }
        return export.folder
    }
    private init(movie:URL,fps:Double,output:URL) {
        self.movie=movie
        self.fps=fps
        self.folder=output
        self.recordName=movie.lastPathComponent
    }
}
