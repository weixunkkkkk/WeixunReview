import AppKit
import AVFoundation
import ReviewCore

func clockInterval(fps:Double) -> CMTime {
    CMTime(value:1,timescale:CMTimeScale(min(60,max(30,fps.rounded()))))
}

struct MovieInfo {
    let url: URL
    enum Engine { case native(AVURLAsset), compatible(CompatibilitySource) }
    let engine: Engine
    var compatibility:Bool {if case .compatible = engine{return true};return false}
    let duration: Double
    let fps: Double
    let width: Int
    let height: Int
    var lastFrame:Double { max(0, (ceil(duration * fps - 0.001) - 1) / fps) }
    var summary: String {
        let size=FileStamp.read(url.resolvingSymlinksInPath())?.size ?? 0
        let human=ByteCountFormatter.string(fromByteCount:size,countStyle:.file)
        return String(format:"%d × %d · %.4g fps",width,height,fps)+" · "+human
            + (compatibility ? " · 兼容播放":" · 原生播放")
    }
    static func read(_ url: URL) async throws -> MovieInfo {
        do {return try await native(url)}
        catch {
            try Task.checkCancellation()
            return try await fallback(url)
        }
    }
    static func fallback(_ url:URL) async throws -> MovieInfo {
        try await Task.detached(priority:.userInitiated) {
            let s=try CompatibilitySource(url)
            let v=s.video
            return MovieInfo(url:url,engine:.compatible(s),duration:v.duration,fps:v.fps,width:v.width,height:v.height)
        }.value
    }
    private static func native(_ url:URL) async throws -> MovieInfo {
        let a=AVURLAsset(url:url,options:[AVURLAssetPreferPreciseDurationAndTimingKey:true])
        guard try await a.load(.isPlayable), let t=try await a.loadTracks(withMediaType:.video).first,
              try await t.load(.isDecodable) else {throw Issue("系统无法解码视频轨道")}
        if let audio=try await a.loadTracks(withMediaType:.audio).first, !(try await audio.load(.isDecodable)) {
            throw Issue("系统无法解码音频轨道")
        }
        // Some AVI demuxers report readyToPlay without producing any pixels.
        // Avoid this extra decoder on the normal MP4, M4V and MOV path.
        if !["mp4","mov","m4v"].contains(url.pathExtension.lowercased()) {
            let test=AVAssetImageGenerator(asset:a)
            test.maximumSize=CGSize(width:64,height:64)
            _=try await test.image(at:.zero)
        }
        let (size,matrix,rate)=try await t.load(.naturalSize,.preferredTransform,.nominalFrameRate)
        let transformed=size.applying(matrix)
        let duration=try await a.load(.duration).seconds
        let w=Int(abs(transformed.width).rounded()), h=Int(abs(transformed.height).rounded())
        guard w>0,h>0,duration.isFinite,duration>0 else { throw Issue("无法读取有效的视频尺寸或时长") }
        return MovieInfo(url:url,engine:.native(a),duration:duration,fps:rate>0 ? Double(rate):30,width:w,height:h)
    }
}

