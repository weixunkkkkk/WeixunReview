#if REVIEW_QA
import AppKit
import ReviewCore

extension ReviewApp {
    // Only the isolated test executable can bind loopback and pass a disposable
    // test ticket to a local client harness. No real pairing data is logged.
    func checkPhone(_ source:URL,_ dir:URL,_ check:URL) async throws {
        let fm=FileManager.default
        guard isTesting,check.lastPathComponent.hasPrefix("phone-run-"),
              !fm.fileExists(atPath:check.path) else{throw Issue("expected a fresh QA folder")}
        try fm.createDirectory(at:check,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let movie=dir.appendingPathComponent("光影随拍_手机审片测试.mp4")
        try fm.copyItem(at:source,to:movie)
        try "1\n00:00:00,000 --> 00:00:03,000\n第一镜，检查构图\n\n2\n00:00:03,000 --> 00:00:07,000\n检查这句字幕".write(to:movie.deletingPathExtension().appendingPathExtension("srt"),atomically:true,encoding:.utf8)
        await switchMovie(movie)
        try await waitForPage("ccText.textContent.includes('2') && !document.body.classList.contains('blocked')")
        _=try await probe("""
        window.putText=(t)=>{noteInput.focus();noteInput.value=t;noteInput.dispatchEvent(new Event('input'))};
        putText('片头构图靠左一点');await btnAddNote.onclick();
        """)
        try await waitForPage("saveState.textContent==='已自动保存' && totalCount.textContent==='1'")
        _=try await probe("nextCue.click()")
        try await waitForPage("tcDisplay.textContent==='00:03.00' && videoBox.getAttribute('aria-busy')==='false'")
        _=try await probe("putText('私有草稿勿传');noteInput.blur();phoneButton.click()")
        let test=ProcessInfo.processInfo.environment["REVIEW_PHONE_MODE"] ?? "direct"
        if ["preview","switch","cancel"].contains(test){_=try await probe("phoneProxy.click()")}
        try await pagePicture(check.appendingPathComponent("setup.png"))
        _=try await probe("await phoneStart.onclick()")
        if test=="preview" || test=="switch" || test=="cancel" {
            guard let start=phoneShare, start.progress != nil,
                  try await probe("return !phonePair.hidden && !phoneConversion.hidden && phoneQR.hasAttribute('src')") as? Bool==true
            else{throw Issue("expected pairing during preview")}
            if test != "preview" {
                try await waitForPage("phoneBar.value>0 && phoneBar.value<100",timeout:300)
                if test=="switch" {
                    _=try await probe("await phoneDirect.onclick()")
                    guard phoneShare !== start,phoneShare?.percent==nil,phoneShare?.testLink != start.testLink else{
                        throw Issue("switch should replace the ticket and video")
                    }
                }else{
                    _=try await probe("await phoneStop.onclick()")
                    try await waitForPage("phonePair.hidden && phoneConversion.hidden && !phoneStart.hidden")
                    guard phoneShare==nil else{throw Issue("cancel retained preview")}
                    _=try await probe("phoneOriginal.click();await phoneStart.onclick()")
                }
                guard start.exporting?.isCancelled==true else{throw Issue("old export retained")}
            }
        }
        guard let current=phoneShare,let tls=current.tls,current.testLink.hasPrefix("https://127.0.0.1:"),
              let pin=try await probe("return phonePin.textContent") as? String,pin.count==6 else {
            let reason=try await probe("return phoneInfo.textContent")
            throw Issue("phone start failed \(String(describing:reason))")
        }
        defer{stopPhone()}
        let ticket=check.appendingPathComponent("ticket.json")
        defer{try? fm.removeItem(at:ticket)}
        try tls.root.write(to:check.appendingPathComponent("root.cer"))
        try JSONSerialization.data(withJSONObject:["url":current.testLink,"pin":pin]).write(to:ticket,options:.atomic)
        let ready=check.appendingPathComponent("connected")
        for _ in 0..<900 {
            if current.paired {break}
            try await Task.sleep(nanoseconds:180_000_000)
        }
        guard current.paired else{throw Issue("client pairing timed out")}
        try await waitForPage("phonePair.hidden && phonePin.textContent==='' && phoneButton.hasAttribute('data-active')")
        if test=="preview" {
            try await waitForPage("phoneBar.value>0 && phoneBar.value<100",timeout:300)
            try await pagePicture(check.appendingPathComponent("progress.png"))
        }
        _=try await probe("phoneHide.click()")
        try Data().write(to:ready)
        for _ in 0..<1100 {
            if fm.fileExists(atPath:check.appendingPathComponent("finish").path){break}
            if fm.fileExists(atPath:check.appendingPathComponent("desktop").path) && !fm.fileExists(atPath:check.appendingPathComponent("changed").path){
                _=try await probe("document.querySelectorAll('.check')[0].click()")
                try await waitForPage("saveState.textContent==='已自动保存'")
                try Data().write(to:check.appendingPathComponent("changed"))
            }
            try await Task.sleep(nanoseconds:180_000_000)
        }
        guard let store else{throw Issue("project lost")}
        let snapshot=try await probe("return noteInput.value==='私有草稿勿传' && document.querySelectorAll('.note-card').length===2")
        guard snapshot as? Bool==true else{throw Issue("private draft or remote note missing")}
        let root=store.folder
        await switchMovie(nil)
        guard phoneShare==nil,self.store==nil else{throw Issue("server retained after close")}
        let sheet=try String(contentsOf:root.appendingPathComponent("REVIEW.md"),encoding:.utf8)
        let json=try JSONSerialization.jsonObject(with:Data(contentsOf:root.appendingPathComponent("notes.json"))) as! [String:Any]
        let notes=json["notes"] as! [[String:Any]]
        guard notes.count==2,notes[0]["status"] as? String=="done", notes[1]["frame"] as? Int==90,
              notes[1]["shot"] as? String=="shots/2.jpg",sheet.contains("检查右侧"),!sheet.contains("私有草稿勿传"),
              !sheet.contains("片头构图") else{throw Issue("手机批注、截图、完成或导出状态不一致")}
        await switchMovie(movie)
        try await waitForPage("noteInput.value==='私有草稿勿传' && totalCount.textContent==='2' && exportCount.textContent==='1 条'")
        _=try await probe("document.querySelectorAll('.tc-chip')[1].click()")
        try await waitForPage("drawCountHint.textContent.includes('1') && tcDisplay.textContent==='00:03.00'")
        try await pagePicture(check.appendingPathComponent("synced.png"))
        await switchMovie(nil)
        print("PASS encrypted phone annotation, desktop draft isolation, pending-only sheet, close, reopen and stroke")
    }
}
#endif
