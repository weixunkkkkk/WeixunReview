import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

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
    var mark: Mark
    var transcript: Transcript?
    var shapes: [Shape]?
    var shot: String?
    var imageName: String { "shots/\(id).jpg" }
}
struct Draft: Codable {
    var text, kind: String
    var seconds: Double
    var shapes: [Shape]
}
struct Session: Codable {
    var notes = [Note]()
    var nextId = 1
    var draft: Draft?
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
    var draft: Draft?
    var shapes: [Int:[Shape]]
}
public struct Saved {
    public let ids: [Int]
    public let missing: [Int]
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
    private func validate(_ s: Session) throws {
        guard s.nextId>0, s.nextId<1_000_000_000, s.notes.allSatisfy({ $0.id > 0 && $0.id < 1_000_000_000 && $0.seconds >= 0 && $0.seconds < 1e8
            && ($0.shot == nil || $0.shot == $0.imageName) }),
            Set(s.notes.map(\.id)).count == s.notes.count else {
            throw Issue("批注编号、时间或截图路径异常，已保留原文件")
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
            let state = try decoder.decode(Details.self, from:data)
            s.nextId = state.nextId
            s.draft = state.draft
            for i in s.notes.indices { s.notes[i].shapes = state.shapes[s.notes[i].id] ?? [] }
        }
        try validate(s)
        for i in s.notes.indices {
            let path = folder.appendingPathComponent(s.notes[i].imageName)
            try check(path)
            if !files.fileExists(atPath:path.path) { s.notes[i].shot = nil }
        }
        let imageIDs = (try? files.contentsOfDirectory(atPath:shots.path))?.compactMap {
            $0.hasSuffix(".jpg") ? Int($0.dropLast(4)) : nil
        }.filter { $0 > 0 && $0 < 1_000_000_000 } ?? []
        s.nextId = max(1,s.nextId,(s.notes.map(\.id).max() ?? 0)+1,(imageIDs.max() ?? 0)+1)
        loaded = true
        return String(decoding:try encoder.encode(s),as:UTF8.self)
    }
    private func write(_ bytes: Data, to url: URL) throws {
        guard bytes != original[url] else { return }
        try check(url)
        try bytes.write(to:url,options:.atomic)
        original[url] = bytes
    }
    private func commit(_ s: Session) throws {
        let exported = s.notes.map { note -> Note in
            var n = note
            n.shapes = nil
            return n
        }
        let doc = Document(video:recordName, fps:fps, savedAt:ISO8601DateFormatter().string(from:Date()), notes:exported)
        let d = Details(nextId:s.nextId, draft:s.draft, shapes:Dictionary(uniqueKeysWithValues:s.notes.map{($0.id, $0.shapes ?? [])}))
        guard var object = try JSONSerialization.jsonObject(with:encoder.encode(doc)) as? [String:Any],
              var records=object["notes"] as? [[String:Any]] else { throw Issue("批注编码失败") }
        for i in records.indices {
            for key in ["transcript","shot"] where records[i][key] == nil { records[i][key]=NSNull() }
        }
        object["notes"]=records
        let bytes = try JSONSerialization.data(withJSONObject:object,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
        try write(try encoder.encode(d),to:details)
        try write(Data(makeMarkdown(exported).utf8),to:markdown)
        try write(bytes,to:json)
    }
    /// Commit text and strokes before starting the slower frame extraction.
    public func save(_ raw: String, compatibility:Bool=false) throws -> Saved {
        guard loaded, try snapshot() == original else { throw Issue("审片记录已在外部更改，已暂停保存。请导出副本后重新打开") }
        var s = try JSONDecoder().decode(Session.self,from:Data(raw.utf8))
        try validate(s)
        try files.createDirectory(at:shots, withIntermediateDirectories:true)
        for i in s.notes.indices {
            let path = folder.appendingPathComponent(s.notes[i].imageName)
            try check(path)
            s.notes[i].shot = files.fileExists(atPath:path.path) ? s.notes[i].imageName : nil
        }
        try commit(s)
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
                } catch { continue }
            }
            guard try snapshot() == original else { throw Issue("审片文件已被外部修改，保留本次截图") }
            try commit(s)
        }
        return Saved(ids:s.notes.filter{$0.shot != nil}.map(\.id),missing:s.notes.filter{$0.shot == nil}.map(\.id))
    }
    private func makeMarkdown(_ notes: [Note]) -> String {
        var lines = ["# 视频审片修改意见："+recordName,"",
                     "- 帧率：\u{60}\(String(format:"%g",fps)) fps\u{60}",
                     "- 待改条数：\(notes.filter{$0.status != "done"}.count) / 总计 \(notes.count)","","---",""]
        for n in notes.sorted(by:{($0.seconds,$0.id)<($1.seconds,$1.id)}) {
            let mark = n.mark
            var box = "x=\(mark.x), y=\(mark.y)"
            if let w=mark.w, let h=mark.h { box += ", w=\(w), h=\(h)" }
            lines += ["## #\(n.id) [\(n.time) · 第 \(n.frame) 帧] \(n.kind)" + (n.status == "done" ? "（已完成）" : ""),
                      "- **修改意见**：\(n.text)","- **画面位置（归一化 0~1）**：\u{60}\(box)\u{60}"]
            if let t=n.transcript?.text { lines.append("- **当时口播**："+t) }
            if let path=n.shot { lines.append("- **标注截图**：\u{60}"+path+"\u{60}") }
            lines.append("")
        }
        return lines.joined(separator:"\n")
    }
    public func text() throws -> String {
        guard let data=try read(markdown) else { throw Issue("请先添加批注") }
        return String(decoding:data,as:UTF8.self)
    }
    public func thumbnail(id:Int) throws -> String {
        "data:image/jpeg;base64," + (try thumbnailBytes(id:id,maxSize:260)).base64EncodedString()
    }
    func thumbnailBytes(id:Int,maxSize:Int) throws -> Data {
        guard id > 0 else { throw Issue("无效编号") }
        try check(folder)
        try check(shots)
        let url=shots.appendingPathComponent("\(id).jpg")
        try check(url)
        return try Shot.thumbnail(url,maxSize:maxSize)
    }
    public func export(to parent:URL, raw:String) throws -> URL {
        let dest = ReviewStore(movie:parent.appendingPathComponent(movie.lastPathComponent), fps:fps)
        guard !files.fileExists(atPath:dest.folder.path) else { throw Issue("此文件夹中已有同名审片记录，请另选目录") }
        let export = ReviewStore(movie:movie, fps:fps, output:dest.folder)
        _ = try export.load()
        let session = try JSONDecoder().decode(Session.self,from:Data(raw.utf8))
        try validate(session)
        try files.createDirectory(at:export.shots,withIntermediateDirectories:true)
        for n in session.notes {
            let src=folder.appendingPathComponent(n.imageName)
            if let bytes=try read(src) { try bytes.write(to:export.folder.appendingPathComponent(n.imageName),options:.withoutOverwriting) }
        }
        let saved = try export.save(raw)
        if !saved.missing.isEmpty { throw Issue("已导出文字，部分截图未完成") }
        return export.folder
    }
    private init(movie:URL,fps:Double,output:URL) {
        self.movie=movie
        self.fps=fps
        self.folder=output
        self.recordName=movie.lastPathComponent
    }
}
