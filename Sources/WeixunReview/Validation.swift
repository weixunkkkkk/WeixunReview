#if REVIEW_QA
import AppKit
import AVFoundation
import WebKit
import ReviewCore
import MachO

private func qaLog(_ message:String) {
    FileHandle.standardOutput.write(Data((message+"\n").utf8))
}
private func footprint() -> Int {
    var info=task_vm_info_data_t()
    var n=mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size/4)
    let result=withUnsafeMutablePointer(to:&info) {
        $0.withMemoryRebound(to:integer_t.self,capacity:Int(n)) { task_info(mach_task_self_,task_flavor_t(TASK_VM_INFO),$0,&n) }
    }
    return result==KERN_SUCCESS ? Int(info.phys_footprint/1048576) : -1
}
private func require(_ b:Bool,_ message:String)throws {if !b {throw Issue(message)}}
private func delay(_ ms:UInt64) async {try? await Task.sleep(nanoseconds:ms*1_000_000)}
extension ReviewApp {
    func probe(_ code:String) async throws -> Any? {
        do {return try await js(code)}
        catch {
            qaLog("JS error \((error as NSError).userInfo) | "+String(code.prefix(145)))
            throw error
        }
    }
    func waitForPage(_ expr:String,timeout:Int=125) async throws {
        for _ in 0..<timeout {
            if let b=try await probe("return Boolean("+expr+")") as? Bool,b{return}
            await delay(80)
        }
        if let base=store?.folder.deletingLastPathComponent(), base.lastPathComponent.hasPrefix("review-qa-") {
            let state=try? await probe("""
            const img=document.querySelector('.note-card.active img');
            return JSON.stringify({panel:document.querySelector('.side-panel:not([hidden])')?.id,
              focus:document.activeElement.id,scroll:notesList.scrollTop,list:notesList.getBoundingClientRect(),
              image:img?.getBoundingClientRect(),visible:img?.visible,alt:img?.alt,source:img?.hasAttribute('src')})
            """)
            qaLog("UI \(String(describing:state))")
            try? await pagePicture(base.appendingPathComponent("timeout.png"))
        }
        throw Issue("Timeout: "+expr)
    }
    func checkApp() async {
        do {
            if let input=ProcessInfo.processInfo.environment["REVIEW_FORMATS"] {
                try await validateFormats(input)
                qaLog("QA COMPLETE")
                exit(0)
            }
            guard let path=ProcessInfo.processInfo.environment["REVIEW_SOURCE"] else { throw Issue("Set REVIEW_SOURCE") }
            let src=URL(fileURLWithPath:path)
            let dir=FileManager.default.temporaryDirectory.appendingPathComponent("review-qa-"+UUID().uuidString,isDirectory:true)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
            let target=dir.appendingPathComponent(src.lastPathComponent)
            try FileManager.default.createSymbolicLink(at:target,withDestinationURL:src)
            try FileManager.default.createSymbolicLink(at:target.deletingPathExtension().appendingPathExtension("srt"),withDestinationURL:src.deletingPathExtension().appendingPathExtension("srt"))
            qaLog("QA root "+dir.path)
            film.player.isMuted=true
            await switchMovie(target)
            try require(store?.folder.deletingLastPathComponent().standardizedFileURL.path==dir.standardizedFileURL.path,"isolation")
            try await waitForPage("ccText.textContent.includes('字幕 ') && subtitleBar.textContent.trim().length > 0 && !subtitleBar.textContent.includes('（此处无口播）') && kindSelect.value==='画面/位置调整'")
            for _ in 0..<160 { if film.layer.isReadyForDisplay {break};await delay(50) }
            try require(film.layer.isReadyForDisplay,"AVPlayerLayer did not present frame")
            try require(film.info?.width==1920 && film.info?.height==1080 && film.info?.fps==30,"spec")
            let box=try await probe("const r=drawCanvas.getBoundingClientRect(); return [r.x,innerHeight-r.bottom,r.width,r.height]") as? [Double] ?? []
            let frame=film.layer.frame
            qaLog("Native \(film.info!.summary) \(film.info!.duration) native \(frame) web \(box), flipped \(web.isFlipped), windowID \(window.windowNumber)")
            try require(box.count==4 && abs(frame.minX-box[0])<1 && abs(frame.minY-box[1])<1 && abs(frame.width-box[2])<1 && abs(frame.height-box[3])<1,"AV and annotation mismatch")
            try await pagePicture(dir.appendingPathComponent("web.png"))
            let initial=footprint()
            _=try await probe("btnPlay.click()")
            for _ in 0..<80 { if film.time>0.2{break};await delay(60) }
            try require(film.time>0.2,"playback failed")
            let begin=film.time,wall=ProcessInfo.processInfo.systemUptime
            var mem=[Int](),waits=0,stops=0
            for _ in 0..<40 {
                await delay(250)
                mem.append(footprint())
                if film.player.timeControlStatus == .waitingToPlayAtSpecifiedRate {waits+=1}
                if film.player.rate==0 {stops+=1}
            }
            let elapsed=ProcessInfo.processInfo.systemUptime-wall
            let advanced=film.time-begin
            _=try await probe("btnPlay.click()")
            await delay(250)
            let drops=film.player.currentItem?.accessLog()?.events.last?.numberOfDroppedVideoFrames ?? -1
            qaLog("Playback wall \(elapsed), elapsed \(advanced), waiting samples \(waits), stopped samples \(stops), drops (-1 unavailable) \(drops), app footprint MiB start \(initial) play \(mem.min()!)...\(mem.max()!)")
            try require(abs(elapsed-advanced)<0.55 && !film.playing,"playback clock mismatch")
            guard let duration=film.info?.duration, duration>14 else {throw Issue("Expected a test video longer than 14 seconds")}
            let targetPosition=try await probe("""
            const r=timelineTrack.getBoundingClientRect();
            for(let i=0;i<=15;i++){
              const type=i===0?'pointerdown':i===15?'pointerup':'pointermove';
              const pointer=new PointerEvent(type,{pointerId:9,button:0,bubbles:true,clientX:r.x+r.width*(i===15 ? 12.1/\(duration) : i/18),clientY:r.top+14});
              timelineWrap.dispatchEvent(pointer);
              if(i===15) return ((pointer.clientX-r.left)/r.width)*\(duration);
              await new Promise(resolve=>setTimeout(resolve,8));
            }
            """) as? Double ?? -1
            await delay(450)
            qaLog("Scrub event target \(targetPosition) player \(film.time)")
            try require(abs(film.time-targetPosition)<0.021 && abs(film.time-12.1)<0.38,"scrub")
            let steps=363-Int((film.time*30).rounded())
            _=try await probe("for(let i=0;i<\(abs(steps));i++) \(steps>=0 ? "btnNextF" : "btnPrevF").click()")
            await delay(400)
            try await waitForPage("tcDisplay.textContent==='00:12.03'")
            try require(abs(film.time-12.1)<0.002,"step burst")
            _=try await probe("btnNextF.click()")
            await delay(220)
            try require(abs(film.time-12.133333)<0.002,"step")
            _=try await probe("btnPrevF.click()")
            await delay(240)
            _=try await probe("""
            const r=drawCanvas.getBoundingClientRect();
            for(const [i,tool] of ['rect','circle','arrow','pen'].entries()){
              document.querySelector('[data-tool="'+tool+'"]').click();
              for (const [event,x,y] of [['pointerdown',0.11,0.18],['pointermove',0.17,0.3],['pointerup',0.24,0.43]]){
                drawCanvas.dispatchEvent(new PointerEvent(event,{bubbles:true,pointerId:4,button:0,clientX:r.x+(x+i*.20)*r.width,clientY:r.y+y*r.height}));
              }
            }
            if(!drawCountHint.textContent.includes('4'))throw Error('drawing');
            noteInput.value="测试替换特写";
            const enter=extra=>noteInput.dispatchEvent(new KeyboardEvent("keydown",
              {key:"Enter",bubbles:true,cancelable:true,...extra}));
            if(!enter({isComposing:true})) throw Error("IME Return intercepted");
            if(enter({repeat:true})) throw Error("held Return would insert a newline");
            await Promise.resolve();
            if(noteInput.value!=="测试替换特写" || document.querySelector('.note-card')) throw Error("premature submit");
            if(enter({})) throw Error("Return would insert a newline");
            """)
            try await waitForPage("saveState.textContent==='已自动保存' && document.querySelector('.note-thumb')?.naturalWidth>0")
            guard let review=store?.folder else {throw Issue("lost store")}
            let doc=review.appendingPathComponent("notes.json")
            let saved=try JSONSerialization.jsonObject(with:Data(contentsOf:doc)) as! [String:Any]
            let notes=saved["notes"] as! [[String:Any]]
            try require(notes.count==1 && (notes[0]["frame"] as? Int)==363 && notes[0]["shot"] as? String=="shots/1.jpg","AI JSON")
            try require(notes[0]["transcript"] != nil && notes[0]["shapes"]==nil,"transcript or compatibility")
            qaLog("PASS draw 4, frame 363, scrub, shot, subtitle, thumbnail")
            _=try await probe("document.querySelector('.check').click();noteInput.value='还没提交';noteInput.dispatchEvent(new Event('input'));")
            await switchMovie(nil)
            await switchMovie(target)
            try await waitForPage("document.querySelector('.note-card.done .note-thumb')?.naturalWidth>0 && noteInput.value==='还没提交'")
            _=try await probe("document.querySelector('.tc-chip').click()")
            try await waitForPage("drawCountHint.textContent.includes('4') && tcDisplay.textContent==='00:12.03'")
            try require(!(try String(contentsOf:doc)).contains("还没提交"),"leaked draft")
            qaLog("PASS shutdown flush, separate draft, reopen, status and overlay")
            await delay(380)
            try await pagePicture(dir.appendingPathComponent("with-note.png"))
            for i in 1...20 {
                _=try await probe("btnNextF.click()")
                await delay(150)
                _=try await probe("noteInput.value='实测\(i)';btnAddNote.click()")
                try await waitForPage("document.querySelectorAll('.note-card').length===\(i+1) && saveState.textContent==='已自动保存'")
                if i%5==0 {qaLog("Notes \(i+1) app footprint MiB \(footprint())")}
            }
            let thumbs=try await probe("return document.querySelectorAll('.note-thumb[src]').length") as? Int ?? -1
            qaLog("Thumbnails loaded \(thumbs) / 21")
            try require(thumbs>=1 && thumbs<20,"thumbnail memory limit")
            func batchNotes() throws -> NSArray {
                let json=try JSONSerialization.jsonObject(with:Data(contentsOf:doc)) as! [String:Any]
                return json["notes"] as! NSArray
            }
            let beforeBatch=try batchNotes()
            let originalShot=FileStamp.read(review.appendingPathComponent("shots/1.jpg"))
            _=try await probe("document.querySelector('[data-filter=open]').click();btnCompleteAll.click()")
            try await waitForPage("""
            saveState.textContent==='已自动保存' && btnCompleteAll.classList.contains('undo') &&
            !document.querySelector('.note-card:not([hidden])') && document.querySelectorAll('.timeline-dot.done').length===21
            """)
            let completed=try batchNotes() as! [[String:Any]]
            try require(completed.count==21 && completed.allSatisfy{$0["status"] as? String=="done"},"batch status on disk")
            try require(try String(contentsOf:review.appendingPathComponent("REVIEW.md")).contains("待改条数：0 / 总计 21"),"batch markdown")
            _=try await probe("btnCompleteAll.click()")
            try await waitForPage("saveState.textContent==='已自动保存' && document.querySelectorAll('.note-card:not([hidden])').length===20")
            try require(try batchNotes()==beforeBatch && FileStamp.read(review.appendingPathComponent("shots/1.jpg"))==originalShot,"batch undo changed notes or screenshot")
            qaLog("PASS complete 20 open, preserve 1 done, filter, timeline, JSON, Markdown and undo")
            _=try await probe("document.querySelector('[data-filter=done]').click()")
            try await waitForPage("document.querySelectorAll('.note-card:not([hidden])').length===1")
            await switchMovie(nil)
            await delay(700)
            try require(film.player.currentItem==nil && store==nil,"video retained")
            qaLog("PASS release player, final app footprint MiB \(footprint())")
            if ProcessInfo.processInfo.environment["REVIEW_LONG_RUN"]=="1" {
                await switchMovie(target)
                await delay(900)
                try await waitForPage("tcDisplay.textContent==='00:00.00'")
                try require(film.layer.isReadyForDisplay,"display after reopen")
                final class Counter:@unchecked Sendable { var value=0 }
                let stallCounter=Counter()
                let token=NotificationCenter.default.addObserver(forName:.AVPlayerItemPlaybackStalled, object:film.player.currentItem,queue:.main){_ in stallCounter.value+=1}
                let start=ProcessInfo.processInfo.systemUptime
                qaLog("FULL start process \(ProcessInfo.processInfo.processIdentifier), app main MiB \(footprint())")
                _=try await probe("btnPlay.click()")
                for _ in 0..<40 { if film.playing{ break };await delay(50) }
                try require(store?.movie==target && film.playing,"QA: wrong clip or player not running")
                var samples=0, waiting=0, flat=0, last=0.0
                var values=[Int]()
                repeat {
                    await delay(500)
                    let now=film.time
                    if now==last && film.playing {flat+=1}
                    if film.player.timeControlStatus == .waitingToPlayAtSpecifiedRate {waiting+=1}
                    values.append(footprint())
                    samples+=1
                    last=now
                    if samples%60==0 {qaLog("FULL time \(now) of \(duration) s, main MiB \(footprint()), stalls \(stallCounter.value), waits \(waiting)")}
                } while film.playing && Double(samples)<(duration+15)*2
                let seconds=ProcessInfo.processInfo.systemUptime-start
                NotificationCenter.default.removeObserver(token)
                qaLog("FULL end \(last), wall \(seconds), main MiB \(values.min()!)...\(values.max()!), sample count \(samples), stalls \(stallCounter.value), waiting \(waiting), flat \(flat)")
                try require(last>duration-0.55 && !film.playing,"Full play stopped unexpectedly")
                await switchMovie(nil)
            }
            if let old=ProcessInfo.processInfo.environment["REVIEW_ARCHIVE"] {
                let lib=library
                let folders=old.split(separator:"|").map{URL(fileURLWithPath:String($0),isDirectory:true)}
                for f in folders { _=try await fileTask{try lib.importFolder(f)} }
            }
            await showHistory()
            try await waitForPage("document.querySelectorAll('.lib-card').length>=1 && document.querySelector('.lib-card img')?.naturalWidth>0")
            await delay(470)
            try await pagePicture(dir.appendingPathComponent("home.png"))
            let lib=library
            let entries=try await fileTask{try lib.items()}
            try require(entries.first?.notes.count==21,"index notes not saved")
            let entry=entries.first!
            try require(entry.folder.path==review.path,"separate archive folder")
            try FileManager.default.moveItem(at:target,to:dir.appendingPathComponent("moved-link.mp4"))
            await openEntry(entry.id)
            try await waitForPage("document.querySelectorAll('.archive-item').length===21 && document.querySelector('.archive-shot img')?.naturalWidth>0")
            await delay(500)
            try await waitForPage("document.querySelector('.archive-foot').getBoundingClientRect().bottom<innerHeight+1 && document.querySelector('.archive-shot img').clientHeight>110")
            try await pagePicture(dir.appendingPathComponent("offline.png"))
            _=try await probe("document.querySelectorAll('.archive-item')[1].click()")
            try await waitForPage("document.querySelector('.archive-foot .mono').textContent==='00:12.04'")
            qaLog("PASS history \(entries.count), unlinked clip, offline review and original screenshots")
            if ProcessInfo.processInfo.environment["REVIEW_INTERACTIONS"]=="1" {
                try await checkInteractions(src,dir,old:entry)
            }
            qaLog("QA COMPLETE")
            exit(0)
        } catch {
            qaLog("FAILED \(error.localizedDescription)")
            let d=try? await js("return [fileName.textContent,tcDisplay.textContent,ccText.textContent,saveState.textContent,toast.textContent,drawCountHint.textContent,totalCount.textContent]")
            qaLog("State \(String(describing:d))")
            exit(2)
        }
    }
    private func checkInteractions(_ source:URL,_ dir:URL,old:HistoryItem) async throws {
        let cut=dir.appendingPathComponent("Interaction-V2.mp4")
        try FileManager.default.createSymbolicLink(at:cut,withDestinationURL:source)
        let srt="""
        1
        00:00:00,000 --> 00:00:01,000
        第一段

        2
        00:00:01,000 --> 00:00:02,000
        第二段

        3
        00:00:02,000 --> 00:00:04,000
        第三段
        """
        try srt.write(to:cut.deletingPathExtension().appendingPathExtension("srt"),atomically:true,encoding:.utf8)
        await switchMovie(cut)
        guard let folder=store?.folder else {throw Issue("missing test project")}
        let notes=folder.appendingPathComponent("notes.json"), details=folder.appendingPathComponent(".weixun-state.json")
        let history=library.root.appendingPathComponent("history.json")
        let indexStamp=FileStamp.read(history)
        let saved="saveState.textContent==='已自动保存'"
        func readNotes() throws -> [[String:Any]] {
            let doc=try JSONSerialization.jsonObject(with:Data(contentsOf:notes)) as! [String:Any]
            return doc["notes"] as! [[String:Any]]
        }
        _=try await probe("""
        window.press=(key,opts={})=>document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key,bubbles:true,cancelable:true,...opts}));
        window.typeNote=text=>{noteInput.value=text;noteInput.dispatchEvent(new Event('input'))};
        press(']'); press('l');
        """)
        try await waitForPage("btnPlay.classList.contains('playing') && tcDisplay.textContent!=='00:00.00'")
        _=try await probe("""
        const r=timelineTrack.getBoundingClientRect();
        timelineWrap.dispatchEvent(new PointerEvent('pointermove',{clientX:r.left+1,clientY:r.top+12}));
        if(timelineTip.hidden || !timelineTip.textContent.includes("第一段")) throw Error('hover');
        timelineWrap.dispatchEvent(new PointerEvent('pointerleave'));
        """)
        try require(film.playing,"hover paused playback")
        _=try await probe("noteInput.focus(); typeNote('调低 BGM 音量')")
        try await waitForPage("!btnPlay.classList.contains('playing') && kindSelect.value==='音频/配音/BGM'")
        await delay(100)
        let locked=film.time
        try await waitForPage(saved)
        try require(!film.playing && abs(film.time-locked)<0.001,"compose drift")
        try require(FileStamp.read(notes)==nil && FileStamp.read(folder.appendingPathComponent("REVIEW.md"))==nil &&
                    FileStamp.read(details) != nil && FileStamp.read(history)==indexStamp,"draft wrote public files or library")
        _=try await probe("""
        if(!press('Enter',{shiftKey:true}) || !press('Enter',{keyCode:229})) throw Error("IME or line break");
        press('Enter')
        """)
        try await waitForPage(saved+" && totalCount.textContent==='1' && btnPlay.classList.contains('playing')")
        try require(film.playing && film.player.rate==1.25 && film.player.isMuted,"speed or QA mute")
        try require(try readNotes().first?["frame"] as? Int==Int(floor(locked*30+0.0001)),"submitted at wrong frame")
        _=try await probe("resumeAfterNote.click(); press('n'); typeNote('字幕错字'); press('Enter')")
        try await waitForPage(saved+" && totalCount.textContent==='2'")
        try require(!film.playing && !resumeAfterNote,"resume switch")
        _=try await probe("press('n'); typeNote('隐私打码'); press('Enter',{metaKey:true})")
        try await waitForPage(saved+" && totalCount.textContent==='3' && btnPlay.classList.contains('playing')")
        _=try await probe("press('k'); press('j')")
        try await waitForPage("tcDisplay.textContent==='00:00.00'")
        await delay(160)
        _=try await probe("for(let i=0;i<15;i++) press('ArrowRight',{repeat:i>0})")
        await delay(360)
        try require(!film.playing && abs(film.time-0.5)<0.002,"held step target")
        qaLog("PASS draft-only I/O, focus lock, N, IME, resume switch, forced playback and coalesced steps")
        _=try await probe("""
        press('i'); press('c');
        cueSearch.value='第三'; cueSearch.dispatchEvent(new Event('input'));
        if(document.querySelectorAll('.cue-row').length!==1) throw Error('search');
        document.querySelector('.cue-row').click();
        """)
        try await waitForPage("tcDisplay.textContent==='00:02.00' && document.querySelector('.cue-row.current')")
        await delay(180)
        _=try await probe("press('Escape');press('o'); press('n'); typeNote('删掉两句');press('Enter')")
        try await waitForPage(saved+" && document.querySelector('.ranged .note-thumb')?.naturalWidth>0")
        let range=try readNotes().first{$0["id"] as? Int==4}
        try require(range?["frame"] as? Int==15 && range?["endFrame"] as? Int==60 &&
                    (range?["transcript"] as? [String:String])?["text"]=="第一段 第二段" && !film.playing,"range or transcript")
        let shot=folder.appendingPathComponent("shots/4.jpg"), initial=try Data(contentsOf:shot)
        _=try await probe("""
        press('n');typeNote('暂存的新意见');
        document.querySelector('.ranged .edit').click();typeNote('编辑后取消');press('Escape');
        if(noteInput.value!=='暂存的新意见')throw Error('lost draft');
        document.querySelector('.ranged .note-text').dispatchEvent(new MouseEvent('dblclick',{bubbles:true}));
        """)
        await delay(250)
        _=try await probe("""
        const r=drawCanvas.getBoundingClientRect();
        for(const [type,x] of [['pointerdown',0.2],['pointerup',0.5]]) {
          drawCanvas.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerId:6,button:0,clientX:r.x+x*r.width,clientY:r.y+x*r.height}));
        }
        kindSelect.value='其他';kindSelect.dispatchEvent(new Event('change'));
        noteInput.focus();typeNote('改为打码');press('Enter');
        """)
        try await waitForPage(saved+" && document.querySelector('.ranged .note-thumb')?.naturalWidth>0 && editBar.hidden")
        let changed=try Data(contentsOf:shot)
        try require(changed != initial && (try readNotes().first{$0["id"] as? Int==4}?["kind"] as? String)=="其他","edited shot or category")
        _=try await probe("document.querySelector('.ranged .delete').click();press('z',{metaKey:true})")
        try await waitForPage(saved+" && document.querySelector('.ranged .note-text')?.textContent==='改为打码' && undoToast.hidden")
        try require(try Data(contentsOf:shot)==changed,"undo lost shot")
        saveNotes()
        try await waitForPage("toast.textContent==='已保存审片记录'")
        qaLog("PASS caption search, half-open range, edit, redraw, cancel, undo and quiet save")
        let oldDoc=old.folder.appendingPathComponent("notes.json"), stamp=FileStamp.read(oldDoc)
        _=try await probe("btnCompare.click()")
        try await waitForPage("compareSelect.options.length>1")
        _=try await probe("compareSelect.value='\(old.id.uuidString)';compareSelect.dispatchEvent(new Event('change'))")
        try await waitForPage("document.querySelector('.reference-jump img')?.naturalWidth>0")
        _=try await probe("document.querySelector('.reference-jump').click(); document.querySelector('.reference-check input').click()")
        try await waitForPage(saved+" && tcDisplay.textContent==='00:12.03'")
        try require(abs(film.time-12.1)<0.002 && FileStamp.read(oldDoc)==stamp,"comparison changed source")
        try require(try readNotes().count==4 && !String(contentsOf:notes).contains("暂存的新意见"),"comparison or draft leaked")
        try await pagePicture(dir.appendingPathComponent("compare.png"))
        _=windowShouldClose(window)
        try await waitForPage("!library.hidden && !document.body.classList.contains('blocked')")
        try require(store==nil && film.player.currentItem==nil,"window close did not release video")
        await switchMovie(cut)
        try await waitForPage("noteInput.value==='暂存的新意见' && !resumeAfterNote.checked")
        _=try await probe("btnCompare.click()")
        try await waitForPage("compareSelect.options.length>1")
        _=try await probe("compareSelect.value='\(old.id.uuidString)';compareSelect.dispatchEvent(new Event('change'))")
        try await waitForPage("document.querySelector('.reference-check input')?.checked")
        _=try await probe("document.querySelector('#comparePanel .back-notes').click(); document.querySelector('.ranged .tc-chip').click()")
        try await waitForPage("drawCountHint.textContent.includes('1')")
        window.setContentSize(NSSize(width:880,height:540))
        await delay(300)
        try await waitForPage("btnAddNote.getBoundingClientRect().right<=innerWidth && noteInput.getBoundingClientRect().bottom<innerHeight && getComputedStyle(videoBox).backgroundColor==='rgba(0, 0, 0, 0)'")
        try await waitForPage("btnCompleteAll.offsetWidth>0 && btnCompleteAll.offsetTop===btnCompareTab.offsetTop && btnCompareTab.getBoundingClientRect().right<=innerWidth")
        try await pagePicture(dir.appendingPathComponent("narrow.png"))
        _=try await probe("""
        resumeAfterNote.click();speedSelect.value='2.5';speedSelect.dispatchEvent(new Event('change'));
        press('l');press('l')
        """)
        try await waitForPage("speedSelect.value==='3' && btnPlay.classList.contains('playing')")
        await delay(150)
        try require(film.player.rate==3,"3x playback")
        _=try await probe("""
        const box=drawCanvas.getBoundingClientRect();
        for(const [type,x] of [['pointerdown',0.1],['pointerup',0.6]]) {
          drawCanvas.dispatchEvent(new PointerEvent(type,{pointerId:7,button:0,clientX:box.x+x*box.width,clientY:box.y+x*box.height}));
        }
        """)
        try await waitForPage("!btnPlay.classList.contains('playing') && document.activeElement===noteInput")
        await delay(100)
        let penTime=film.time
        try require(!film.playing,"pen did not lock")
        _=try await probe("press('Enter')")
        try await waitForPage(saved+" && btnPlay.classList.contains('playing')")
        try require(try readNotes().last?["frame"] as? Int==Int(floor(penTime*30+0.0001)) && film.player.rate==3,"pen lock or 3x resume")
        await switchMovie(nil)
        qaLog("PASS read-only comparison, verification persistence, close to home, narrow overlay, pen lock and 3x resume")
    }
    func pagePicture(_ url:URL) async throws {
        let options=WKSnapshotConfiguration()
        options.snapshotWidth=NSNumber(value: min(web.frame.width,1350))
        let snap=try await web.takeSnapshot(configuration:options)
        guard let data=snap.tiffRepresentation,let image=NSBitmapImageRep(data:data),let png=image.representation(using:.png,properties:[:]) else{return}
        try png.write(to:url)
        qaLog("Overlay center alpha \(image.colorAt(x:image.pixelsWide/3,y:image.pixelsHigh/2)?.alphaComponent ?? -1)")
    }
}
#endif

