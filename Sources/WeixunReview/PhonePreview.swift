import AVFoundation
import ReviewCore

/// One temporary preview per sharing session. The original movie remains the
/// source of truth for timecodes, annotations and exported screenshots.
@MainActor final class PhonePreview {
    private var active:(directory:URL, task:Task<URL,Error>)?

    func cancel() {
        guard let job=active else{return}
        active=nil
        job.task.cancel()
        try? FileManager.default.removeItem(at:job.directory)
    }

    func make(from url:URL, progress:@escaping @MainActor (Double) -> Void = { _ in }) async throws -> URL {
        cancel()
        try Task.checkCancellation()
        guard url.isFileURL,FileStamp.read(url) != nil else {throw Issue("请选择可读取的本地视频")}
        let fm=FileManager.default
        let directory=fm.temporaryDirectory.appendingPathComponent("review-phone-"+UUID().uuidString,isDirectory:true)
        do {
            try fm.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        } catch {throw Issue("无法创建手机预览，请检查本机可用空间")}
        let task=Task {
            try await Self.render(url,in:directory) { [weak self] value in
                guard let job=self?.active,job.directory==directory,!job.task.isCancelled else{return}
                progress(value)
            }
        }
        active=(directory,task)
        progress(0)
        do {
            let output=try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {task.cancel()}
            guard active?.directory==directory,!task.isCancelled,!Task.isCancelled else{throw CancellationError()}
            progress(1)
            return output
        } catch {
            // An older export may finish after a new share has already started.
            if active?.directory==directory {active=nil}
            try? fm.removeItem(at:directory)
            if task.isCancelled || Task.isCancelled {throw CancellationError()}
            if let issue=error as? Issue {throw issue}
            if (error as NSError).code==AVError.diskFull.rawValue {throw Issue("本机空间不足，未生成手机预览")}
            throw Issue("无法生成手机预览，请检查视频是否完整，或改用 H.264 格式的 MP4")
        }
    }

    private static func render(_ url:URL,in directory:URL,
                               progress:@escaping @MainActor (Double) -> Void) async throws -> URL {
        try Task.checkCancellation()
        let source=AVURLAsset(url:url,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true])
        guard try await source.load(.isExportable),
              let video=try await source.loadTracks(withMediaType:.video).first,
              let export=AVAssetExportSession(asset:source,presetName:AVAssetExportPreset1280x720),
              export.supportedFileTypes.contains(.mp4) else {
            throw Issue("此视频不支持系统转码，请使用 H.264 格式的 MP4 审片")
        }
        let stamp=FileStamp.read(url)
        let output=directory.appendingPathComponent("preview.mp4")
        export.directoryForTemporaryFiles=directory
        export.shouldOptimizeForNetworkUse=true
        export.metadata=[]
        export.metadataItemFilter = .forSharing()
        try Task.checkCancellation()
        do {
            // AVAssetExportSession.progress also works on macOS 14. Reserve
            // 100% until the movie and audio checks below have passed.
            let monitor=Task { @MainActor in
                while !Task.isCancelled {
                    try await Task.sleep(nanoseconds:350_000_000)
                    try Task.checkCancellation()
                    let value=Double(export.progress)
                    if value.isFinite {progress(min(0.99,max(0,value)))}
                }
            }
            defer {monitor.cancel()}
            try await export.export(to:output,as:.mp4)
        }
        try Task.checkCancellation()

        let preview=AVURLAsset(url:output,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true])
        guard let track=try await preview.loadTracks(withMediaType:.video).first,
              let format=try await track.load(.formatDescriptions).first,
              CMFormatDescriptionGetMediaSubType(format)==kCMVideoCodecType_H264 else {
            throw Issue("预览视频编码异常，已取消共享")
        }
        if !(try await source.loadTracks(withMediaType:.audio)).isEmpty {
            guard let audio=try await preview.loadTracks(withMediaType:.audio).first,
                  let format=try await audio.load(.formatDescriptions).first,
                  CMFormatDescriptionGetMediaSubType(format)==kAudioFormatMPEG4AAC else {
                throw Issue("预览音轨异常，已取消共享")
            }
        }
        func aspect(_ track:AVAssetTrack) async throws -> CGFloat {
            let (size,transform)=try await track.load(.naturalSize,.preferredTransform)
            let frame=CGRect(origin:.zero,size:size).applying(transform)
            return frame.width/frame.height
        }
        let fps=Double(try await video.load(.nominalFrameRate))
        let seconds=try await source.load(.duration).seconds
        let aspectRatio=try await aspect(video)
        guard stamp != nil,stamp==FileStamp.read(url),
              abs(try await preview.load(.duration).seconds-seconds)<=max(0.035,1/max(fps,1)),
              abs(try await aspect(track)/aspectRatio-1)<0.015 else {
            throw Issue("手机预览与原片的时间或画面不一致，已停止共享以免标注错位")
        }
        return output
    }
}
