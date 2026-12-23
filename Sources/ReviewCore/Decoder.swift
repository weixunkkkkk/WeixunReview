import Foundation
import AVFoundation
import CoreImage
import Darwin

/// This is the only boundary with the optional decoder. Both the code and its
/// dependencies are inside the signed app. Never search the shell's PATH.
private struct DecoderAPI {
    typealias Open = @convention(c) (UnsafePointer<CChar>, Int32, UnsafeMutablePointer<Double>) -> OpaquePointer?
    typealias Seek = @convention(c) (OpaquePointer, Double, Int32) -> Int32
    typealias Read = @convention(c) (OpaquePointer, UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32
    typealias Close = @convention(c) (OpaquePointer) -> Void
    let open:Open, seek:Seek, read:Read, close:Close
    static let shared = Result { try DecoderAPI() }

    private init() throws {
        let missing=Issue("备用解码组件不可用，请重新安装完整的微醺审片台。")
        guard let path=Bundle.main.privateFrameworksURL?.appendingPathComponent("ReviewDecoder.dylib"),
              let handle=dlopen(path.path, RTLD_NOW | RTLD_LOCAL) else { throw missing }
        func symbol<T>(_ name:String, as type:T.Type) throws -> T {
            guard let ptr=dlsym(handle,name) else { throw missing }
            return unsafeBitCast(ptr,to:type)
        }
        open=try symbol("wr_open",as:Open.self)
        seek=try symbol("wr_seek",as:Seek.self)
        read=try symbol("wr_read",as:Read.self)
        close=try symbol("wr_close",as:Close.self)
    }
}

/// Each instance belongs to one serial decoder queue. No singleton owns a file,
/// decoded frame, resampler or pixel buffer pool.
public final class MediaReader {
    public enum Track:Int32 {case video=0, audio=1, still=2, software=3}
    public let width:Int, height:Int, duration:Double, fps:Double, hasAudio:Bool
    private let decoder:DecoderAPI
    private let handle:OpaquePointer
    public init(_ url:URL, _ track:Track) throws {
        guard url.isFileURL else{throw Issue("请使用本地视频文件")}
        let bridge=try DecoderAPI.shared.get()
        var metadata=[Double](repeating:0,count:5)
        guard let ptr=bridge.open(url.path,track.rawValue,&metadata) else {
            throw Issue(track == .audio ? "无法解码这个文件的音频轨道" : "无法读取视频，请检查文件是否完整及编码是否受支持。")
        }
        decoder=bridge
        handle=ptr
        width=Int(metadata[0]); height=Int(metadata[1])
        fps=metadata[2]; duration=metadata[3]; hasAudio=metadata[4]>0
    }
    deinit { decoder.close(handle) }
    public func seek(to t:Double,quick:Bool=false) throws {
        guard decoder.seek(handle,t,quick ? 1:0)==0 else{throw Issue("无法跳转到指定时间")}
    }
    public func next(whileActive keepGoing:()->Bool = {true}) throws -> CMSampleBuffer? {
        while keepGoing() {
            var raw:UnsafeMutableRawPointer?
            switch decoder.read(handle,&raw) {
            case 0: return nil
            case 2: continue
            case 1:
                guard let raw else{throw Issue("解码未返回画面或声音")}
                return Unmanaged<CMSampleBuffer>.fromOpaque(raw).takeRetainedValue()
            default: throw Issue("解码中断，请检查视频文件")
            }
        }
        throw CancellationError()
    }

    static func still(_ url:URL,seconds:Double,maximum:Int) throws -> CGImage {
        let source=try MediaReader(url,.still)
        if seconds>0 { try source.seek(to:seconds) }
        guard let sample=try source.next(), let buffer=CMSampleBufferGetImageBuffer(sample) else {
            throw Issue("指定时间没有可用画面")
        }
        let original=CIImage(cvPixelBuffer:buffer)
        let factor=min(1,CGFloat(maximum)/max(original.extent.width,original.extent.height))
        let image=original.transformed(by:CGAffineTransform(scaleX:factor,y:factor))
        let context=CIContext(options:[.cacheIntermediates:false,.useSoftwareRenderer:true])
        guard let frame=context.createCGImage(image,from:image.extent.integral) else { throw Issue("提取视频画面失败") }
        return frame
    }
}
