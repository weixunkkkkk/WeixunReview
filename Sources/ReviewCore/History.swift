import Foundation
import Darwin
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

public struct FileStamp:Codable,Equatable {
    public let size:Int64
    let changed:Date
    let inode:UInt64
    let volume:UInt64
    public static func ==(left:FileStamp,right:FileStamp) -> Bool {
        left.size==right.size && left.inode==right.inode && left.volume==right.volume
          && abs(left.changed.timeIntervalSince(right.changed))<0.000001
    }
    public static func read(_ url:URL) -> FileStamp? {
        // Only regular-file identity and mtime are needed. Do not read extended attributes.
        var st=stat()
        guard url.isFileURL, url.path.withCString({ Darwin.lstat($0,&st) })==0,
              (st.st_mode & S_IFMT)==S_IFREG else{return nil}
        let mtime=Date(timeIntervalSince1970:Double(st.st_mtimespec.tv_sec)+Double(st.st_mtimespec.tv_nsec)/1e9)
        return FileStamp(size:st.st_size,changed:mtime,inode:UInt64(st.st_ino),volume:UInt64(UInt32(bitPattern:st.st_dev)))
    }
}

public struct CardNote: Codable {
    public let id:Int
    public let time,kind,text,status:String
    public let endTime:String?
    public let seconds:Double
    public let caption:String
    public let shot:Bool
    init(_ n:Note) {
        id=n.id;time=n.time;endTime=n.endTime;seconds=n.seconds;kind=n.kind;text=n.text;status=n.status
        caption=n.transcript?.text ?? "";shot=n.shot==n.imageName
    }
}

