import AppKit
import CoreImage
import CryptoKit
import ReviewCore

@MainActor final class PhoneShare {
    let server=PhoneLAN()
    let preview=PhonePreview()
    var tls:PhoneTLS?
    var timer:Task<Void,Never>?
    var exporting:Task<Void,Never>?
    var percent:Int?
    var progress:[String:Int]? {
        guard let percent,percent<100 else{return nil}
        return ["percent":percent,"elapsed":max(0,Int(Date().timeIntervalSince(started)))]
    }
    var paired=false,writing=false
    var started=Date()
    var lastContact=Date()
    #if REVIEW_QA
    var testLink=""
    #endif

    func close(){
        timer?.cancel()
        exporting?.cancel()
        server.stop()
        preview.cancel()
    }

    static func qr(_ value:String)throws->String {
        guard let filter=CIFilter(name:"CIQRCodeGenerator") else{throw Issue("无法生成本机二维码")}
        filter.setValue(Data(value.utf8),forKey:"inputMessage")
        filter.setValue("M",forKey:"inputCorrectionLevel")
        guard let image=filter.outputImage?.transformed(by:CGAffineTransform(scaleX:8,y:8)),
              let png=CIContext().pngRepresentation(of:image,format:.RGBA8,colorSpace:CGColorSpaceCreateDeviceRGB()) else{
            throw Issue("无法绘制本机二维码")
        }
        return "data:image/png;base64,"+png.base64EncodedString()
    }
}