@MainActor final class Movie {
    let player=AVPlayer()
    let layer=AVPlayerLayer()
    private(set) var alternate:CompatibilityPlayback?
    var onSwitch:((MovieInfo)->Void)?
    private var switchingEngine=false
    private var failureObserver:Any?
    private var monitor:Task<Void,Never>?
    var onTime: ((Double,Bool)->Void)?
    var onError: ((String)->Void)?
    private(set) var info:MovieInfo?
    private var observer: Any?
    private var ended: Any?
    private var status:NSKeyValueObservation?
    private var desiredRate: Float=0
    private var serial=0
    private var seeking=false
    var time: Double {
        let now=alternate?.time ?? player.currentTime().seconds
        return now.isFinite ? max(0,min(now,info?.lastFrame ?? 0)) : 0
    }
    var playing: Bool { desiredRate>0 }
    func setAudio(volume:Float, muted:Bool) {
        player.volume=volume
        player.isMuted=muted
        alternate?.feed.sound?.volume=volume
        alternate?.feed.sound?.isMuted=muted
    }
    func display(in rect:CGRect) {
        layer.frame=rect
        layer.isHidden=alternate != nil
        alternate?.layer.frame=rect
    }
    init() {
        layer.player=player
        layer.videoGravity = .resizeAspect
        layer.actions=["position":NSNull(),"bounds":NSNull(),"frame":NSNull(),"hidden":NSNull()]
        player.automaticallyWaitsToMinimizeStalling=false
        player.actionAtItemEnd = .pause
        player.preventsDisplaySleepDuringVideoPlayback=true
    }
    func unload(){
        monitor?.cancel()
        monitor=nil
        switchingEngine=false
        alternate?.stop()
        alternate=nil
        if let failureObserver {NotificationCenter.default.removeObserver(failureObserver)}
        failureObserver=nil
        desiredRate=0
        serial+=1
        seeking=false
        player.pause()
        if let observer { player.removeTimeObserver(observer) }
        if let ended { NotificationCenter.default.removeObserver(ended) }
        status=nil;observer=nil;ended=nil
        player.currentItem?.cancelPendingSeeks()
        player.replaceCurrentItem(with:nil)
        info=nil;layer.isHidden=true
    }
    func load(_ meta:MovieInfo,start:Double=0) {
        unload()
        info=meta
        let asset:AVURLAsset
        switch meta.engine {
        case .compatible(let source):
            let p=CompatibilityPlayback(source,muted:player.isMuted) { [weak self,weak source] t in
                guard let self,let source,let info=self.info,case .compatible(let s)=info.engine,
                      s===source,self.playing,!self.seeking else{return}
                if t>=info.duration-0.0001 {
                    _=self.pause()
                    self.onTime?(info.lastFrame,true)
                }else{self.onTime?(self.time,false)}
            }
            alternate=p
            p.feed.sound?.volume=player.volume
            p.layer.frame=layer.frame
            layer.superlayer?.insertSublayer(p.layer,above:layer)
            seek(to:start,preview:false){_ in}
            return
        case .native(let a):asset=a
        }
        let item=AVPlayerItem(asset:asset)
        item.preferredForwardBufferDuration=2
        player.replaceCurrentItem(with:item)
        status=item.observe(\.status,options:[.new,.initial]){ [weak self] item,_ in
            guard item.status == .failed else {return}
            DispatchQueue.main.async {
                guard self?.player.currentItem === item else{return}
                self?.recover(item)
            }
        }
        failureObserver=NotificationCenter.default.addObserver(forName:.AVPlayerItemFailedToPlayToEndTime,object:item,queue:.main) { [weak self,weak item] _ in
            Task { @MainActor in if let item {self?.recover(item)} }
        }
        ended=NotificationCenter.default.addObserver(forName:.AVPlayerItemDidPlayToEndTime,object:item,queue:.main){[weak self] _ in
            Task { @MainActor in
                guard let self, self.player.currentItem === item else{return}
                self.desiredRate=0
                self.onTime?(self.time,true)
            }
        }
        // Video frames stay inside AVFoundation. Only a small clock value goes to WebKit.
        observer=player.addPeriodicTimeObserver(forInterval:clockInterval(fps:meta.fps),queue:.main){[weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.playing, !self.seeking else{return}
                self.onTime?(self.time,false)
            }
        }
        if start>0 {seek(to:start,preview:false){_ in}}
        monitor=Task { [weak self,weak item] in
            try? await Task.sleep(nanoseconds:3_000_000_000)
            guard !Task.isCancelled,let self,let item,self.player.currentItem===item,
                  !self.layer.isReadyForDisplay,!self.seeking else{return}
            // Background windows may not paint. Verify a true decode failure before switching.
            let check=AVAssetImageGenerator(asset:asset)
            check.maximumSize=CGSize(width:64,height:64)
            do { _=try await check.image(at:.zero) }
            catch { if !Task.isCancelled {self.recover(item)} }
        }
    }
    private func recover(_ item:AVPlayerItem) {
        guard player.currentItem===item,let info,!switchingEngine,alternate==nil else{return}
        switchingEngine=true
        player.pause()
        Task {
            do {
                let new=try await MovieInfo.fallback(info.url)
                guard self.player.currentItem===item else{return}
                let resume=desiredRate
                let point=time
                load(new,start:point)
                onSwitch?(new)
                if resume>0 {play(resume)}
            }catch{
                guard self.player.currentItem===item else{return}
                switchingEngine=false
                failed(error)
            }
        }
    }
    private func failed(_ error:Error){
        _=pause()
        onTime?(time,true)
        onError?(error.localizedDescription)
    }
    private func resumeCompatibility(_ p:CompatibilityPlayback) {
        p.feed.play(desiredRate){ [weak self,weak p] error in
            if let self, let p,self.alternate===p { self.failed(error) }
        }
    }
    func play(_ rate:Float) {
        guard let info else {return}
        desiredRate=rate
        if seeking {return}
        if time >= info.lastFrame-0.0001 { seek(to:0,preview:false){_ in};return }
        if let alternate {resumeCompatibility(alternate);return}
        player.playImmediately(atRate:rate)
    }
    func pause() -> Double {
        desiredRate=0
        alternate?.feed.pause()
        player.pause()
        return time
    }
    func seek(to seconds:Double, preview:Bool, completion:@escaping (Double)->Void) {
        guard let info,seconds.isFinite else{completion(0);return}
        serial+=1
        let ticket=serial
        let dest=min(info.lastFrame,max(0,seconds))
        let frameTime=(dest*info.fps).rounded()/info.fps
        let at=CMTime(seconds:min(frameTime,info.lastFrame),preferredTimescale:60000)
        let tolerance=preview ? CMTime(seconds:0.25,preferredTimescale:600) : .zero
        seeking=true
        if let alternate {
            alternate.feed.seek(at.seconds,preview:preview){ [weak self,weak alternate] result in
                guard let self,let alternate,self.serial==ticket else{completion(dest);return}
                self.seeking=false
                switch result {
                case .success(let actual):
                    if preview {alternate.feed.clock.setRate(0,time:CMTime(seconds:actual,preferredTimescale:600000))}
                    if self.desiredRate>0 {self.resumeCompatibility(alternate)}
                    completion(actual)
                case .failure(let error):
                    self.failed(error)
                    completion(self.time)
                }
            }
            return
        }
        player.pause()
        player.currentItem?.cancelPendingSeeks()
        player.seek(to:at,toleranceBefore:tolerance,toleranceAfter:tolerance){ [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.serial==ticket else {completion(dest); return}
                self.seeking=false
                if self.desiredRate>0 { self.player.playImmediately(atRate:self.desiredRate) }
                completion(self.time)
            }
        }
    }
}