#if REVIEW_QA
extension ReviewApp {
    private func includesDecoder()->Bool {
        (0..<_dyld_image_count()).contains { i in
            guard let name=_dyld_get_image_name(i) else{return false}
            return String(cString:name).contains("/ReviewDecoder.dylib")
        }
    }
    private func checkNative(_ path:URL) async throws {
        await switchMovie(path)
        try await waitForPage("fileMeta.textContent.includes('原生播放')")
        for _ in 0..<100 {if film.layer.isReadyForDisplay {break};await delay(40)}
        try require(film.alternate==nil && film.layer.isReadyForDisplay && film.player.currentItem != nil,"AVPlayer selection")
        _=try await probe("btnPlay.click()")
        await delay(800)
        try require(film.time>0.2 && film.playing,"native clock")
        _=try await probe("btnPlay.click()")
        await delay(80)
        qaLog("PASS native \(path.lastPathComponent) elapsed \(film.time) decoderLoaded \(includesDecoder()) main MiB \(footprint())")
    }
    private func verifyClip(_ url:URL,_ rate:Int) async throws {
        qaLog("Opening \(url.lastPathComponent)")
        await switchMovie(url)
        try await waitForPage("fileMeta.textContent.includes('兼容播放') && ccText.textContent.includes('1')")
        guard let playback=film.alternate,let info=film.info,let store, film.player.currentItem==nil else {throw Issue("engine")}
        let feed=playback.feed
        try require(Int(info.fps.rounded())==rate,"rate \(info.fps)")
        try require(feed.sound?.isMuted==true,"muted audio missing")
        _=try await probe("volumeSlider.value=41;volumeSlider.dispatchEvent(new Event('input'));btnMute.click()")
        await delay(100)
        try require(feed.sound?.isMuted==true && feed.sound?.volume==Float(0.41) && film.player.volume==Float(0.41),"volume or QA mute")
        try require(store.folder.deletingLastPathComponent().path==url.deletingLastPathComponent().path,"scope")
        for _ in 0..<90 {if feed.output.status == .rendering {break};await delay(30)}
        try require(feed.output.status == .rendering,"first frame \(String(describing:feed.output.error))")
        _=try await probe("btnPlay.click()")
        for _ in 0..<60 {if film.time>0.32 {break}; await delay(20)}
        _=try await probe("btnPlay.click()")
        await delay(60)
        await feed.barriers()
        qaLog("Clock \(film.time) frames \(feed.frameCount) audio \(feed.audioSamples) signal \(feed.hasSignal) render \(feed.output.status.rawValue) audioStatus \(feed.sound?.status.rawValue ?? -1)")
        try require(feed.frameCount>5 && feed.audioSamples>8000 && feed.hasSignal && film.time>0.27 && !film.playing,"clock, PCM or frames")
        try require(feed.sound?.status == .rendering,"audio renderer \(String(describing:feed.sound?.error))")
        let paused=film.time, count=feed.frameCount
        await delay(100)
        try require(abs(film.time-paused)<0.02 && feed.frameCount==count,"decode did not pause")
        for (number,at) in [0.8,0.0,0.4].enumerated() {
            let result=await withCheckedContinuation { cont in
                film.seek(to:at,preview:false){cont.resume(returning:$0)}
            }
            try require(abs(result-at)<0.001 && abs(film.time-at)<0.001,"seek \(number) \(film.time)")
        }
        // Sync the UI through the real annotation clock after the direct seek checks.
        let n=Int(0.4*Double(rate))
        _=try await probe("""
        const track=timelineTrack.getBoundingClientRect();
        for(const event of ['pointerdown','pointermove','pointerup']){
          timelineWrap.dispatchEvent(new PointerEvent(event,{pointerId:9,button:0,bubbles:true,clientX:track.left+0.4*track.width,clientY:track.top+14}));
        }
        """)
        await delay(240)
        try require(abs(film.time-0.4)<0.01,"timeline scrub \(film.time)")
        _=try await probe("btnNextF.click()")
        await delay(180)
        try require(abs(film.time-0.4-1.0/Double(rate))<0.002,"forward frame")
        _=try await probe("btnPrevF.click()")
        await delay(180)
        try require(abs(film.time-0.4)<0.002,"back frame")
        if #available(macOS 14.4,*) {
            for _ in 0..<20 {if playback.layer.isReadyForDisplay {break};await delay(30)}
            qaLog("Rendered \(playback.layer.isReadyForDisplay) status \(feed.output.status.rawValue), clock \(feed.clock.rate) visible \(!playback.layer.isHidden) bounds \(playback.layer.frame)")
            if let px=feed.output.displayedPixelBuffer() {
                let image=CIImage(cvImageBuffer:px)
                let context=CIContext(options:[.useSoftwareRenderer:true])
                try context.writeJPEGRepresentation(of:image,to:url.appendingPathExtension("display.jpg"),colorSpace:CGColorSpaceCreateDeviceRGB())
            }
            if ProcessInfo.processInfo.environment["REVIEW_WINDOW_CHECK"]=="1" {
                qaLog("VIEW \(window.windowNumber) \(url.lastPathComponent)")
                await delay(1600)
            }
            try require(playback.layer.isReadyForDisplay,"layer not ready to display")
        }
        _=try await probe("""
        document.querySelector('[data-tool="rect"]').click();
        const r=drawCanvas.getBoundingClientRect();
        for(const [kind,x,y] of [['pointerdown',0.12,0.17],['pointermove',0.27,0.31],['pointerup',0.43,0.55]]){
          drawCanvas.dispatchEvent(new PointerEvent(kind,{bubbles:true,pointerId:4,button:0,clientX:r.x+x*r.width,clientY:r.y+y*r.height}));
        }
        noteInput.value='临时格式测试';btnAddNote.click();
        """)
        try await waitForPage("saveState.textContent==='已自动保存' && document.querySelector('.note-thumb')?.naturalWidth>0")
        let json=try JSONSerialization.jsonObject(with:Data(contentsOf:store.folder.appendingPathComponent("notes.json"))) as? [String:Any]
        let note=(json?["notes"] as? [[String:Any]])?.first
        try require(note?["frame"] as? Int==n && note?["shot"] as? String=="shots/1.jpg" && note?["transcript"] != nil,"incorrect note frame")
        _=try await probe("document.querySelector('.tc-chip').click()")
        await delay(140)
        try require(abs(film.time-0.4)<0.002,"recalled at wrong frame")
        if url.lastPathComponent=="h264-mkv.mkv" {
            _=try await probe("btnPlay.click()")
            await delay(880)
            try require(!film.playing && film.time>0.95,"end of stream")
            _=try await probe("btnPlay.click()")
            await delay(310)
            try require(film.playing && film.time>0.08 && film.time<0.7,"replay")
            _=try await probe("btnPlay.click()")
            await delay(140)
            qaLog("PASS end and replay")
        }
        qaLog("PASS \(url.lastPathComponent) time 0.40s frame \(n), preview, +/-1, annotation, image, SRT, recall, main MiB \(footprint())")
    }
    private func validateFormats(_ input:String) async throws {
        let env=ProcessInfo.processInfo.environment
        let root=URL(fileURLWithPath:input,isDirectory:true)
        let fm=FileManager.default
        let dir=fm.temporaryDirectory.appendingPathComponent("review-qa-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        let original=URL(fileURLWithPath:env["REVIEW_SOURCE"]!)
        let nativeClip=dir.appendingPathComponent(original.lastPathComponent)
        try fm.createSymbolicLink(at:nativeClip,withDestinationURL:original)
        try fm.createSymbolicLink(at:nativeClip.deletingPathExtension().appendingPathExtension("srt"),withDestinationURL:original.deletingPathExtension().appendingPathExtension("srt"))
        film.player.isMuted=true
        qaLog("QA root "+dir.path)
        try await checkNative(nativeClip)
        if let four=env["REVIEW_FOUR"] {
            let original4=URL(fileURLWithPath:four)
            let item=dir.appendingPathComponent(original4.lastPathComponent)
            try fm.createSymbolicLink(at:item,withDestinationURL:original4)
            try await checkNative(item)
            try require(film.info?.width==3840 && film.info?.height==2160,"4K native layer")
        }
        try require(!includesDecoder(),"decoder eagerly loaded")
        let cases=[("h264-mkv.mkv",30),("vp9.webm",30),("mjpeg.avi",30),("h264-avi.avi",30),("mpeg2.mxf",25)]
        for (name,fps) in cases {
            let url=dir.appendingPathComponent(name)
            try fm.copyItem(at:root.appendingPathComponent(name),to:url)
            try "1\n00:00:00,000 --> 00:00:01,000\n格式测试".write(to:url.deletingPathExtension().appendingPathExtension("srt"),atomically:true,encoding:.utf8)
            weak var oldFeed:CompatibilityFeed?
            try await verifyClip(url,fps)
            oldFeed=film.alternate?.feed
            await switchMovie(nil)
            await delay(200)
            try require(film.alternate==nil && oldFeed==nil,"decoder not released")
            try await waitForPage("document.querySelector('.lib-card img')?.naturalWidth>0")
        }
        let longURL=root.appendingPathComponent("long.mkv")
        if fm.fileExists(atPath:longURL.path) {
            let long=dir.appendingPathComponent("long.mkv")
            try fm.createSymbolicLink(at:long,withDestinationURL:longURL)
            try await checkStream(long)
        }
        try await checkNative(nativeClip)
        await switchMovie(nil)
        await delay(500)
        qaLog("PASS return home MiB \(footprint())")
    }
    private func checkStream(_ url:URL) async throws {
        await switchMovie(url)
        guard let playback=film.alternate else {throw Issue("no compatible MKV engine")}
        _=try await probe("btnPlay.click()")
        for _ in 0..<100 {if film.time>0.15 {break};await delay(25)}
        let t=film.time, start=ProcessInfo.processInfo.systemUptime
        var ram=[Int](), stuck=0,last=t
        for _ in 0..<40 {
            await delay(250)
            let now=film.time
            if abs(now-last)<0.01 {stuck+=1}
            last=now
            ram.append(footprint())
        }
        let elapsed=ProcessInfo.processInfo.systemUptime-start
        _=try await probe("btnPlay.click()")
        await delay(200)
        let feed=playback.feed
        await feed.barriers()
        let ahead=feed.maxLead*30
        qaLog("Enqueued late \(feed.lateEnqueues), min lead \(feed.minLead)s, visible \(window.occlusionState.contains(.visible)), screen max \(window.screen?.maximumFramesPerSecond ?? 0) Hz")
        if #available(macOS 14.4,*),let metric=await feed.output.videoPerformanceMetrics {
            qaLog("Renderer frames \(metric.totalNumberOfFrames), dropped \(metric.numberOfDroppedFrames), corrupt \(metric.numberOfCorruptedFrames)")
        }
        qaLog("1080P fallback elapsed \(elapsed) progress \(last-t) stuck \(stuck) frames \(feed.frameCount) audio \(feed.audioSamples) lead \(ahead) main MiB \(ram.min()!)...\(ram.max()!)")
        try require(abs(last-t-elapsed)<0.35 && stuck==0 && feed.frameCount>290 && feed.audioSamples>460000,"stream check")
        for i in 0..<24 {film.seek(to:Double((i*13)%11),preview:true){_ in}}
        let final=await withCheckedContinuation{cont in film.seek(to:9.4,preview:false){cont.resume(returning:$0)}}
        try require(abs(final-9.4)<0.001,"stale seek")
        film.play(2)
        await delay(400)
        let after=film.pause()
        try require(after>9.9 && after<10.6,"double speed \(after)")
        qaLog("PASS 24 seek requests and 2x playback")
        // Release and reopen the compatibility engine without resetting the library.
        try require(feed.output.status != .failed && feed.sound?.status != .failed,"renderer failure")
    }
}
#endif
