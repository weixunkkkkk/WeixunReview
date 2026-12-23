(() => {
      // Native player and file access are scoped to the currently open movie.
      let FPS = 30, nativeRate = 30, project = "", position = 0, seekSerial = 0, motion = 0;
      const $ = id => document.getElementById(id);
      const bridge = (op,data={}) => window.webkit.messageHandlers.review.postMessage({op, project, ...data});
      const report = err => toast(String(err?.message || err).replace(/^Error: /,""),4000);
      const run = (op,data) => bridge(op,data).catch(report);
      const noteViews = new Map();
      let pausedPromise = Promise.resolve(), busyAdding = false;
      const video = {
        duration:0, paused:true, readyState:0, seeking:false,
        get currentTime(){ return position; },
        set currentTime(t){ seekTo(t,false); },
        fastSeek(t){ seekTo(t,true); },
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
        if (!video.readyState || scrub) return;
        ++motion;
        leaveNote();
        showPlaying(true);
        run("play",{rate:Number($("speedSelect").value)});
      }
      function seekTo(t,preview){
        if (!video.readyState) return;
        const serial=++seekSerial;
        position=Math.max(0,Math.min(video.duration,t));
        video.seeking=true;
        if (!scrub) paintTime(position);
        bridge("seek",{time:position,preview}).then(actual=>{
          if(serial!==seekSerial) return;
          position=actual;
          video.seeking=false;
          updateTick();
        }).catch(e=>{
          if(serial===seekSerial){video.seeking=false;report(e)}
        });
      }
      function stepFrame(delta){
        if(scrub || !video.readyState) return;
        video.pause();
        leaveNote();
        const frame=frameOf(position);
        video.currentTime=Math.abs(Math.abs(delta)-1/FPS)<1e-7
          ? (frame+Math.sign(delta))/nativeRate : position+delta;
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
        const count = state.shapes.length;
        const hint = count ? `已标注 ${count} 处` : "画面无标注";
        if ($("drawCountHint").textContent !== hint) $("drawCountHint").textContent = hint;
        $("drawCountHint").classList.toggle("marked", count > 0);
        const visible = count > 0 || !!state.drawing;
        canvas.classList.toggle("marked", visible);
        if (!visible) return;
        const w = canvas.width, h = canvas.height;
        ctx.clearRect(0, 0, w, h);
        const scale = Math.max(1, w / 900);
        for (const s of state.shapes) drawShape(ctx, s, w, h, scale);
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
        video.pause();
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
          state.shapes.push(s); saveDraft(true);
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

      // ── Notes CRUD ──
      async function addNote() {
        if(busyAdding || !project) return;
        const text = $("noteInput").value.trim();
        if (!text && !state.shapes.length) return toast("请先输入修改意见或在画面上标注");
        if (scrub || stepTarget != null || video.seeking || video.readyState < 2)
          return toast("正在定位画面，请等当前帧显示后再提交");
        busyAdding=true;
        await video.pause();
        busyAdding=false;
        const t = frameOf(video.currentTime)/nativeRate;
        const id = state.nextId++;
        // 提交后换用新数组，已落笔的图形保持只读，无需序列化复制整条笔迹。
        const shapes = state.shapes;
        const sub = subAt(t);
        const note = {
          id, time: timecode(t), seconds: Number(t.toFixed(6)), frame: frameOf(t),
          kind: $("kindSelect").value, status: "open",
          text: text || "（见画面标注位置）",
          mark: primaryMark(shapes), shapes,
          transcript: sub ? { text: sub.text } : null, shot: null,
        };
        state.notes.push(note);
        state.shapes = [];
        $("noteInput").value = "";
        $("noteInput").blur();
        renderNotes();
        selectNote(note, true);
        redraw();
        toast(`已添加批注 #${id}（${note.time}）`);
        saveDraft();
      }

      function selectNote(note, reveal = false) {
        noteViews.get(state.activeNoteId)?.card.classList.remove("active");
        state.activeNoteId = note?.id ?? null;
        const view = noteViews.get(state.activeNoteId);
        if (!view) return;
        view.card.classList.add("active");
        if (reveal && !view.card.hidden) {
          requestAnimationFrame(() => {
            if (view.card.isConnected && state.activeNoteId === note.id)
              view.card.scrollIntoView({block:"nearest", behavior:"instant"});
          });
        }
      }

      function jumpToNote(note, reveal = false) {
        if (!video.readyState) return;
        video.pause();
        stepTarget = null;
        video.currentTime = note.seconds;
        paintTime(note.seconds);
        selectNote(note, reveal);
        state.shapes = note.shapes ? note.shapes.slice() : [];
        redraw();
      }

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
            <button class="ghost check"></button><button class="ghost delete" title="删除" aria-label="删除批注"><svg class="icon i-close" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 6l12 12M18 6 6 18"/></svg></button>
          </div>
          <div class="note-body"><div class="note-copy"><p class="note-text"></p></div></div>`;
        const body = card.querySelector(".note-body");
        card.querySelector(".note-idx").textContent = `#${n.id}`;
        card.querySelector(".tc-chip").textContent = n.time;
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
          saveDraft();
        };
        card.querySelector(".delete").onclick = () => {
          state.notes = state.notes.filter(x => x !== n);
          if (state.activeNoteId === n.id) clearOverlay();
          removeView(view);
          renderNotes();
          saveDraft();
        };
        const dot = document.createElement("button");
        dot.className = "timeline-dot";
        dot.title = `#${n.id} [${n.time}] ${n.kind} · ${n.text}`;
        dot.setAttribute("aria-label", dot.title);
        dot.onclick = () => jumpToNote(n, true);
        $("timelineTrack").append(dot);
        const view = {card, dot, note:n, body, check};
        noteViews.set(n.id, view);
        attachThumb(n);
        positionDot(view);
        return view;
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
      let scrub = null, stepTarget = null, lastFrame = -1, lastProgress = -1;
      let lastSub;
      function paintTime(t) {
        const d = video.duration;
        const frame = frameOf(t);
        if (frame !== lastFrame) {
          lastFrame = frame;
          $("tcDisplay").textContent = $("composerTc").textContent = timecode(t);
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
          $("prevCue").disabled = !adjacentCue(t, -1, sub);
          $("nextCue").disabled = !adjacentCue(t, 1, sub);
        }
      }
      function updateTick() {
        if (!scrub) paintTime(stepTarget ?? video.currentTime ?? 0);
      }
      function clearOverlay() {
        if (state.activeNoteId != null) selectNote(null);
        if (!state.shapes.length && !state.drawing) return;
        state.shapes = [];
        state.drawing = null;
        redraw();
      }
      // 浏览已保存的批注后离开该帧，只收起回显图形，保留未提交的手绘内容。
      function leaveNote() {
        if (state.activeNoteId == null) return;
        const original = noteViews.get(state.activeNoteId)?.note.shapes || [];
        if (original.length === state.shapes.length && original.every((s,i) => s === state.shapes[i]))
          clearOverlay();
        else selectNote(null);
      }
      playBtn.onclick = () => {
        if (scrub) return;
        if (!video.paused) return video.pause();
        if (stepTarget != null) { video.currentTime = stepTarget; stepTarget = null; }
        playVideo();
      };
      $("btnPrevF").onclick = () => stepFrame(-1 / FPS);
      $("btnNextF").onclick = () => stepFrame(1 / FPS);
      $("speedSelect").onchange = e => { run("speed",{rate:Number(e.target.value)}); e.target.blur(); };

      // 拖动时指针和时间码跟手；预览最多每 100 ms 请求一次，不打断在途解码。
      // 松开后用精确时间再定位，恢复拖动前的播放状态。
      function scrubTime(cx) {
        return Math.max(0, Math.min(1, (cx - scrub.left) / scrub.width)) * video.duration;
      }
      function previewScrub(now) {
        if (!scrub) return;
        scrub.raf = 0;
        const t = scrub.target;
        paintTime(t);
        if (now - scrub.last < 100 || video.seeking) return;
        scrub.last = now;
        if (typeof video.fastSeek === "function") video.fastSeek(t);
        else video.currentTime = t;
      }
      wrap.addEventListener("pointerdown", e => {
        if (e.button !== 0 || scrub || e.target.closest(".timeline-dot") ||
            !Number.isFinite(video.duration) || !video.duration) return;
        const {left, width} = track.getBoundingClientRect();
        scrub = {left, width, pointerId:e.pointerId, resume:!video.paused, last:-Infinity, raf:0};
        stepTarget = null;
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
        video.currentTime = target;
        paintTime(target);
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
      $("btnUndo").onclick = () => { state.shapes.pop(); redraw(); saveDraft(true); };
      $("btnClearDraw").onclick = () => { state.shapes = []; redraw(); saveDraft(true); };

      // Filter tabs
      document.querySelectorAll("[data-filter]").forEach((btn) => {
        btn.onclick = () => {
          state.filter = btn.dataset.filter;
          document.querySelectorAll("[data-filter]").forEach(b => {
            b.classList.toggle("active-tool", b === btn);
            b.setAttribute("aria-pressed",String(b === btn));
          });
          renderNotes();
        };
      });

      // Add note & Keyboard shortcuts
      $("btnAddNote").onclick = addNote;
      $("noteInput").addEventListener("keydown", (e) => {
        if ((e.metaKey || e.ctrlKey) && e.key === "Enter") { e.preventDefault(); addNote(); }
      });

      document.addEventListener("keydown", (e) => {
        if (document.body.classList.contains('blocked') || e.isComposing || keys.open) return;
        if (!menu.hidden) {
          if (e.key === "Escape") { menuOpen(false); moreBtn.focus(); }
          return;
        }
        if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "z" && (document.activeElement !== $("noteInput") || !$("noteInput").value)) {
          e.preventDefault(); state.shapes.pop(); redraw(); saveDraft(true); return;
        }
        if (["TEXTAREA", "INPUT", "SELECT"].includes(document.activeElement.tagName)) return;
        if (e.metaKey || e.ctrlKey || e.altKey) return;
        if (e.key === "?") { e.preventDefault(); showKeys(); return; }
        if (e.key.toLowerCase() === "f" && !expand.hidden) { e.preventDefault(); if (!e.repeat) expand.click(); return; }
        if (e.code === "Space") { e.preventDefault(); $("btnPlay").click(); }
        else if (e.key === "ArrowLeft") { e.preventDefault(); stepFrame(e.shiftKey ? -1 : -1 / FPS); }
        else if (e.key === "ArrowRight") { e.preventDefault(); stepFrame(e.shiftKey ? 1 : 1 / FPS); }
        else if (e.key === "1") document.querySelector('[data-tool="rect"]').click();
        else if (e.key === "2") document.querySelector('[data-tool="arrow"]').click();
        else if (e.key === "3") document.querySelector('[data-tool="circle"]').click();
        else if (e.key === "4") document.querySelector('[data-tool="pen"]').click();
      });
      // 时间轴的刻度和字幕轨仅在切换文件、字幕或尺寸变化时绘制。
      const map = $("timelineMap");
      function drawRuler() {
        const w = track.clientWidth, h = track.clientHeight;
        if (!w || !h) return;
        const d = video.duration, ratio = Math.min(devicePixelRatio || 1, 2);
        map.width = Math.round(w * ratio);
        map.height = Math.round(h * ratio);
        const g = map.getContext("2d");
        g.scale(ratio, ratio);
        const valid = !!state.objectUrl && Number.isFinite(d) && d > 0;
        g.fillStyle = valid ? "#2f2c3c" : "#27272f";
        g.fillRect(0, 27, w, 12);
        if (!valid) {
          g.fillStyle = "#464651";
          for (let x = 0; x < w; x += 12) g.fillRect(x, x%60 ? 19 : 15, 1, x%60 ? 4 : 8);
          return;
        }
        const wanted = d * 80 / w;
        const major = [1,2,5,10,15,20,30,60,90,120,180,300,600,900,1200,1800,3600,7200,14400].find(s => s >= wanted) || Math.ceil(wanted/3600)*3600;
        const minor = major / (major/5 === Math.floor(major/5) ? 5 : 4);
        g.font = '11px Menlo, Consolas, monospace';
        g.textBaseline = "top";
        for (let i=0; i * minor <= d; i++) {
          const t=i * minor, x=Math.round(t/d * w);
          const full = i % Math.round(major/minor) === 0;
          g.fillStyle = full ? "#898593" : "#50505f";
          g.fillRect(x, full ? 15 : 19, 1, full ? 8 : 4);
          if (full && x + 20 < w) {
            g.fillStyle = "#a5a2b3";
            g.fillText(timecode(t).split(".")[0], x ? x-16 : x+7, 1);
          }
        }
        g.fillStyle = "#8e7bb9";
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
      function seekCue(dir) {
        if (scrub || !video.readyState) return;
        const t = stepTarget ?? video.currentTime;
        const cue = adjacentCue(t, dir, subAt(t));
        if (cue) { video.pause();leaveNote();video.currentTime=Math.ceil(cue.start*nativeRate-0.02)/nativeRate; }
      }
      $("prevCue").onclick = () => seekCue(-1);
      $("nextCue").onclick = () => seekCue(1);
      if ("ResizeObserver" in window) new ResizeObserver(drawRuler).observe(track);
      else window.addEventListener("resize",drawRuler);

      const menu = $("moreActions"), moreBtn = $("btnMore"), keys = $("shortcuts");
      function menuOpen(open) {
        menu.hidden = !open;
        moreBtn.setAttribute("aria-expanded",String(open));
      }
      moreBtn.onclick = () => menuOpen(menu.hidden);
      menu.addEventListener("click",e => { if (e.target.closest("button")) menuOpen(false); });
      document.addEventListener("pointerdown",e => { if (!menu.hidden && !e.target.closest(".menu-anchor")) menuOpen(false); });
      document.addEventListener("focusin",e => { if (!menu.hidden && !e.target.closest(".menu-anchor")) menuOpen(false); });
      function showKeys() {
        menuOpen(false);
        if (!keys.open) keys.showModal();
      }
      $("btnShortcuts").onclick = $("btnKeys").onclick = showKeys;
      keys.addEventListener("click", e => {
        const box = keys.getBoundingClientRect();
        if (e.clientX < box.left || e.clientX > box.right || e.clientY < box.top || e.clientY > box.bottom) keys.close();
      });
      if (!/Mac|iPhone|iPad/.test(navigator.platform))
        document.querySelectorAll(".cmd,#shortcutKey").forEach(k => k.textContent = "Ctrl");
      const expand = $("btnExpand");
      // One in-flight write at a time. Mutations during a capture are merged into the next revision.
      let dirty=false, pending=null, delayed, retryImages=false;
      function status(msg,error=false){
        $("saveState").textContent=msg;
        $("saveState").classList.toggle("warning",error);
        $("saveState").title=error ? "点击重试，或从更多菜单导出副本" : "批注保存在视频旁边的 .review 文件夹";
      }
      function serialize(){
        const text=$("noteInput").value;
        const original=noteViews.get(state.activeNoteId)?.note.shapes;
        const shapes=original && original.length===state.shapes.length &&
          original.every((s,i)=>s===state.shapes[i])?[]:state.shapes;
        const draft=text||shapes.length?{text,shapes,kind:$("kindSelect").value,seconds:position}:null;
        return JSON.stringify({notes:state.notes,nextId:state.nextId,draft});
      }
      function saveDraft(later=false){
        if(!project) return;
        dirty=true;
        clearTimeout(delayed);
        status("保存中");
        if(later) delayed=setTimeout(()=>flush().catch(report),420);
        else flush().catch(report);
      }
      async function flush(){
        clearTimeout(delayed);
        if(pending) return pending;
        if(!dirty) return true;
        pending=(async()=>{
          try{
            while(dirty){
              dirty=false;
              const result=await bridge("save",{raw:serialize()});
              const ids = new Set(result.ids);
              for(const n of state.notes){
                if(ids.has(n.id)){
                  n.shot="shots/"+n.id+".jpg";
                  attachThumb(n);
                }
              }
              retryImages=!!result.missing.length;
              if(!dirty) status(retryImages?"文字已存 · 重试截图":"已自动保存",retryImages);
              if(retryImages) toast("部分截图未生成，文字与标注已保存。点右上角重试",3800);
            }
            return true;
          }catch(e){
            dirty=true;
            status("保存失败 · 重试",true);
            throw e;
          }finally{ pending=null }
        })();
        return pending;
      }
      window.finishEditing=async()=>{
        if(busyAdding || state.drawing) throw Error("正在标注，请稍后重试");
        await video.pause();
        if(dirty || pending) {
          document.body.classList.add("saving");
          try { await flush() } finally { document.body.classList.remove("saving") }
        }
        return position;
      };
      $("noteInput").addEventListener("input",()=>saveDraft(true));
      $("kindSelect").onchange=()=>{ if($("noteInput").value || state.shapes.length) saveDraft(true); };
      $("saveState").onclick=()=>{ if(dirty||retryImages) saveDraft(); else if(state.notes.length) run("reveal") };
      const visibleThumbs=new IntersectionObserver(entries=>{
        for(const entry of entries){
          const image=entry.target;
          if(!entry.isIntersecting) {
            image.removeAttribute("src");
            image.visible=false;
            continue;
          }
          image.visible=true;
          if(image.loadingNow || image.hasAttribute("src")) continue;
          image.loadingNow=true;
          bridge("thumbnail",{id:Number(image.dataset.id)}).then(data=>{
            if(image.isConnected && image.visible) image.src=data;
          }).catch(()=>{ image.alt="截图不可用" }).finally(()=>image.loadingNow=false);
        }
      },{root:$("notesList"),rootMargin:"180px"});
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
        dirty=false;pending=null;retryImages=false;
        if(scrub) cancelAnimationFrame(scrub.raf);
        scrub=null;stepTarget=null;activePointer=null;
        wrap.classList.remove("dragging");
        visibleThumbs.disconnect();
        for(const v of noteViews.values())removeView(v);
        Object.assign(state,{videoName:"",objectUrl:null,subtitles:[],notes:[],nextId:1,
          filter:"all",activeNoteId:null,shapes:[],drawing:null});
        project="";position=0;lastFrame=-1;lastProgress=-1;
        video.readyState=0;video.duration=0;video.seeking=false;
        subEnds=[];lastSub=undefined;
        $("noteInput").value="";
        $("noteInput").disabled=true;
        $("kindSelect").value="画面/位置调整";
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
        $("noteInput").disabled=false;
        if(previous.draft){
          $("noteInput").value=previous.draft.text;
          $("kindSelect").value=previous.draft.kind;
          state.shapes=previous.draft.shapes;
          if(previous.draft.shapes.length||previous.draft.text) video.currentTime=previous.draft.seconds;
        }
        retryImages=state.notes.some(n=>!n.shot);
        status(retryImages?"重试截图":(state.notes.length||previous.draft?"已自动保存":"自动保存已开启"),retryImages);
        lastFrame=-1;
        if(p.srt) loadSubtitleText(p.srt,true);
        syncSubtitleTools();renderNotes();renderTimelineDots();paintTime(position);sendBounds();redraw();
        return true;
      };
      const controls=["btnPlay","btnPrevF","btnNextF","btnAddNote","btnSaveFolder","btnCopyAI","btnDownloadJson"];
      $("btnOpenVideo").onclick=$("emptyDrop").onclick=()=>run("open");
      $("btnOpenSrt").onclick=()=>run("subtitles");
      $("btnClearCache").onclick=()=>run("closeMovie");
      $("btnSaveFolder").onclick=async()=>{
        if(!state.notes.length) return toast("添加批注后将自动生成审片文件夹");
        try{ if(retryImages) dirty=true; await flush();await bridge("reveal") }catch(e){report(e)}
      };
      $("btnCopyAI").onclick=async()=>{
        if(!state.notes.length) return toast("请先添加批注");
        try{await flush();await bridge("copy");toast("已复制完整修改单")}catch(e){report(e)}
      };
      $("btnDownloadJson").onclick=async()=>{
        if(!state.notes.length&&!dirty) return toast("请先添加批注");
        try{
          if(pending) await pending.catch(()=>{});
          if(await bridge("export",{raw:serialize()})) toast("已导出审片副本");
        }catch(e){report(e)}
      };
      window.appToast=toast;
      window.draggingFiles=on=>$("dropOverlay").classList.toggle("show",on);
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
