(() => {
      // Native player and file access are scoped to the currently open movie.
      let FPS = 30, nativeRate = 30, project = "", position = 0, seekSerial = 0, motion = 0;
      const $ = id => document.getElementById(id);
      const fx=window.reviewMotion;
      const bridge = (op,data={}) => window.webkit.messageHandlers.review.postMessage({op, project, ...data});
      const report = err => toast(String(err?.message || err).replace(/^Error: /,""),4000);
      const run = (op,data) => bridge(op,data).catch(report);
      const noteViews = new Map();
      let pausedPromise = Promise.resolve(), busyAdding = false;
      let wasPlayingBeforeCompose = false, composeAt = null, kindLocked = false;
      let inPoint = null, outPoint = null, editingId = null, heldDraft = null, verified = {};
      const defaultKind = "画面/位置调整";
      const input = $("noteInput"), kind = $("kindSelect"), speed = $("speedSelect");
      const video = {
        duration:0, paused:true, readyState:0, seeking:false,
        get currentTime(){ return position; },
        getBoundingClientRect(){ return $("videoBox").getBoundingClientRect(); },
        pause(){
          if (this.paused) return pausedPromise;
          const stamp=++motion, seek=seekSerial;
          showPlaying(false);
          pausedPromise = bridge("pause").then(t=>{
            if (stamp===motion && seek===seekSerial && !video.seeking) {
              position=t; updateTick();
            }
          }).catch(report);
          return pausedPromise;
        }
      };
      function showPlaying(on) {
        video.paused=!on;
        playBtn.classList.toggle("playing",on);
        $("videoBox").classList.toggle("playing",on);
        playBtn.title=on?"暂停  空格":"播放  空格";
        playBtn.setAttribute("aria-label",on?"暂停":"播放");
      }
      function playVideo(){
        if (!video.readyState || scrub || editingId != null) return;
        ++motion;
        if (stepTarget != null) seekTo(stepTarget);
        input.blur();
        leaveNote();
        showPlaying(true);
        run("play",{rate:Number(speed.value)});
      }
      const lastTime = () => Math.max(0, (Math.ceil(video.duration*nativeRate-0.001)-1)/nativeRate);
      const clampTime = t => Math.max(0,Math.min(lastTime(),t));
      function seekTo(t,preview=false,stepping=false){
        if (!video.readyState) return Promise.resolve();
        if (!stepping) stepTarget=stepFlight=null;
        const serial=++seekSerial;
        position=clampTime(t);
        video.seeking=true;
        if (!scrub && !stepping) paintTime(position);
        return bridge("seek",{time:position,preview}).then(actual=>{
          if(serial!==seekSerial) return;
          // CMTime's timescale can round a fractional-rate frame slightly down.
          const nearest=Math.round(actual*nativeRate)/nativeRate;
          position=!preview && Math.abs(nearest-actual)<0.00002 ? nearest : actual;
          video.seeking=false;
          updateTick();
        }).catch(e=>{
          if(serial===seekSerial){video.seeking=false;report(e)}
        });
      }
      // Count every keydown, but keep only the latest destination behind one decoder request.
      function drainSteps(){
        const target=stepTarget;
        const work=stepFlight=seekTo(target,false,true);
        work.then(()=>{
          if(stepFlight!==work) return;
          if(stepTarget!==target) return drainSteps();
          stepTarget=stepFlight=null;
          updateTick();
        });
      }
      function stepFrame(delta){
        if(scrub || !video.readyState || editingId!=null) return;
        video.pause();
        leaveNote();
        const from=stepTarget ?? position;
        stepTarget=clampTime(Math.abs(Math.abs(delta)-1/FPS)<1e-7
          ? (frameOf(from)+Math.sign(delta))/nativeRate : from+delta);
        paintTime(stepTarget);
        if(!stepFlight) drainSteps();
      }
      window.tick=(session,t,ended)=>{
        if(project!==session || scrub || video.seeking || video.paused) return;
        if(ended) showPlaying(false);
        position=t;
        paintTime(t);
      };
      function sendBounds(){
        if (!project) return;
        const r=video.getBoundingClientRect();
        if (r.width>0 && r.height>0) run("bounds",{x:r.left,y:r.top,w:r.width,h:r.height});
        syncCanvasSize();
      }
      window.addEventListener("resize",sendBounds);
      new ResizeObserver(sendBounds).observe($("videoBox"));

      const canvas = $("drawCanvas");
      const ctx = canvas.getContext("2d");

      const state = {
        videoName: "",
        objectUrl: null,
        subtitles: [],
        notes: [],
        nextId: 1,
        filter: "all",
        activeNoteId: null,
        tool: "rect",
        color: "#ff4d4f",
        shapes: [],      // current frame drawings (normalized 0..1)
        drawing: null,
      };

      // ── Utils ──
      function toast(msg, ms = 2400) {
        const el = $("toast");
        el.textContent = msg;
        el.classList.add("show");
        fx.island(el);
        clearTimeout(toast._t);
        toast._t = setTimeout(() => el.classList.remove("show"), ms);
      }

      const frameOf = t => Math.floor((t || 0) * nativeRate + 0.0001);
      function timecode(t) {
        const f = frameOf(t);
        const sec = Math.floor(f / FPS);
        const ff = f % FPS;
        return `${String(Math.floor(sec / 60)).padStart(2, "0")}:${String(sec % 60).padStart(2, "0")}.${String(ff).padStart(2, "0")}`;
      }

      // 以真实起止时间匹配。先匹配有效字幕，再对空隙保留 150ms 容差。
      let subEnds = [];
      function subAt(t, slack = 0) {
        let lo = 0, hi = subEnds.length;
        while (lo < hi) {
          const mid = (lo + hi) >>> 1;
          if (subEnds[mid] + slack <= t+0.00051) lo = mid + 1;
          else hi = mid;
        }
        const sub = state.subtitles[lo];
        if (sub && sub.start - slack <= t+0.00051) return sub;
        return slack || !subEnds.length ? null : subAt(t, 0.15);
      }

      function parseSrtTime(str) {
        const m = str.trim().replace(",", ".").match(/^(?:(\d+):)?(\d+):(\d+(?:\.\d+)?)/);
        if (!m) return NaN;
        return Number(m[1] || 0) * 3600 + Number(m[2]) * 60 + Number(m[3]);
      }

      function loadSubtitleText(text, quiet=false) {
        const blocks = text.replace(/\r\n/g, "\n").split(/\n\s*\n/);
        const subs = [];
        for (const b of blocks) {
          const lines = b.trim().split("\n");
          const timeLineIdx = lines.findIndex((l) => l.includes("-->"));
          if (timeLineIdx === -1) continue;
          const [a, c] = lines[timeLineIdx].split("-->");
          const content = lines.slice(timeLineIdx + 1).join(" ").replace(/<[^>]+>/g, "").trim();
          const start = parseSrtTime(a), end = parseSrtTime(c);
          if (content && end >= start) subs.push({ start, end, text: content });
        }
        if (!subs.length) { toast("没有找到可用的字幕");return; }
        state.subtitles = subs.sort((a,b) => a.start - b.start);
        let longest = 0;
        subEnds = subs.map(s => longest = Math.max(longest, s.end));
        syncSubtitleTools();
        if(!$("cuePanel").hidden) renderCues();
        updateTick();
        if(!quiet) toast(subs.length ? "已挂载字幕：共 " + subs.length + " 条" : "没有找到可用的字幕", subs.length ? 1400 : 2600);
      }

      // ── Canvas Sync & Drawing ──
      function syncCanvasSize() {
        const r = video.getBoundingClientRect();
        if (!r.width || !r.height) return;
        const dpr = Math.min(window.devicePixelRatio || 1, 2, 2048/Math.max(r.width,r.height));
        const w = Math.round(r.width * dpr), h = Math.round(r.height * dpr);
        if (canvas.width === w && canvas.height === h) return;
        canvas.width = w;
        canvas.height = h;
        redraw();
      }

      function drawShape(g, s, w, h, lineScale = 1) {
        g.save();
        g.strokeStyle = s.color;
        g.fillStyle = s.color;
        g.lineWidth = 3 * lineScale;
        g.lineCap = "round";
        g.lineJoin = "round";

        if (s.type === "rect") {
          const x = Math.min(s.x1, s.x2) * w, y = Math.min(s.y1, s.y2) * h;
          const rw = Math.abs(s.x2 - s.x1) * w, rh = Math.abs(s.y2 - s.y1) * h;
          g.fillStyle = s.color + "22";
          g.fillRect(x, y, rw, rh);
          g.strokeRect(x, y, rw, rh);
        } else if (s.type === "circle") {
          const cx = ((s.x1 + s.x2) / 2) * w, cy = ((s.y1 + s.y2) / 2) * h;
          const rx = Math.abs(s.x2 - s.x1) * w / 2, ry = Math.abs(s.y2 - s.y1) * h / 2;
          g.beginPath();
          g.ellipse(cx, cy, Math.max(2, rx), Math.max(2, ry), 0, 0, Math.PI * 2);
          g.fillStyle = s.color + "1c";
          g.fill();
          g.stroke();
        } else if (s.type === "arrow") {
          const x1 = s.x1 * w, y1 = s.y1 * h, x2 = s.x2 * w, y2 = s.y2 * h;
          g.beginPath(); g.moveTo(x1, y1); g.lineTo(x2, y2); g.stroke();
          const ang = Math.atan2(y2 - y1, x2 - x1);
          const head = 15 * lineScale;
          g.beginPath();
          g.moveTo(x2, y2);
          g.lineTo(x2 - head * Math.cos(ang - 0.45), y2 - head * Math.sin(ang - 0.45));
          g.lineTo(x2 - head * Math.cos(ang + 0.45), y2 - head * Math.sin(ang + 0.45));
          g.closePath();
          g.fill();
        } else if (s.type === "pen" && s.points && s.points.length > 1) {
          g.beginPath();
          g.moveTo(s.points[0].x * w, s.points[0].y * h);
          for (let i = 1; i < s.points.length; i++) g.lineTo(s.points[i].x * w, s.points[i].y * h);
          g.stroke();
        }
        g.restore();
      }

      let drawRAF = 0, penRect = null, activePointer = null;
      function redraw() {
        if (drawRAF) cancelAnimationFrame(drawRAF);
        drawRAF = 0;
        const displayed = recalledShapes ?? state.shapes;
        const count = displayed.length;
        const hint = count ? (recalledShapes?"回看 ":"已标注 ")+count+" 处" : "画面无标注";
        if ($("drawCountHint").textContent !== hint) $("drawCountHint").textContent = hint;
        $("drawCountHint").classList.toggle("marked", count > 0);
        const visible = count > 0 || !!state.drawing;
        canvas.classList.toggle("marked", visible);
        if (!visible) return;
        const w = canvas.width, h = canvas.height;
        ctx.clearRect(0, 0, w, h);
        const scale = Math.max(1, w / 900);
        for (const s of displayed) drawShape(ctx, s, w, h, scale);
        if (state.drawing) drawShape(ctx, state.drawing, w, h, scale);
      }
      function scheduleDrawing() {
        if (!drawRAF) drawRAF = requestAnimationFrame(redraw);
      }
      function normPos(e) {
        return {
          x: Math.max(0, Math.min(1, (e.clientX - penRect.left) / penRect.width)),
          y: Math.max(0, Math.min(1, (e.clientY - penRect.top) / penRect.height)),
        };
      }
      canvas.addEventListener("pointerdown", e => {
        if (e.button !== 0 || video.readyState < 2 || video.seeking || scrub || state.drawing) return;
        beginCompose();
        activePointer = e.pointerId;
        if(e.isTrusted) canvas.setPointerCapture(e.pointerId);
        penRect = canvas.getBoundingClientRect();
        const p = normPos(e);
        state.drawing = state.tool === "pen"
          ? { type:"pen", color:state.color, points:[p] }
          : { type:state.tool, color:state.color, x1:p.x, y1:p.y, x2:p.x, y2:p.y };
        scheduleDrawing();
      });

      function extendStroke(e) {
        const s = state.drawing, p = normPos(e);
        if (s.type === "pen") {
          const q = s.points[s.points.length - 1];
          if (q.x !== p.x || q.y !== p.y) s.points.push(p);
        } else { s.x2 = p.x; s.y2 = p.y; }
      }

      canvas.addEventListener("pointermove", e => {
        if (!state.drawing || activePointer !== e.pointerId) return;
        extendStroke(e);
        scheduleDrawing();
      });

      canvas.addEventListener("pointerup", e => {
        if (!state.drawing || activePointer !== e.pointerId) return;
        extendStroke(e);
        const s = state.drawing;
        state.drawing = null;
        activePointer = null;
        const valid = s.type === "pen" ? s.points.length >= 2 : Math.hypot(s.x2-s.x1, s.y2-s.y1) > 0.012;
        if (valid) {
          state.shapes.push(s);
          suggestKind();
          saveDraft();
          $("noteInput").focus({preventScroll:true});
        }
        redraw();
      });
      canvas.addEventListener("lostpointercapture", e => {
        if (activePointer !== e.pointerId) return;
        state.drawing = null;
        activePointer = null;
        redraw();
      });
      // Compute primary normalized bounding box for AI / MCP compatibility
      function primaryMark(shapes) {
        if (!shapes.length) return { x: 0.5, y: 0.5 };
        let minX = 1, minY = 1, maxX = 0, maxY = 0;
        for (const s of shapes) {
          if (s.type === "pen") {
            for (const p of s.points) {
              minX = Math.min(minX, p.x); minY = Math.min(minY, p.y);
              maxX = Math.max(maxX, p.x); maxY = Math.max(maxY, p.y);
            }
          } else {
            minX = Math.min(minX, s.x1, s.x2); minY = Math.min(minY, s.y1, s.y2);
            maxX = Math.max(maxX, s.x1, s.x2); maxY = Math.max(maxY, s.y1, s.y2);
          }
        }
        return {
          x: Number(minX.toFixed(4)),
          y: Number(minY.toFixed(4)),
          w: Number((maxX - minX).toFixed(4)),
          h: Number((maxY - minY).toFixed(4)),
        };
      }

      // Saved overlays never become the next note's drawing. An edit also
      // keeps its own draft so cancelling cannot overwrite a new annotation.
      let recalledShapes=null, deleted=null, deleteTimer;
      const rangeLabel=n=>n.endTime ? n.time+" → "+n.endTime : n.time;
      const frameTime=t=>frameOf(clampTime(t))/nativeRate;
      function beginCompose(){
        if(!project || scrub) return;
        if(recalledShapes){recalledShapes=null;selectNote(null);redraw()}
        if(!video.paused) wasPlayingBeforeCompose=true;
        const pause=video.pause(), stamp=motion, serial=seekSerial;
        composeAt=frameTime(stepTarget ?? position);
        pause.then(()=>{
          if(stamp!==motion || serial!==seekSerial || composeAt==null) return;
          composeAt=frameTime(stepTarget ?? position);
          $("composerTc").textContent=timecode(inPoint ?? composeAt);
        });
      }
      function suggestKind(){
        if(kindLocked || editingId!=null) return;
        const rules=[
          [/隐私|打码|马赛克|车牌|手机号|身份证|遮住姓名/, "隐私打码"],
          [/BGM|音量|音效|降噪|配乐|背景音乐|爆音|人声|底噪/i, "音频/配音/BGM"],
          [/删掉|删句|剪掉|删这|删除这段|剪短|啰嗦|节奏|停顿|冗长|卡点/, "剪辑/节奏时长"],
          [/错字|错别字|字幕|口播|说错|漏字|打错|别字|标点/, "修改文字/字幕"]
        ];
        kind.value=state.shapes.length ? defaultKind : rules.find(([re])=>re.test(input.value))?.[1] || defaultKind;
        kind.classList.toggle("suggested",kind.value!==defaultKind);
      }
      function showRange(){
        const has=inPoint!=null, complete=has && outPoint>inPoint;
        $("rangeChip").hidden=$("rangeBand").hidden=!has;
        $("markIn").setAttribute("aria-pressed",String(has));
        $("markOut").setAttribute("aria-pressed",String(complete));
        $("composerTc").textContent=timecode(inPoint ?? composeAt ?? position);
        if(!has) return;
        $("rangeText").textContent=timecode(inPoint)+" → "+(complete?timecode(outPoint):"按 O 标出点");
        $("rangeBand").style.left=100*inPoint/video.duration+"%";
        $("rangeBand").style.width=(complete?100*(outPoint-inPoint)/video.duration:0)+"%";
      }
      function markRange(which){
        if(!project || editingId!=null || scrub) return;
        const t=frameTime(stepTarget ?? position);
        if(which==="in"){
          inPoint=t;
          if(outPoint<=t) outPoint=null;
        }else if(which==="out"){
          if(inPoint==null) return toast("先按 I 标记入点");
          if(t<=inPoint) return toast("出点需要晚于入点");
          outPoint=t;
        }else inPoint=outPoint=null;
        showRange();
        saveDraft();
      }
      $("markIn").onclick=()=>markRange("in");
      $("markOut").onclick=()=>markRange("out");
      $("clearRange").onclick=()=>markRange("clear");

      function captureDraft(){
        const text=input.value, shapes=state.shapes;
        if(!text && !shapes.length && editingId==null && inPoint==null) return null;
        return {text,shapes,kind:kind.value,kindLocked,seconds:inPoint ?? composeAt ?? position,
                inPoint,outPoint,editingId};
      }
      function restoreDraft(draft){
        input.value=draft?.text ?? "";
        kind.value=draft?.kind || defaultKind;
        if(!kind.value) kind.value=defaultKind;
        kindLocked=draft?.kindLocked ?? !!draft;
        kind.classList.toggle("suggested",!kindLocked && kind.value!==defaultKind);
        state.shapes=draft?.shapes?.slice() ?? [];
        inPoint=draft?.inPoint ?? null;
        outPoint=draft?.outPoint ?? null;
        composeAt=draft?.seconds ?? null;
        wasPlayingBeforeCompose=false;
        editingId=draft?.editingId ?? null;
        const editing=editingId!=null;
        $("editBar").hidden=!editing;
        $("editTitle").textContent=editing?"编辑批注 #"+editingId:"";
        $("submitText").textContent=editing?"保存修改":"添加批注";
        $("btnAddNote").title=editing?"回车保存修改":"回车提交，⌘ / Ctrl + 回车提交并播放";
        for(const id of ["markIn","markOut","clearRange","btnPlay","btnPrevF","btnNextF"]) $(id).disabled=editing || !project;
        document.querySelector(".resume-toggle").hidden=editing;
        recalledShapes=null;
        showRange();
        redraw();
      }
      function editNote(note){
        if(busyAdding || scrub || state.drawing) return;
        if(editingId===note.id) return input.focus();
        if(editingId!=null) return toast("请先保存或取消当前编辑");
        heldDraft=captureDraft();
        video.pause();
        selectNote(note,true);
        seekTo(note.seconds);
        restoreDraft({text:note.text,kind:note.kind,seconds:note.seconds,shapes:note.shapes,
                      editingId:note.id,inPoint:note.endTime?note.seconds:null,outPoint:note.endSeconds});
        input.focus({preventScroll:true});
        input.setSelectionRange(input.value.length,input.value.length);
        fx.enter($("editBar"));
      }
      function endEdit(){
        input.blur();
        selectNote(null);
        restoreDraft(heldDraft);
        if(heldDraft && frameOf(position)!==frameOf(heldDraft.seconds)) seekTo(heldDraft.seconds);
        heldDraft=null;
      }
      function cancelEdit(){
        if(editingId==null || busyAdding) return;
        endEdit();
        saveDraft();
      }
      $("cancelEdit").onclick=cancelEdit;
      function transcriptAt(start,end){
        if(end==null) {
          const sub=subAt(start);
          return sub ? {text:sub.text} : null;
        }
        const text=state.subtitles.filter(c=>c.end>start && c.start<end).map(c=>c.text).join(" ");
        return text ? {text} : null;
      }
      async function addNote(forcePlay=false){
        if(busyAdding || !project || state.drawing) return;
        if(!input.value.trim() && !state.shapes.length) return toast("请先输入修改意见或在画面上标注");
        if(scrub || stepTarget!=null || video.seeking || video.readyState<2)
          return toast("正在定位画面，请等当前帧显示后再提交");
        busyAdding=true;
        try {
          await video.pause();
          const resume=forcePlay || (wasPlayingBeforeCompose && $("resumeAfterNote").checked);
          const shapes=state.shapes, text=input.value.trim() || "（见画面标注位置）";
          const fields={kind:kind.value,text,shapes,mark:primaryMark(shapes),shot:null};
          let note;
          if(editingId!=null){
            const view=noteViews.get(editingId);
            note=view.note;
            if(!shapes.length && !note.shapes.length) fields.mark=note.mark;
            Object.assign(note,fields);
            refreshShots.add(note.id);
            thumbCache.delete(note.id);
            removeView(view);
            endEdit();
          }else{
            const t=frameTime(inPoint ?? composeAt ?? position);
            const end=outPoint>t ? outPoint : null;
            note={id:state.nextId++,time:timecode(t),seconds:Number(t.toFixed(6)),frame:frameOf(t),
                  status:"open",...fields,transcript:transcriptAt(t,end)};
            if(end!=null) Object.assign(note,{endSeconds:Number(end.toFixed(6)),endFrame:frameOf(end),endTime:timecode(end)});
            state.notes.push(note);
            input.blur();
            restoreDraft(null);
          }
          renderNotes();
          if(!$("notePanel").hidden) selectNote(note,true);
          fx.enter(noteViews.get(note.id)?.card);
          if(resume) playVideo();
          saveFull();
        }finally{busyAdding=false}
      }

      function selectNote(note, reveal = false) {
        noteViews.get(state.activeNoteId)?.card.classList.remove("active");
        state.activeNoteId = note?.id ?? null;
        const view = noteViews.get(state.activeNoteId);
        if (!view) return;
        view.card.classList.add("active");
        // WebKit can suspend rAF in an inactive window. Reveal on the user
        // action itself, even when the same action immediately resumes playback.
        if (reveal && !view.card.hidden && !$("notePanel").hidden)
          view.card.scrollIntoView({block:"nearest"});
      }

      function jumpToNote(note, reveal = false) {
        if(!video.readyState || editingId!=null || scrub) return;
        video.pause();
        leaveNote();
        seekTo(note.seconds);
        selectNote(note, reveal);
        recalledShapes=note.shapes ?? [];
        redraw();
      }
      function adjacentNote(direction){
        const list=[...noteViews.values()].filter(v=>!v.card.hidden).map(v=>v.note)
          .sort((a,b)=>a.seconds-b.seconds || a.id-b.id);
        const index=list.findIndex(n=>n.id===state.activeNoteId);
        const t=stepTarget ?? position;
        const next=index>=0 ? list[index+direction] : direction>0 ?
          list.find(n=>n.seconds>t+0.0001) : list.reverse().find(n=>n.seconds<t-0.0001);
        if(next){showPanel("notePanel");jumpToNote(next,true)}
      }
      function clearDeletion(){
        clearTimeout(deleteTimer);
        deleted=null;
        $("undoToast").hidden=true;
      }
      function deleteNote(view){
        const n=view.note;
        if(n.id===editingId) return toast("请先保存或取消当前编辑");
        clearDeletion();
        const index=state.notes.indexOf(n);
        deleted={note:n,index,refresh:refreshShots.delete(n.id)};
        completedBatch.delete(n);
        state.notes.splice(index,1);
        if(state.activeNoteId===n.id) leaveNote();
        fx.dissolve(view.card.querySelector("img")?.parentElement || view.card);
        removeView(view);
        renderNotes();
        saveFull();
        $("undoToast").firstElementChild.textContent="已删除批注 #"+n.id;
        $("undoToast").hidden=false;
        fx.island($("undoToast"));
        deleteTimer=setTimeout(clearDeletion,5500);
      }
      function undoDelete(){
        if(!deleted) return;
        const {note,index,refresh}=deleted;
        clearDeletion();
        state.notes.splice(index,0,note);
        if(refresh || !note.shot) refreshShots.add(note.id);
        renderNotes();
        if(editingId==null && !recalledShapes) selectNote(note,true);
        saveFull();
        toast("已恢复批注 #"+note.id);
      }
      $("undoDelete").onclick=undoDelete;

      function removeView(view) {
        if (view.image) visibleThumbs.unobserve(view.image);
        view.card.remove();
        view.dot.remove();
        noteViews.delete(view.note.id);
      }

      function updateStatus(view) {
        const {note:n, card, dot, check} = view;
        const done = n.status === "done";
        card.hidden = state.filter !== "all" && (state.filter === "done") !== done;
        if (view.done === done) return;
        view.done = done;
        card.classList.toggle("done", done);
        dot.classList.toggle("done", done);
        check.title = done ? "标为待改" : "标为已完成";
        check.setAttribute("aria-label", check.title);
        check.innerHTML = done ? '<svg class="icon i-reopen" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 5v6h6m-6 0a8 8 0 1 1 2 7"/></svg>' : '<svg class="icon i-check" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.1" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M4 12l5 5L20 6"/></svg>';
      }

      function createView(n) {
        const card = document.createElement("article");
        card.className = "note-card";
        card.innerHTML = `
          <div class="note-top">
            <span class="note-idx"></span><button class="tc-chip" title="跳转到该帧"></button>
            <span class="kind-tag"></span><span class="spacer"></span>
            <button class="ghost edit" title="编辑批注" aria-label="编辑批注"><svg class="icon" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round" aria-hidden="true"><path d="M4 15 16 3l5 5L9 20l-6 1Z M14 5l5 5"/></svg></button>
            <button class="ghost check"></button><button class="ghost delete" title="删除" aria-label="删除批注"><svg class="icon i-close" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18"/></svg></button>
          </div>
          <div class="note-body"><div class="note-copy"><p class="note-text"></p></div></div>`;
        const body = card.querySelector(".note-body");
        card.querySelector(".note-idx").textContent = `#${n.id}`;
        card.classList.toggle("ranged",!!n.endTime);
        card.querySelector(".tc-chip").textContent = rangeLabel(n);
        card.querySelector(".edit").onclick=()=>editNote(n);
        card.querySelector(".note-text").ondblclick=()=>editNote(n);
        card.querySelector(".note-text").title="双击编辑批注";
        card.querySelector(".kind-tag").textContent = n.kind;
        card.querySelector(".note-text").textContent = n.text || "见截图标注";
        if (n.transcript?.text) {
          const q = document.createElement("div");
          q.className = "note-quote";
          q.textContent = n.transcript.text;
          card.querySelector(".note-copy").append(q);
        }
        card.onclick = e => {
          if (e.target.closest(".ghost") || !window.getSelection().isCollapsed) return;
          jumpToNote(n);
        };
        const check = card.querySelector(".check");
        check.onclick = () => {
          n.status = n.status === "done" ? "open" : "done";
          renderNotes();
          fx.spring(check);
          saveFull();
        };
        card.querySelector(".delete").onclick=()=>deleteNote(view);
        const dot = document.createElement("button");
        dot.className = "timeline-dot";
        dot.title = `#${n.id} [${rangeLabel(n)}] ${n.kind} · ${n.text}`;
        dot.setAttribute("aria-label", dot.title);
        dot.onclick = () => jumpToNote(n, true);
        $("timelineTrack").append(dot);
        const view = {card, dot, note:n, body, check};
        noteViews.set(n.id, view);
        attachThumb(n);
        positionDot(view);
        return view;
      }

      // 只保存本次改动的状态，复用原批注、截图和时间轴节点。
      const completedBatch = new Map();
      const completeAll = $("btnCompleteAll");
      completeAll.onclick = event => {
        if (event.detail > 1) return; // 双击时避免第二次点击立刻撤销。
        const undo = completedBatch.size > 0;
        if (undo) {
          for (const [note, status] of completedBatch) note.status = status;
        } else {
          for (const note of state.notes) {
            if (note.status === "done") continue;
            completedBatch.set(note, note.status);
            note.status = "done";
          }
        }
        const count = completedBatch.size;
        if (!count) return;
        if (undo) completedBatch.clear();
        renderNotes();
        saveFull();
        toast(undo ? "已恢复 " + count + " 条待改批注" : "已完成 " + count + " 条批注");
      };

      function updateCompleteAll(open) {
        if (open) completedBatch.clear();
        const undo = completedBatch.size > 0;
        completeAll.disabled = !open && !undo;
        completeAll.classList.toggle("undo", undo);
        completeAll.querySelector("span").textContent = undo ? "撤销完成" : "一键完成";
        completeAll.querySelector("path").setAttribute("d", undo
          ? "M4 5v6h6m-6 0a8 8 0 1 1 2 7" : "M2 12l5 5L17 7m-6 9 2 2L23 8");
        completeAll.title = undo ? "将刚才完成的 " + completedBatch.size + " 条批注恢复为待改"
          : open ? "将当前视频的 " + open + " 条待改批注全部标为已完成" : "当前没有待改批注";
      }

      // 已有卡片、定位点和图片节点留在原位。仅新建批注需要插入 DOM。
      function renderNotes() {
        const list = $("notesList");
        let open = 0, visible = 0;
        const sorted = [...state.notes].sort((a,b) => a.seconds - b.seconds || a.id - b.id);
        let before = null;
        for (let i = sorted.length - 1; i >= 0; i--) {
          const n = sorted[i];
          let view = noteViews.get(n.id);
          if (!view) {
            view = createView(n);
            list.insertBefore(view.card, before);
          }
          updateStatus(view);
          before = view.card;
          if (!view.done) open++;
          if (!view.card.hidden) visible++;
        }
        $("totalCount").textContent = sorted.length;
        $("noteCount").textContent = sorted.length ? (open ? open + " 条待改" : "全部完成") : "";
        updateCompleteAll(open);
        $("emptyNotes").hidden = !!visible;
        if (!visible) {
          $("emptyTitle").textContent = sorted.length ? "当前筛选下暂无批注" : "还没有批注";
          $("emptyGuide").hidden = !!sorted.length;
        }
      }

      function positionDot({dot, note}) {
        const d = video.duration;
        dot.hidden = !Number.isFinite(d) || d <= 0 || note.seconds > d;
        if (!dot.hidden) dot.style.left = `${100 * note.seconds / d}%`;
      }
      function renderTimelineDots() {
        noteViews.forEach(positionDot);
      }

      // ── ai-video-review-tool .review 格式 ──
      // ── Playback ──
      const playBtn = $("btnPlay");
      const bar = $("subtitleBar");
      const noSub = "可拖入 SRT 或 VTT 字幕";
      const track = $("timelineTrack");
      const wrap = $("timelineWrap");
      let scrub = null, stepTarget = null, stepFlight = null, lastFrame = -1, lastProgress = -1;
      let lastSub;
      function paintTime(t) {
        const d = video.duration;
        const frame = frameOf(t);
        if (frame !== lastFrame) {
          lastFrame = frame;
          $("tcDisplay").textContent = timecode(t);
          $("composerTc").textContent = timecode(inPoint ?? composeAt ?? t);
          $("frameDisplay").textContent = `第 ${frame} 帧`;
        }
        const fraction = Number.isFinite(d) && d > 0 ? Math.min(1, t / d) : 0;
        if (fraction !== lastProgress) {
          lastProgress = fraction;
          $("timelineFill").style.transform = `scaleX(${fraction})`;
          $("timelineHead").style.transform = `translateX(${fraction * 100}%)`;
        }
        const sub = subAt(t);
        if (lastSub !== sub) {
          lastSub = sub;
          bar.textContent = sub?.text || (state.subtitles.length ? "（此处无口播）" : noSub);
          bar.classList.toggle("muted", !sub);
          bar.title = sub?.text || "";
          followCue(sub);
          $("prevCue").disabled = !adjacentCue(t, -1, sub);
          $("nextCue").disabled = !adjacentCue(t, 1, sub);
        }
      }
      function updateTick() {
        if (!scrub) paintTime(stepTarget ?? video.currentTime ?? 0);
      }
      function leaveNote(){
        selectNote(null);
        if(recalledShapes){recalledShapes=null;redraw()}
        if(editingId==null){
          composeAt=null;
          wasPlayingBeforeCompose=false;
          $("composerTc").textContent=timecode(inPoint ?? position);
        }
      }
      playBtn.onclick = () => {
        if (scrub) return;
        if (!video.paused) return video.pause();
        playVideo();
      };
      $("btnPrevF").onclick = () => stepFrame(-1 / FPS);
      $("btnNextF").onclick = () => stepFrame(1 / FPS);
      speed.onchange = () => { run("speed",{rate:Number(speed.value)}); speed.blur(); };
      function changeSpeed(direction){
        const index=Math.max(0,Math.min(speed.options.length-1,speed.selectedIndex+direction));
        if(index===speed.selectedIndex) return;
        speed.selectedIndex=index;
        speed.onchange();
      }
      const volume=$("volumeSlider"), mute=$("btnMute");
      let muted=false, audioSerial=0;
      function paintAudio(){
        const silent=muted || +volume.value===0;
        mute.setAttribute("aria-pressed",String(silent));
        mute.title=(silent?"取消静音":"静音")+"  M";
        mute.setAttribute("aria-label",mute.title);
        $("volumeText").textContent=volume.value+"%";
      }
      function updateAudio(){
        paintAudio();
        const serial=++audioSerial;
        bridge("audio",{volume:+volume.value/100,muted}).then(actual=>{
          if(serial===audioSerial){muted=actual;paintAudio()}
        }).catch(report);
      }
      mute.onclick=()=>{
        if(!+volume.value){volume.value=50;muted=false}
        else muted=!muted;
        updateAudio();
      };
      volume.oninput=()=>{muted=false;updateAudio()};
      volume.onchange=()=>volume.blur();

      // rAF paints the pointer independently of decoding. A completed preview
      // consumes the newest target, never a queue of discarded intermediate frames.
      function scrubTime(cx) {
        return clampTime((cx - scrub.left) / scrub.width * video.duration);
      }
      function previewScrub() {
        const s=scrub;
        if(!s) return;
        s.raf=0;
        paintTime(s.target);
        sendPreview(s);
      }
      function sendPreview(s){
        if(s.inFlight || s.sent===s.target) return;
        s.inFlight=true;
        s.sent=s.target;
        seekTo(s.sent,true).then(()=>{
          s.inFlight=false;
          if(scrub===s && s.sent!==s.target) sendPreview(s);
        });
      }
      const tip=$("timelineTip");
      wrap.addEventListener("pointermove",e=>{
        if(!project || scrub) return;
        const {left,width}=track.getBoundingClientRect();
        const x=Math.max(0,Math.min(width,e.clientX-left)), t=clampTime(x/width*video.duration);
        tip.firstElementChild.textContent=timecode(t);
        tip.lastElementChild.textContent=subAt(t)?.text.slice(0,60) || "";
        tip.hidden=false;
        tip.style.left=x+"px";
        tip.style.transform="translateX("+(-100*x/width)+"%)";
      });
      wrap.onpointerleave=()=>tip.hidden=true;
      wrap.addEventListener("pointerdown", e => {
        if (e.button !== 0 || scrub || editingId!=null || e.target.closest(".timeline-dot") ||
            !Number.isFinite(video.duration) || !video.duration) return;
        const {left, width} = track.getBoundingClientRect();
        tip.hidden=true;
        scrub = {left,width,pointerId:e.pointerId,resume:!video.paused,raf:0,inFlight:false};
        stepTarget=stepFlight=null;
        video.pause();
        leaveNote();
        if (e.isTrusted) wrap.setPointerCapture(e.pointerId);
        wrap.classList.add("dragging");
        scrub.target = scrubTime(e.clientX);
        scrub.raf = requestAnimationFrame(previewScrub);
      });
      window.addEventListener("pointermove", e => {
        if (!scrub || e.pointerId !== scrub.pointerId) return;
        scrub.target = scrubTime(e.clientX);
        if (!scrub.raf) scrub.raf = requestAnimationFrame(previewScrub);
      });
      function finishScrub(e) {
        if (!scrub || scrub.pointerId !== e.pointerId) return;
        const {resume, raf} = scrub;
        const target = e.type === "pointerup" ? scrubTime(e.clientX) : scrub.target;
        cancelAnimationFrame(raf);
        scrub = null;
        wrap.classList.remove("dragging");
        seekTo(target,false);
        if (resume) playVideo();
      }
      window.addEventListener("pointerup", finishScrub);
      window.addEventListener("pointercancel", finishScrub);
      wrap.addEventListener("lostpointercapture", finishScrub);

      // Tool & Color selection
      document.querySelectorAll("[data-tool]").forEach((btn) => {
        btn.onclick = () => {
          state.tool = btn.dataset.tool;
          document.querySelectorAll("[data-tool]").forEach(b => {
            b.classList.toggle("active-tool", b === btn);
            b.setAttribute("aria-pressed",String(b === btn));
          });
        };
      });
      document.querySelectorAll("[data-color]").forEach((btn) => {
        btn.onclick = () => {
          state.color = btn.dataset.color;
          document.querySelectorAll("[data-color]").forEach(b => {
            b.classList.toggle("active", b === btn);
            b.setAttribute("aria-pressed",String(b === btn));
          });
        };
      });
      function changeDrawing(clear){
        if(recalledShapes){leaveNote();return}
        if(!state.shapes.length) return;
        if(clear) state.shapes=[];
        else state.shapes.pop();
        redraw();
        suggestKind();
        saveDraft();
      }
      $("btnUndo").onclick=()=>changeDrawing(false);
      $("btnClearDraw").onclick=()=>changeDrawing(true);

      // Filter tabs
      document.querySelectorAll("[data-filter]").forEach((btn) => {
        btn.onclick = () => {
          if(state.filter!==btn.dataset.filter)fx.liquid(document.querySelector(".filter-tabs .active-tool"),btn);
          state.filter = btn.dataset.filter;
          document.querySelectorAll("[data-filter]").forEach(b => {
            b.classList.toggle("active-tool", b === btn);
            b.setAttribute("aria-pressed",String(b === btn));
          });
          renderNotes();
        };
      });

      // Keyboard events for marked text belong to the system input method.
      $("btnAddNote").onclick=()=>addNote();
      input.addEventListener("focus",beginCompose);
      input.addEventListener("keydown",e=>{
        if(e.defaultPrevented || e.isComposing || e.keyCode===229) return;
        if(e.key==="Escape"){
          e.preventDefault();
          if(editingId!=null) cancelEdit();
          else {
            input.blur();
            if(!captureDraft()){composeAt=null;wasPlayingBeforeCompose=false}
          }
          return;
        }
        if(e.key!=="Enter" || (e.shiftKey && !e.repeat)) return;
        e.preventDefault();
        if(!e.repeat) addNote(e.metaKey || e.ctrlKey);
      });
      $("resumeAfterNote").onchange=e=>{
        run("resumeAfterNote",{enabled:e.target.checked});
        e.target.blur();
      };
      window.undoReview=()=>{
        const focused=document.activeElement;
        if(!project || keys.open || document.body.classList.contains("blocked") ||
           (focused.matches("textarea,input,select") && (focused!==input || input.value))) return false;
        if(state.shapes.length && !recalledShapes) changeDrawing(false);
        else if(deleted) undoDelete();
        else return false;
        return true;
      };
      document.addEventListener("keydown",e=>{
        if(!project || e.defaultPrevented || e.isComposing || e.keyCode===229 ||
           document.body.classList.contains("blocked") || keys.open) return;
        if(!menu.hidden){
          if(e.key==="Escape"){menuOpen(false);moreBtn.focus()}
          return;
        }
        const key=e.key.toLowerCase(), cmd=e.metaKey || e.ctrlKey;
        if(cmd && !e.altKey){
          if(key==="z" && !e.shiftKey){
            if(window.undoReview()) e.preventDefault();
          }else if(key==="s" && !e.shiftKey){
            e.preventDefault();if(!e.repeat) $("btnSaveFolder").click();
          }else if(key==="r" && e.shiftKey){
            e.preventDefault();if(!e.repeat) $("btnReveal").click();
          }else if(key==="f" && !e.shiftKey && !(e.metaKey && e.ctrlKey)){
            e.preventDefault();if(!e.repeat) window.findCaption();
          }
          return;
        }
        if(cmd) return;
        if(key==="escape"){
          if(editingId!=null) cancelEdit();
          else if($("notePanel").hidden) showPanel("notePanel");
          else return;
          e.preventDefault();
          return;
        }
        if(document.activeElement.matches("textarea,input,select,[contenteditable]")) return;
        if(e.altKey){
          if(!e.shiftKey && (key==="arrowup" || key==="arrowdown")){
            e.preventDefault();adjacentNote(key==="arrowup"?-1:1);
          }
          return;
        }
        if(key==="?"){e.preventDefault();showKeys();return}
        if(key==="arrowleft" || key==="arrowright"){
          e.preventDefault();
          stepFrame((key==="arrowleft"?-1:1)*(e.shiftKey?1:1/FPS));
          return;
        }
        if(e.shiftKey) return;
        const actions={
          " ":()=>playBtn.click(),
          j:()=>{if(editingId==null && !scrub){leaveNote();seekTo(position-3)}},
          k:()=>video.pause(),l:()=>video.paused ? playVideo() : changeSpeed(1),
          "[":()=>changeSpeed(-1),"]":()=>changeSpeed(1),
          arrowup:()=>seekCue(-1),arrowdown:()=>seekCue(1),
          i:()=>markRange("in"),o:()=>markRange("out"),
          n:()=>input.focus({preventScroll:true}),m:()=>mute.click(),
          c:()=>$("btnSearch").click(),f:()=>expand.click()
        };
        if(/^[1-4]$/.test(key)){
          e.preventDefault();
          document.querySelectorAll("[data-tool]")[+key-1].click();
          return;
        }
        const action=actions[e.code==="Space"?" ":key];
        if(action){e.preventDefault();if(!e.repeat) action()}
      });
      // The ruler is a canvas. Repaint its colors without touching playback or annotations.
      const map = $("timelineMap");
      window.addEventListener("themechange", drawRuler);
      function drawRuler() {
        const w = track.clientWidth, h = track.clientHeight;
        if (!w || !h) return;
        const d = video.duration, ratio = Math.min(devicePixelRatio || 1, 2);
        map.width = Math.round(w * ratio);
        map.height = Math.round(h * ratio);
        const g = map.getContext("2d");
        g.scale(ratio, ratio);
        const valid = !!state.objectUrl && Number.isFinite(d) && d > 0;
        const colors = getComputedStyle(map);
        const color = name => colors.getPropertyValue(name).trim();
        g.fillStyle = color(valid ? "--ruler" : "--raised");
        g.fillRect(0, 27, w, 12);
        if (!valid) {
          g.fillStyle = color("--tick");
          for (let x = 0; x < w; x += 12) g.fillRect(x, x%60 ? 19 : 15, 1, x%60 ? 4 : 8);
          return;
        }
        const wanted = d * 80 / w;
        const major = [1,2,5,10,15,20,30,60,90,120,180,300,600,900,1200,1800,3600,7200,14400].find(s => s >= wanted) || Math.ceil(wanted/3600)*3600;
        const minor = major / (major/5 === Math.floor(major/5) ? 5 : 4);
        g.font = '11px Menlo, Consolas, monospace';
        g.textBaseline = "top";
        const majorColor=color("--sub"), minorColor=color("--tick"), labelColor=color("--ruler-text");
        for (let i=0; i * minor <= d; i++) {
          const t=i * minor, x=Math.round(t/d * w);
          const full = i % Math.round(major/minor) === 0;
          g.fillStyle = full ? majorColor : minorColor;
          g.fillRect(x, full ? 15 : 19, 1, full ? 8 : 4);
          if (full && x + 20 < w) {
            g.fillStyle = labelColor;
            g.fillText(timecode(t).split(".")[0], x ? x-16 : x+7, 1);
          }
        }
        g.fillStyle = color("--cue");
        for (const cue of state.subtitles) {
          if (cue.start >= d) break;
          const start = Math.round(w * cue.start / d);
          const end = Math.min(w, Math.round(w * cue.end / d));
          g.fillRect(start, 27, Math.max(1, end-start-1), 12);
        }
      }
      function syncSubtitleTools() {
        const n = state.subtitles.length;
        $("ccText").textContent = n ? "字幕 " + n + " 条" : "挂载字幕";
        $("btnOpenSrt").classList.toggle("loaded", !!n);
        $("btnOpenSrt").title = n ? "已挂载 " + n + " 条字幕，点击更换" : "挂载 SRT / VTT 字幕";
        lastSub = undefined;
        drawRuler();
      }
      function cueIndex(t, dir, sub) {
        // 对齐实际字幕起点，兼容字幕间隙。
        const cues = state.subtitles;
        let lo = 0, hi = cues.length;
        const pivot = sub ? sub.start : t;
        while (lo < hi) {
          const mid = (lo + hi) >>> 1;
          if (cues[mid].start < pivot || (dir > 0 && cues[mid].start === pivot)) lo = mid + 1;
          else hi = mid;
        }
        return dir > 0 ? lo : lo - 1;
      }
      function adjacentCue(t, dir, sub) {
        const cue = state.subtitles[cueIndex(t, dir, sub)];
        return cue && cue.start < video.duration && state.objectUrl ? cue : null;
      }
      function jumpCue(cue){
        if(!cue || scrub || !video.readyState || editingId!=null) return;
        video.pause();
        leaveNote();
        seekTo(Math.ceil(cue.start*nativeRate-0.02)/nativeRate);
      }
      function seekCue(dir) {
        const t=stepTarget ?? position;
        jumpCue(adjacentCue(t, dir, subAt(t)));
      }
      $("prevCue").onclick = () => seekCue(-1);
      $("nextCue").onclick = () => seekCue(1);
      if ("ResizeObserver" in window) new ResizeObserver(drawRuler).observe(track);
      else window.addEventListener("resize",drawRuler);

      // Secondary panels replace the list only. The composer and video stay mounted.
      const cueRows=new Map(), cueSearch=$("cueSearch");
      let currentCueRow=null, reference=null, currentReferenceRow=null;
      function showPanel(id){
        const changed=$(id).hidden;
        for(const panel of document.querySelectorAll(".side-panel")) panel.hidden=panel.id!==id;
        if(changed && project)fx.fold($(id),id==="notePanel");
        $("btnSearch").setAttribute("aria-expanded",String(id==="cuePanel"));
        if(id==="cuePanel"){
          renderCues();
          cueSearch.focus({preventScroll:true});
          cueSearch.select();
        }else cueSearch.blur();
      }
      document.querySelectorAll(".back-notes").forEach(b=>b.onclick=()=>showPanel("notePanel"));
      window.findCaption=()=>{if(project && !keys.open) showPanel("cuePanel")};
      $("btnSearch").onclick=()=>$("cuePanel").hidden ? window.findCaption() : showPanel("notePanel");
      function followCue(cue){
        if($("cuePanel").hidden) return;
        currentCueRow?.classList.remove("current");
        currentCueRow=cueRows.get(cue);
        if(!currentCueRow) return;
        currentCueRow.classList.add("current");
        currentCueRow.scrollIntoView({block:"nearest"});
      }
      function panelHint(list,text){
        const hint=document.createElement("p");
        hint.className="panel-hint";
        hint.textContent=text;
        list.replaceChildren(hint);
      }
      function renderCues(){
        const list=$("cueList"), query=cueSearch.value.trim().toLowerCase();
        const nodes=document.createDocumentFragment();
        cueRows.clear();
        for(const cue of state.subtitles){
          if(query && !cue.text.toLowerCase().includes(query)) continue;
          const row=document.createElement("button"), time=document.createElement("time");
          row.className="cue-row";
          time.textContent=timecode(Math.ceil(cue.start*nativeRate-0.02)/nativeRate);
          row.append(time,document.createTextNode(cue.text));
          row.onclick=()=>{cueSearch.blur();jumpCue(cue)};
          nodes.append(row);
          cueRows.set(cue,row);
        }
        $("cueCount").textContent=cueRows.size+" / "+state.subtitles.length;
        list.replaceChildren(nodes);
        if(!cueRows.size) panelHint(list,state.subtitles.length?"没有匹配的口播":"在顶部挂载 SRT 或 VTT 字幕，也可拖入字幕文件。");
        followCue(subAt(position));
      }
      cueSearch.oninput=renderCues;
      cueSearch.onkeydown=e=>{
        if(e.isComposing || e.keyCode===229) return;
        if(e.key==="Enter"){
          e.preventDefault();
          if(!e.repeat) cueRows.values().next().value?.click();
        }
      };

      const compareSelect=$("compareSelect"), compareList=$("compareList");
      $("btnCompareTab").onclick=()=>showPanel("comparePanel");
      $("btnCompare").onclick=async()=>{
        if(!project) return;
        const session=project;
        showPanel("comparePanel");
        if(!reference) panelHint(compareList,"从本机历史记录选择上一版，或选择旧版 .review 文件夹。核验结果保存在当前版本。");
        try {
          const rows=await bridge("compareList");
          if(project!==session) return;
          compareSelect.replaceChildren(new Option("选择历史记录…",""));
          for(const row of rows){
            const option=new Option(row.name+" · "+row.total+" 条",row.id);
            option.title=row.folder;
            compareSelect.add(option);
          }
          compareSelect.value=reference?.id || "";
        }catch(e){report(e)}
      };
      async function openReference(id){
        if(compareSelect.disabled) return;
        const session=project;
        $("pickReference").disabled=compareSelect.disabled=true;
        try{
          const source=await bridge("compareOpen",id?{id}:{pick:true});
          if(!source || project!==session) return;
          reference={...source,id,notes:JSON.parse(source.notes)};
          renderReference();
        }catch(e){if(session===project) report(e)}
        finally{
          if(project===session){
            compareSelect.value=reference?.id || "";
            $("pickReference").disabled=compareSelect.disabled=false;
            compareSelect.blur();
          }
        }
      }
      compareSelect.onchange=()=>{if(compareSelect.value) openReference(compareSelect.value)};
      $("pickReference").onclick=()=>openReference("");
      function renderReference(){
        const {key,name,notes}=reference, checked=new Set(verified[key] ?? []);
        const count=()=>$("verifiedCount").textContent=notes.filter(n=>checked.has(n.id)).length+" / "+notes.length+" 已通过";
        count();
        referenceThumbs.disconnect();
        currentReferenceRow=null;
        compareList.replaceChildren();
        $("compareSource").hidden=$("btnCompareTab").hidden=false;
        $("compareSource").title=$("compareSource").textContent=name;
        if(!notes.length) panelHint(compareList,"该版本暂无已提交的批注。");
        for(const n of notes){
          const card=document.createElement("article"), jump=document.createElement("button");
          card.className="reference-card";
          jump.className="reference-jump";
          jump.innerHTML="<time></time><span></span><p></p>";
          jump.children[0].textContent="#"+n.id+" · "+rangeLabel(n);
          jump.children[1].textContent=n.kind+" · 旧版"+(n.status==="done"?"已完成":"待改");
          jump.children[2].textContent=n.text;
          jump.title="在当前视频定位到 "+n.time;
          jump.onclick=()=>{
            if(editingId!=null) return toast("请先保存或取消当前编辑");
            video.pause();
            leaveNote();
            seekTo(n.seconds);
            currentReferenceRow?.classList.remove("current");
            currentReferenceRow=card;
            card.classList.add("current");
            if(n.seconds>lastTime()) toast("旧版时间超出本片，已定位到末帧");
          };
          if(n.shot){
            const img=document.createElement("img");
            img.dataset.id=n.id;
            img.dataset.key=key;
            img.decoding="async";
            img.alt="旧版截图 #"+n.id;
            jump.append(img);
            referenceThumbs.observe(img);
          }
          const label=document.createElement("label"), box=document.createElement("input");
          label.className="reference-check";
          box.type="checkbox";
          box.checked=checked.has(n.id);
          box.onchange=()=>{
            if(box.checked) checked.add(n.id);
            else checked.delete(n.id);
            verified[key]=[...checked];
            count();
            saveDraft();
            box.blur();
          };
          label.append(box,"已核验通过");
          card.append(jump,label);
          compareList.append(card);
        }
        compareList.scrollTop=0;
        fx.stack(compareList,".reference-card");
      }

      const menu = $("moreActions"), moreBtn = $("btnMore"), keys = $("shortcuts");
      function menuOpen(open) {
        menu.hidden = !open;
        if(open)fx.fold(menu);
        moreBtn.setAttribute("aria-expanded",String(open));
      }
      moreBtn.onclick = () => menuOpen(menu.hidden);
      menu.addEventListener("click",e => { if (e.target.closest("button")) menuOpen(false); });
      document.addEventListener("pointerdown",e => { if (!menu.hidden && !e.target.closest(".menu-anchor")) menuOpen(false); });
      document.addEventListener("focusin",e => { if (!menu.hidden && !e.target.closest(".menu-anchor")) menuOpen(false); });
      function showKeys() {
        menuOpen(false);
        if (!keys.open){keys.showModal();fx.enter(keys)}
      }
      $("btnShortcuts").onclick = $("btnKeys").onclick = showKeys;
      keys.addEventListener("click", e => {
        const box = keys.getBoundingClientRect();
        if (e.clientX < box.left || e.clientX > box.right || e.clientY < box.top || e.clientY > box.bottom) keys.close();
      });
      if (!/Mac|iPhone|iPad/.test(navigator.platform))
        document.querySelectorAll(".cmd").forEach(k => k.textContent = "Ctrl");
      const expand = $("btnExpand");
      // One ordered writer. A full revision supersedes a pending draft, never the reverse.
      let dirty=false, needsFull=false, pending=null, delayed=null, retryImages=false;
      const refreshShots=new Set();
      function status(msg,error=false){
        $("saveState").textContent=msg;
        $("saveState").classList.toggle("warning",error);
        $("saveState").title=error ? "点击重试，或从更多菜单导出副本" : "立即保存审片记录  ⌘S";
      }
      function serialize(full=true){
        const active=captureDraft();
        const payload={draft:editingId==null?active:heldDraft,editDraft:editingId==null?null:active,verified};
        if(full) Object.assign(payload,{notes:state.notes,nextId:state.nextId});
        return JSON.stringify(payload);
      }
      function saveDraft(){
        if(!project) return;
        dirty=true;
        clearTimeout(delayed);
        status("保存中");
        delayed=setTimeout(()=>flush().catch(report),360);
      }
      function saveFull(){flush(true).catch(report)}
      async function flush(full=false){
        if(!project) return;
        clearTimeout(delayed);
        delayed=null;
        if(full) dirty=needsFull=true;
        if(pending) return pending;
        if(!dirty) return;
        status("保存中");
        pending=(async()=>{
          while(dirty && (!delayed || needsFull)){
            const all=needsFull, refresh=all?[...refreshShots]:[];
            dirty=needsFull=false;
            if(all) refreshShots.clear();
            try{
              if(all){
                const result=await bridge("save",{raw:serialize(),refreshShots:refresh});
                const ids=new Set(result.ids);
                for(const n of state.notes){
                  if(refreshShots.has(n.id)) continue;
                  if(ids.has(n.id)){
                    n.shot="shots/"+n.id+".jpg";
                    attachThumb(n);
                  }
                }
                retryImages=!!result.missing.length;
                if(retryImages) toast("部分截图未生成，文字与标注已保存。点右上角重试",3800);
              }else await bridge("saveDraft",{raw:serialize(false)});
              if(!dirty) status(retryImages?"文字已存 · 重试截图":"已自动保存",retryImages);
            }catch(e){
              dirty=true;
              needsFull=needsFull || all;
              for(const id of refresh) refreshShots.add(id);
              status("保存失败 · 重试",true);
              throw e;
            }
          }
        })().finally(()=>pending=null);
        return pending;
      }
      window.finishEditing=async()=>{
        if(!project) return 0;
        if(busyAdding || state.drawing) throw Error("正在标注，请稍后重试");
        await video.pause();
        document.body.classList.add("saving");
        try {await flush(true)} finally {document.body.classList.remove("saving")}
        return position;
      };
      input.addEventListener("input",e=>{
        if(!video.paused) beginCompose();
        if(!e.isComposing) suggestKind();
        saveDraft();
      });
      kind.onchange=()=>{
        kindLocked=true;
        kind.classList.remove("suggested");
        if(captureDraft()) saveDraft();
        kind.blur();
      };
      $("saveState").onclick=()=>$("btnSaveFolder").click();

      // Images lose their DOM source off screen. Cache just 32 small JPEG data URLs,
      // shared with the independent, namespaced old-version previews.
      const thumbCache=new Map();
      function cacheThumb(key,data){
        thumbCache.delete(key);
        thumbCache.set(key,data);
        if(thumbCache.size>32) thumbCache.delete(thumbCache.keys().next().value);
      }
      function updateThumbs(entries){
        for(const entry of entries){
          const image=entry.target;
          if(!entry.isIntersecting || !image.isConnected){
            image.visible=false;
            image.removeAttribute("src");
            continue;
          }
          image.visible=true;
          if(image.loadingNow || image.hasAttribute("src")) continue;
          const id=Number(image.dataset.id), key=image.dataset.key, cacheKey=key?key+":"+id:id;
          const cached=thumbCache.get(cacheKey);
          if(cached){
            cacheThumb(cacheKey,cached);
            image.src=cached;
            continue;
          }
          image.loadingNow=true;
          const session=project;
          bridge(key?"compareImage":"thumbnail",key?{id,key}:{id}).then(data=>{
            if(session!==project || !image.isConnected) return;
            cacheThumb(cacheKey,data);
            if(image.visible) image.src=data;
          }).catch(()=>{image.alt="截图不可用"}).finally(()=>image.loadingNow=false);
        }
      }
      const visibleThumbs=new IntersectionObserver(updateThumbs,{root:$("notesList"),rootMargin:"120px"});
      const referenceThumbs=new IntersectionObserver(updateThumbs,{root:compareList,rootMargin:"100px"});
      function attachThumb(n){
        const view=noteViews.get(n.id);
        if(!view || !n.shot || view.image) return;
        const img=document.createElement("img");
        img.className="note-thumb";
        img.alt="批注 "+n.id;
        img.dataset.id=n.id;
        img.decoding="async";
        view.image=img;
        view.body.append(img);
        visibleThumbs.observe(img);
      }
      function cleanSession(){
        clearTimeout(delayed);
        clearTimeout(toast._t);
        $("toast").classList.remove("show");
        $("toast").textContent="";
        menuOpen(false);
        ++motion; ++seekSerial;
        pausedPromise=Promise.resolve();
        dirty=needsFull=retryImages=false;pending=delayed=null;
        refreshShots.clear();
        clearDeletion();
        completedBatch.clear();
        thumbCache.clear();
        referenceThumbs.disconnect();
        compareList.replaceChildren();
        compareSelect.replaceChildren(new Option("选择历史记录…",""));
        compareSelect.disabled=$("pickReference").disabled=false;
        $("compareSource").hidden=$("btnCompareTab").hidden=true;
        $("compareSource").textContent=$("compareSource").title=$("verifiedCount").textContent="";
        reference=currentReferenceRow=currentCueRow=heldDraft=null;
        verified={};
        cueRows.clear();
        cueSearch.value="";
        $("cueList").replaceChildren();
        showPanel("notePanel");
        ++audioSerial;
        tip.hidden=true;
        if(scrub) cancelAnimationFrame(scrub.raf);
        scrub=stepTarget=stepFlight=activePointer=null;
        wrap.classList.remove("dragging");
        visibleThumbs.disconnect();
        for(const v of noteViews.values())removeView(v);
        Object.assign(state,{videoName:"",objectUrl:null,subtitles:[],notes:[],nextId:1,
          filter:"all",activeNoteId:null,shapes:[],drawing:null});
        project="";position=0;lastFrame=-1;lastProgress=-1;
        video.readyState=0;video.duration=0;video.seeking=false;
        subEnds=[];lastSub=undefined;
        input.disabled=true;
        restoreDraft(null);
        $("speedSelect").value="1";
        $("fileName").textContent="未加载视频";
        $("fileName").removeAttribute("title");
        $("fileMeta").textContent="在本机审片";
        $("durationDisplay").textContent="00:00.00";
        $("videoBox").classList.add("hidden");
        $("emptyDrop").style.display="";
        canvas.width=canvas.height=1;
        for(const id of controls) $(id).disabled=true;
        document.querySelector('[data-filter="all"]').click();
        showPlaying(false);status("");syncSubtitleTools();paintTime(0);redraw();
      }
      window.useCaptions=text=>{ loadSubtitleText(text); return state.subtitles.length; };
      window.setMovieEngine=(meta,fps,duration,ratio)=>{
        if(!project)return;
        nativeRate=fps;
        FPS=Math.round(fps);
        video.duration=duration;
        $("durationDisplay").textContent=timecode(duration);
        $("fileMeta").textContent=$("fileMeta").title=meta;
        $("videoBox").style.setProperty("--ratio",ratio);
        renderTimelineDots();paintTime(position);sendBounds();redraw();
      };
      window.loadProject=p=>{
        cleanSession();
        if(!p) return true;
        const previous=JSON.parse(p.session);
        project=p.id;
        nativeRate=p.fps;
        FPS=Math.round(p.fps);
        Object.assign(state,{videoName:p.name,objectUrl:true,nextId:previous.nextId,notes:previous.notes});
        for(const n of state.notes) n.shapes??=[];
        video.duration=p.duration;video.readyState=2;position=p.position;
        $("fileName").textContent=$("fileName").title=p.name;
        $("fileMeta").textContent=$("fileMeta").title=p.meta;
        $("durationDisplay").textContent=timecode(video.duration);
        $("emptyDrop").style.display="none";
        $("videoBox").classList.remove("hidden");
        $("videoBox").style.setProperty("--ratio",p.ratio);
        for(const id of controls) $(id).disabled=false;
        input.disabled=false;
        $("resumeAfterNote").checked=p.resumeAfterNote!==false;
        muted=!!p.muted;
        volume.value=Math.round((p.volume ?? 1)*100);
        paintAudio();
        verified=previous.verified ?? {};
        const editing=previous.editDraft && state.notes.some(n=>n.id===previous.editDraft.editingId);
        const draft=editing ? previous.editDraft : previous.draft;
        heldDraft=editing ? previous.draft : null;
        restoreDraft(draft);
        if(draft) seekTo(draft.seconds);
        retryImages=state.notes.some(n=>!n.shot);
        status(retryImages?"重试截图":(state.notes.length||previous.draft?"已自动保存":"自动保存已开启"),retryImages);
        lastFrame=-1;
        if(p.srt) loadSubtitleText(p.srt,true);
        syncSubtitleTools();renderNotes();renderTimelineDots();paintTime(position);sendBounds();redraw();
        if(editing) selectNote(noteViews.get(editingId).note,true);
        return true;
      };
      const controls=["btnPlay","btnPrevF","btnNextF","btnAddNote","btnSaveFolder","btnCopyAI","btnDownloadJson","btnReveal","btnSearch","btnCompare","btnMute","volumeSlider"];
      $("btnOpenVideo").onclick=$("emptyDrop").onclick=()=>run("open");
      $("btnOpenSrt").onclick=()=>run("subtitles");
      $("btnClearCache").onclick=()=>run("closeMovie");
      $("btnSaveFolder").onclick=async()=>{
        const session=project;
        try{
          await flush(true);
          if(project===session && !retryImages) toast("已保存审片记录");
        }catch(e){report(e)}
      };
      $("btnReveal").onclick=async()=>{
        const session=project;
        try{await flush(true);if(project===session) await bridge("reveal")}catch(e){report(e)}
      };
      $("btnCopyAI").onclick=async()=>{
        if(!state.notes.length) return toast("请先添加批注");
        try{await flush();await bridge("copy");toast("已复制完整修改单")}catch(e){report(e)}
      };
      $("btnDownloadJson").onclick=async()=>{
        if(!state.notes.length&&!captureDraft()&&!dirty) return toast("请先添加批注");
        try{
          if(pending) await pending.catch(()=>{});
          if(await bridge("export",{raw:serialize()})) toast("已导出审片副本");
        }catch(e){report(e)}
      };
      window.appToast=toast;
      window.draggingFiles=on=>{
        const overlay=$("dropOverlay");
        overlay.classList.toggle("show",on);
        if(on)fx.enter(overlay);
      };
      window.fullScreenState=on=>{
        document.body.classList.toggle("expanded",on);
        $("btnExpand").title=on?"退出全屏  F":"全屏  F";
      };

      expand.onclick=()=>run("fullscreen");
      window.lockReview=locked=>{
        document.body.classList.toggle("blocked",locked);
        document.querySelector(".shell").inert=locked;
      };
      cleanSession();
      run("ready");
    })();