extension ReviewApp {
    @objc func phoneSleep(_ note:Notification) { stopPhone("Mac 已锁定或休眠，手机共享已停止") }
    func stopPhone(_ message:String="",notify:Bool=true){
        guard let current=phoneShare else {return}
        phoneShare=nil
        current.close()
        if notify && scriptReady {
            web.callAsyncJavaScript("window.phoneStopped(message)",arguments:["message":message],in:nil,in:.page,completionHandler:nil)
        }
    }
    @objc func revealPhoneCertificate() {
        Task {
            do {_ = try await phoneCertificate(renew:false)}
            catch {showError(error)}
        }
    }
    // First-time setup can finish before any port opens or the QR timer starts.
    func phoneCertificate(renew:Bool) async throws -> [String:String] {
        guard !isTesting,!switching,!exiting else{throw Issue("请稍后再准备手机证书")}
        let session=project,tls:PhoneTLS
        if let active=phoneShare?.tls {tls=active}
        else {
            let address=try PhoneLAN.localAddress(loopback:false)
            tls=try await Task.detached(priority:.userInitiated){
                try PhoneTLS.load(address:address,renew:renew)
            }.value
            _=try tls.host(for:address)
        }
        guard project==session,!switching,!exiting else{throw Issue("视频已切换，请重新准备")}
        let file=try tls.publicFile(in:library.root)
        NSWorkspace.shared.activateFileViewerSelecting([file])
        return ["shortID":tls.shortID,"fingerprint":tls.fingerprint]
    }
    func startPhone(preview:Bool,renew:Bool) async throws -> [String:Any] {
        guard let movie=store?.movie,let id=currentID,!switching,!exiting,phoneShare==nil else {
            throw Issue("请在当前视频中重新开启手机审片")
        }
        let session=project, current=PhoneShare(),archive=library,testing=isTesting
        phoneShare=current
        do {
            let ip=try PhoneLAN.localAddress(loopback:testing)
            let original=try await fileTask{try archive.item(id)}
            guard original.video==movie,original.playable else{throw Issue("原视频已变化，请在首页重新确认关联")}
            try Task.checkCancellation()
            guard phoneShare===current,session==project,original.playable else{throw Issue("视频已变化，手机共享已取消")}
            let tls=try await Task.detached(priority:.userInitiated){
                try PhoneTLS.load(address:ip,renew:renew,testing:testing)
            }.value
            guard phoneShare===current,session==project,!switching,!exiting,original.playable,
                  try PhoneLAN.localAddress(loopback:testing)==ip else {throw Issue("视频或网络已变化，请重新开启")}
            current.tls=tls
            let host=try tls.host(for:ip)
            var rng=SystemRandomNumberGenerator()
            let token=(0..<32).map{_ in String(format:"%02x",UInt8.random(in:0...255,using:&rng))}.joined()
            let pin=String(format:"%06d",Int.random(in:0..<1_000_000,using:&rng))
            if preview {current.percent=0}
            let base=try await current.server.start(movie:preview ? nil:movie,token:token,identity:tls.identity(),pin:pin,host:host,loopback:testing,
                handler:{ [weak self,weak current] path,data in
                    guard let self,let current,self.phoneShare===current,self.project==session,current.paired,
                          !self.switching,!self.exiting else{return (410,Data("{}".utf8))}
                    return await self.phoneRequest(current,path:path,data:data,session:session)
                },locked:{ [weak self,weak current] in
                    guard let self,let current,self.phoneShare===current else{return}
                    self.stopPhone("配对码连续输错 5 次，已关闭共享。请重新开启")
                },paired:{ [weak self,weak current] in
                    guard let self,let current,self.phoneShare===current else{return}
                    current.paired=true
                    current.lastContact=Date()
                    self.web.evaluateJavaScript("window.phonePaired()")
                })
            guard phoneShare===current,project==session else{throw CancellationError()}
            current.started=Date()
            current.lastContact=Date()
            current.timer=Task { [weak self,weak current] in
                while !Task.isCancelled {
                    do{try await Task.sleep(nanoseconds:3_000_000_000)}catch{return}
                    guard let self,let current,self.phoneShare===current else{return}
                    let age=Date().timeIntervalSince(current.started)
                    if age >= (current.paired ? 7200:180) || (current.paired && Date().timeIntervalSince(current.lastContact)>600) {
                        self.stopPhone(current.paired ? "手机共享已到期":"二维码已过期，请重新开启")
                        return
                    }
                    if !original.playable || (try? PhoneLAN.localAddress(loopback:testing)) != ip {
                        self.stopPhone("视频或网络已变化，手机共享已停止")
                        return
                    }
                }
            }
            let link=base+"/#"+token
            let response:[String:Any]=["image":try PhoneShare.qr(link),"pin":pin,"fingerprint":tls.fingerprint,
                                       "shortID":tls.shortID,"host":host]
            #if REVIEW_QA
            if isTesting { current.testLink=link }
            #endif
            if preview {
                // Pairing and conversion run together. Publish only the fully
                // validated preview into this specific, still-active session.
                current.exporting=Task { [weak self,weak current] in
                    guard let self,let current,self.phoneShare===current,!Task.isCancelled else{return}
                    do {
                        let output=try await current.preview.make(from:movie){ [weak current] value in
                            guard let current else{return}
                            current.percent=max(current.percent ?? 0,min(99,Int(value*100)))
                        }
                        try Task.checkCancellation()
                        guard self.phoneShare===current,self.project==session,original.playable,
                              try PhoneLAN.localAddress(loopback:testing)==ip else{
                            throw Issue("视频或网络已变化，请重新开启")
                        }
                        try await current.server.publishPreview(output)
                        if self.phoneShare===current {current.percent=100}
                    }catch{
                        guard self.phoneShare===current else{return}
                        self.stopPhone("预览准备失败，已停止共享。"+error.localizedDescription)
                    }
                }
            }
            return response
        }catch{
            if phoneShare===current{phoneShare=nil}
            current.close()
            throw error
        }
    }
    private func phoneRequest(_ current:PhoneShare,path:String,data:Data,session:String) async -> (Int,Data) {
        let empty=Data("{}".utf8)
        let request:[String:Any]
        if path=="/state" {request=["op":"init"]}
        else if path=="/action",let object=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any],
                let op=object["op"] as? String,["sync","add","status","handoff","disconnect"].contains(op){
            request=object
        }else{return (400,empty)}
        current.lastContact=Date()
        if request["op"] as? String=="disconnect" {
            Task { [weak self,weak current] in
                try? await Task.sleep(nanoseconds:400_000_000)
                if let self,let current,self.phoneShare===current {self.stopPhone("iPhone 已断开")}
            }
            return (200,empty)
        }
        if let progress=current.progress {
            guard path=="/state" else{return (409,empty)}
            do{return (200,try JSONSerialization.data(withJSONObject:["preview":progress]))}
            catch{return (503,empty)}
        }
        guard !current.writing else{return (409,empty)}
        current.writing=true
        defer {current.writing=false}
        do {
            guard let reply=try await js("return await window.phoneExchange(session,request)",args:["session":session,"request":request]) as? String,
                  phoneShare===current,project==session else{return (410,empty)}
            return (200,Data(reply.utf8))
        }catch{return (503,empty)}
    }
}