public struct HistoryItem:Codable {
    public let id:UUID
    public let name:String
    public let folder:URL
    public var video:URL
    public var subtitle:URL?
    public var stamp:FileStamp?
    public var time:Double=0
    public var duration:Double=0
    public var fps:Double
    public var width=0
    public var height=0
    public var lastSeen=Date()
    public var removed=false
    public var notes=[CardNote]()
    public var hasDraft=false
    public var shareURL:URL { URL(string:"weixunreview://item/"+id.uuidString)! }
    public var playable:Bool {
        guard !removed else {return false}
        return stamp != nil && FileStamp.read(video)==stamp
    }
    public init(store:ReviewStore) {
        id=UUID()
        name=store.recordName
        folder=store.folder
        video=store.movie
        stamp=FileStamp.read(store.movie)
        fps=store.fps
    }
    public mutating func update(_ session:String, readyShots:[Int]?=nil, matching media:(duration:Double,fps:Double)?=nil) throws {
        var state=try JSONDecoder().decode(Session.self,from:Data(session.utf8))
        if let media {
            // Imported records may have no known duration. Check the actual interval ends,
            // including legacy indexes where only the formatted end time was cached.
            let last=state.notes.map{$0.endSeconds ?? $0.seconds}.max() ?? 0
            guard (duration==0 || abs(media.duration-duration)<0.15),
                  last<=media.duration+0.03,abs(media.fps-fps)<0.12 else {
                throw Issue("所选视频与原记录的时长或帧率不匹配，未更改关联")
            }
        }
        if let readyShots {
            let ready=Set(readyShots)
            for i in state.notes.indices {
                let n=state.notes[i]
                state.notes[i].shot=ready.contains(n.id) ? n.imageName:nil
            }
        }
        notes=state.notes.map(CardNote.init).sorted{($0.seconds,$0.id)<($1.seconds,$1.id)}
        hasDraft=state.draft != nil || state.editDraft != nil
    }
    public func verifyForTrash() throws {
        guard playable, video.isFileURL,
              ["mp4","mov","m4v","mkv","webm","avi","mxf"].contains(video.pathExtension.lowercased()),
              let stamp,stamp.size>0 else { throw Issue("原文件已变化或不可访问，请先重新关联视频") }
        guard video.standardizedFileURL.resolvingSymlinksInPath() != folder.standardizedFileURL.resolvingSymlinksInPath() else {throw Issue("无效的清理目标")}
        if !notes.isEmpty || hasDraft {
            let store=ReviewStore(movie:video,fps:fps,linked:self)
            var onDisk=self
            try onDisk.update(store.load())
            guard Set(notes.map(\.id)).isSubset(of:Set(onDisk.notes.map(\.id))),!hasDraft || onDisk.hasDraft else {
                throw Issue("部分记录没有在磁盘上找到，已取消清理")
            }
        }
    }
    public func payload(available:Bool?=nil) -> [String:Any] {
        let size=ByteCountFormatter.string(fromByteCount:stamp?.size ?? 0,countStyle:.file)
        let fmt=DateFormatter()
        fmt.dateFormat="yyyy.MM.dd  HH:mm"
        return ["id":id.uuidString,"name":name,"path":video.path,"live":available ?? (stamp != nil && !removed),"removed":removed,
                "folder":folder.path,"saved":fmt.string(from:lastSeen),"size":size,"time":time,
                "duration":duration,"width":width,"height":height,"pending":notes.filter{$0.status != "done"}.count,
                "total":notes.count,"draft":hasDraft]
    }
}
/// The library is a small index. Source videos always stay at their original URLs.
public final class ReviewLibrary {
    public let root:URL
    private var file:URL { root.appendingPathComponent("history.json") }
    private var index=[HistoryItem]()
    private var indexStamp:FileStamp?
    private var loaded=false
    public init(root:URL) {self.root=root}
    private func open() throws {
        if loaded{return}
        if FileManager.default.fileExists(atPath:file.path){
            guard let stamp=FileStamp.read(file) else{throw Issue("历史索引文件类型异常，已停止读取")}
            let data=try Data(contentsOf:file)
            let records=try JSONDecoder().decode([HistoryItem].self,from:data)
            guard records.allSatisfy({$0.video.isFileURL && $0.folder.isFileURL && $0.folder.pathExtension=="review"}),
                  Set(records.map(\.id)).count==records.count else{throw Issue("历史索引格式异常，保留了原文件")}
            index=records
            indexStamp=stamp
        }
        loaded=true
    }
    /// On return to the library, read a concurrently changed index without
    /// merging stale in-memory entries or undoing another window's deletions.
    public func refreshForHome() throws {
        guard loaded,FileStamp.read(file) != indexStamp else{return}
        let updated=ReviewLibrary(root:root)
        try updated.open()
        index=updated.index
        indexStamp=updated.indexStamp
    }
    public func items() throws -> [HistoryItem] {
        try open()
        return index.sorted{$0.lastSeen>$1.lastSeen}
    }
    public func item(_ id:UUID)throws->HistoryItem{
        try open()
        guard let e=index.first(where:{$0.id==id}) else{throw Issue("本机找不到该审片记录")}
        return e
    }
    // A moved movie can have several review folders. A card or deep link always
    // identifies one of those folders, even when another entry was saved later.
    public func find(_ movie:URL, selected:HistoryItem?=nil, relinking:Bool=false)throws->HistoryItem? {
        try open()
        let path=movie.standardizedFileURL.path
        if let selected {
            let current=try item(selected.id)
            guard current.folder==selected.folder,current.video==selected.video,
                  current.stamp==selected.stamp,current.removed==selected.removed,
                  relinking || current.video.standardizedFileURL.path==path else {
                throw Issue("关联已变更，请重新打开记录")
            }
            if relinking && index.contains(where:{$0.id != current.id && $0.video.standardizedFileURL.path==path}) {
                throw Issue("所选视频已关联其他记录")
            }
            return current
        }
        guard !relinking else {throw Issue("请选择需要重新关联的记录")}
        let matches=index.filter{$0.video.standardizedFileURL.path==path}
        guard matches.count<=1 else {throw Issue("此视频关联了多份审片记录，请从首页选择要打开的记录")}
        return matches.first
    }
    // Recheck on the serial storage queue immediately before committing. Never
    // recreate an entry removed while its movie or review folder was loading.
    public func saveOpened(_ entry:HistoryItem, replacing original:HistoryItem?, relinking:Bool=false) throws {
        let current=try find(entry.video,selected:original,relinking:relinking)
        guard current?.id==original?.id,
              original==nil || (entry.id==original?.id && entry.folder==original?.folder) else {
            throw Issue("审片记录已变化，请从首页重新打开")
        }
        try put(entry)
    }
    public func put(_ item:HistoryItem)throws{
        try open()
        var next=index.filter{$0.id != item.id}
        guard !next.contains(where:{$0.folder.standardizedFileURL.path==item.folder.standardizedFileURL.path})
        else { throw Issue("这个文件夹已关联其他审片记录，请从首页打开原记录") }
        next.append(item)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        try commit(next)
    }
    public func verifyIndexUnchanged() throws {
        try open()
        guard FileStamp.read(file)==indexStamp else{throw Issue("历史索引已变化，请重新启动审片台后再试")}
    }
    private func commit(_ next:[HistoryItem])throws{
        let data=try JSONEncoder().encode(next)
        try verifyIndexUnchanged()
        try data.write(to:file,options:.atomic)
        index=next
        indexStamp=FileStamp.read(file)
    }
    /// Forget only the selected index entries. No source path is opened, even for offline records.
    public func removeRecords(_ ids:Set<UUID>) throws -> [HistoryItem] {
        guard !ids.isEmpty else{throw Issue("请先选择审片记录")}
        guard (try? FileManager.default.destinationOfSymbolicLink(atPath:root.path)) == nil else {
            throw Issue("历史索引目录为符号链接，已取消删除")
        }
        try open()
        let removed=index.filter{ids.contains($0.id)}
        guard indexStamp != nil, removed.count==ids.count else{throw Issue("部分审片记录已不存在，请重新选择")}
        try commit(index.filter{!ids.contains($0.id)})
        for entry in removed {discardPoster(entry.id)}
        return removed
    }
    // A slow preview job can finish after a record is removed. Call on the storage queue.
    public func discardPosterIfRemoved(_ id:UUID) throws {
        try open()
        guard !index.contains(where:{$0.id==id}), let indexStamp, indexStamp==FileStamp.read(file) else{return}
        discardPoster(id)
    }
    private func discardPoster(_ id:UUID) {
        let poster=root.appendingPathComponent(id.uuidString+".jpg")
        // Never recursively remove a directory, or follow a link to a different file.
        if FileStamp.read(poster) != nil { _=Darwin.unlink(poster.path) }
    }
    public func importFolder(_ path:URL) throws -> HistoryItem {
        let dir=path.standardizedFileURL
        try open()
        guard dir.isFileURL,dir.pathExtension=="review" else{throw Issue("请选择 .review 文件夹")}
        let file=dir.appendingPathComponent("notes.json")
        guard let dataSize=FileStamp.read(file)?.size,dataSize<64*1024*1024 else{throw Issue("没有找到有效的 notes.json")}
        let doc=try JSONDecoder().decode(Document.self,from:Data(contentsOf:file))
        guard !doc.video.isEmpty,doc.video==URL(fileURLWithPath:doc.video).lastPathComponent,
              !doc.video.contains("/"),doc.video != "..",doc.fps>0 else{throw Issue("无法识别原视频文件名或帧率")}
        let original=dir.deletingLastPathComponent().appendingPathComponent(doc.video)
        let existing=index.first{$0.folder.standardizedFileURL.path==dir.path}
        let s=ReviewStore(movie:existing?.video ?? original,fps:doc.fps,linked:existing)
        guard s.folder.standardizedFileURL.path==dir.path else{throw Issue("请保留与原视频同名的 .review 文件夹")}
        var entry=existing ?? HistoryItem(store:s)
        try entry.update(s.load())
        if existing==nil {entry.lastSeen=ISO8601DateFormatter().date(from:doc.savedAt) ?? Date()}
        try put(entry)
        return entry
    }
    // The home screen only reads small local covers. Opening an old record's source
    // folder here can trigger macOS access prompts for an unrelated disk.
    public static func cachedPoster(_ e:HistoryItem, root:URL) -> String {
        let path=root.appendingPathComponent(e.id.uuidString+".jpg")
        guard let size=FileStamp.read(path)?.size, size>0, size<512*1024,
              let data=try? Data(contentsOf:path) else{return ""}
        return "data:image/jpeg;base64,"+data.base64EncodedString()
    }
    public static func preparePoster(_ e:HistoryItem, root:URL, compatibility:Bool=false) throws {
        let path=root.appendingPathComponent(e.id.uuidString+".jpg")
        if FileStamp.read(path) != nil {return}
        if let note=e.notes.first(where:{$0.shot}),
           let bytes=try? ReviewStore(movie:e.video,fps:e.fps,linked:e).thumbnailBytes(id:note.id,maxSize:440) {
            try bytes.write(to:path,options:.atomic)
            return
        }
        guard e.playable else {return}
        var first:CGImage?
        if !compatibility {
            let gen=AVAssetImageGenerator(asset:AVURLAsset(url:e.video))
            gen.appliesPreferredTrackTransform=true
            gen.maximumSize=CGSize(width:440,height:270)
            first=try? gen.copyCGImage(at:.zero,actualTime:nil)
        }
        let frame=try first ?? MediaReader.still(e.video,seconds:0,maximum:440)
        let data=try Shot.jpeg(frame,quality:0.72)
        try data.write(to:path,options:.atomic)
    }
    public static func shot(_ e:HistoryItem,number:Int) throws ->String {
        guard e.notes.contains(where:{$0.id==number && $0.shot}) else{throw Issue("没有对应的截图")}
        let url=e.folder.appendingPathComponent("shots/\(number).jpg")
        guard let size=FileStamp.read(url)?.size,size<16*1024*1024 else{throw Issue("原截图不可用")}
        return "data:image/jpeg;base64,"+(try Data(contentsOf:url)).base64EncodedString()
    }
}
