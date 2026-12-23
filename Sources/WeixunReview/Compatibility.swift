import AVFoundation
import ReviewCore

/// Establish that the fallback can produce a real frame before switching away
/// from the old movie. Ownership of the two readers passes to the feed queue.
final class CompatibilitySource {
    let video:MediaReader
    let audio:MediaReader?
    var first:CMSampleBuffer?
    init(_ url:URL) throws {
        func opened(_ track:MediaReader.Track) throws -> (MediaReader,CMSampleBuffer) {
            let r=try MediaReader(url,track)
            guard let frame=try r.next(), CMSampleBufferGetImageBuffer(frame) != nil else {throw Issue("无法解码首帧")}
            return (r,frame)
        }
        let prepared: (MediaReader,CMSampleBuffer)
        do {prepared=try opened(.video)} catch {prepared=try opened(.software)}
        video=prepared.0
        first=prepared.1
        audio=video.hasAudio ? try MediaReader(url,.audio):nil
    }
}

/// Both renderers follow the same Core Media clock. A serial producer has at
/// most one scheduled refill per run. Seeks invalidate queued work immediately.
final class CompatibilityFeed {
    private let queue=DispatchQueue(label:"studio.weixun.review.decode",qos:.userInitiated)
    private let lock=NSLock()
    private var generation=0, runID=0
    private let source:CompatibilitySource
    let clock:AVSampleBufferRenderSynchronizer
    let output:AVSampleBufferVideoRenderer
    let sound:AVSampleBufferAudioRenderer?
    private var videoUntil=0.0, audioUntil=0.0
    private var pendingAudio:Double?
    private var videoEOF=false, audioEOF=false
    #if REVIEW_QA
    private(set) var frameCount=0, audioSamples=0, hasSignal=false, maxLead=0.0
    private(set) var lateEnqueues=0, minLead=Double.infinity
    func barriers() async {
        await withCheckedContinuation { (c:CheckedContinuation<Void,Never>) in
            queue.async { c.resume() }
        }
    }
    #endif

    init(source:CompatibilitySource, layer:AVSampleBufferDisplayLayer, muted:Bool) {
        self.source=source
        clock=AVSampleBufferRenderSynchronizer()
        clock.delaysRateChangeUntilHasSufficientMediaData=false
        output=layer.sampleBufferRenderer
        sound=source.audio==nil ? nil:AVSampleBufferAudioRenderer()
        if let sound {
            sound.isMuted=muted
            sound.audioTimePitchAlgorithm = .timeDomain
            clock.addRenderer(sound)
        }
        clock.addRenderer(output)
    }
    private func valid(_ id:Int)->Bool {lock.withLock{generation==id}}
    private func running(_ id:Int)->Bool {lock.withLock{runID==id}}
    private func invalidate()->Int {
        lock.withLock {generation+=1;runID+=1;return generation}
    }
    func stop() {
        _=invalidate()
        clock.rate=0
        queue.async { [self] in
            sound?.flush()
            output.flush(removingDisplayedImage:true,completionHandler:nil)
        }
    }
    func pause() {
        lock.withLock {runID+=1}
        clock.rate=0
    }
    private func enqueueVideo(_ sample:CMSampleBuffer) {
        output.enqueue(sample)
        videoUntil=CMSampleBufferGetPresentationTimeStamp(sample).seconds
        #if REVIEW_QA
        frameCount+=1
        #endif
    }
    func seek(_ t:Double,preview:Bool,done:@escaping (Result<Double,Error>)->Void) {
        let id=invalidate()
        clock.setRate(0,time:CMTime(seconds:t,preferredTimescale:600000))
        queue.async { [self] in
            let result=Result<Double,Error> {
                guard valid(id) else{throw CancellationError()}
                sound?.flush()
                output.flush()
                videoEOF=false
                audioEOF=source.audio==nil
                let frame:CMSampleBuffer
                if t==0, let first=source.first {
                    frame=first
                } else {
                    try source.video.seek(to:t,quick:preview)
                    guard let next=try source.video.next(whileActive:{self.valid(id)}) else{throw Issue("此处没有可显示的画面")}
                    frame=next
                }
                source.first=nil
                guard valid(id) else{throw CancellationError()}
                enqueueVideo(frame)
                let actual=preview ? max(0,videoUntil):t
                pendingAudio=actual
                audioUntil=actual
                return actual
            }
            DispatchQueue.main.async {done(result)}
        }
    }
    func play(_ rate:Float,error:@escaping (Error)->Void) {
        let (id,run)=lock.withLock {runID+=1;return (generation,runID)}
        queue.async { [weak self] in self?.pump(id,run,initialRate:rate,error:error) }
    }
    private func pump(_ id:Int,_ run:Int,initialRate:Float?,error:@escaping (Error)->Void) {
        guard running(run) else{return}
        do {
            try autoreleasepool {
                let now=max(0,clock.currentTime().seconds)
                if let sound, let audio=source.audio {
                    if let at=pendingAudio {
                        try audio.seek(to:at)
                        pendingAudio=nil
                    }
                    while running(run) && !audioEOF && sound.isReadyForMoreMediaData && audioUntil < now+0.18 {
                        guard let pcm=try audio.next(whileActive:{self.valid(id)}) else{audioEOF=true;break}
                        guard valid(id) else{return}
                        audioUntil=CMSampleBufferGetPresentationTimeStamp(pcm).seconds+CMSampleBufferGetDuration(pcm).seconds
                        #if REVIEW_QA
                        audioSamples+=CMSampleBufferGetNumSamples(pcm)
                        if !hasSignal,let block=CMSampleBufferGetDataBuffer(pcm) {
                            var data=[UInt8](repeating:0,count:min(2048,CMBlockBufferGetDataLength(block)))
                            let length=data.count
                            CMBlockBufferCopyDataBytes(block,atOffset:0,dataLength:length,destination:&data)
                            hasSignal=data.contains(where:{$0>0})
                        }
                        #endif
                        sound.enqueue(pcm)
                    }
                    if let failure=sound.error {throw failure}
                }
                // Bound decoded frames by playback lead and renderer readiness.
                let lead=(source.video.width>=3200 ? 2.0:4.0)/source.video.fps
                while running(run) && !videoEOF && output.isReadyForMoreMediaData && videoUntil < now+lead-0.0001 {
                    guard let frame=try source.video.next(whileActive:{self.valid(id)}) else{videoEOF=true;break}
                    guard valid(id) else{return}
                    enqueueVideo(frame)
                    #if REVIEW_QA
                    maxLead=max(maxLead,videoUntil-now)
                    let remaining=videoUntil-clock.currentTime().seconds
                    minLead=min(minLead,remaining)
                    if remaining<0 {lateEnqueues+=1}
                    #endif
                }
                if let failure=output.error {throw failure}
                if let initialRate {
                    DispatchQueue.main.async { [weak self] in
                        guard let self,self.running(run) else{return}
                        self.clock.rate=initialRate
                    }
                }
            }
            guard running(run), !(audioEOF && videoEOF) else{return}
            let fps=source.video.fps
            let speed=max(0.5,Double(initialRate ?? clock.rate))
            let step=min(0.04,max(0.004,0.85/(fps*speed)))
            queue.asyncAfter(deadline:.now()+step) { [weak self] in
                self?.pump(id,run,initialRate:nil,error:error)
            }
        }catch let failure{
            DispatchQueue.main.async { [weak self] in
                if self?.running(run)==true {error(failure)}
            }
        }
    }
}

@MainActor final class CompatibilityPlayback {
    let layer=AVSampleBufferDisplayLayer()
    let feed:CompatibilityFeed
    private var observer:Any?
    private var stopped=false
    var time:Double {
        let result=feed.clock.currentTime().seconds
        return result.isFinite ? max(0,result):0
    }
    init(_ source:CompatibilitySource,muted:Bool,tick:@escaping (Double)->Void) {
        layer.videoGravity = .resizeAspect
        layer.actions=["position":NSNull(),"bounds":NSNull(),"frame":NSNull(),"hidden":NSNull()]
        feed=CompatibilityFeed(source:source,layer:layer,muted:muted)
        observer=feed.clock.addPeriodicTimeObserver(forInterval:clockInterval(fps:source.video.fps),queue:.main) { t in
            if t.isNumeric {tick(t.seconds)}
        }
    }
    func stop() {
        guard !stopped else{return}
        stopped=true
        if let observer {feed.clock.removeTimeObserver(observer)}
        observer=nil
        feed.stop()
        layer.removeFromSuperlayer()
    }
}
