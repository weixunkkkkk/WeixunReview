(() => {
  "use strict";
  const $=id=>document.getElementById(id),all=q=>document.querySelectorAll(q);
  const movie=$("movie"),app=$("app"),ink=$("ink"),input=$("input"),ctx=ink.getContext("2d");
  const paths={
    exit:"M11 5l-7 7 7 7M4 12h16", moon:"M21 14A9 9 0 0 1 10 3a9 9 0 1 0 11 11Z",
    sun:"M17 12a5 5 0 1 1-10 0 5 5 0 0 1 10 0M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1 1m12 12 1 1M5 19l1-1M18 6l1-1",
    expand:"M4 9V4h5m6 0h5v5M4 15v5h5m6 0h5v-5",collapse:"M9 4v5H4m16 0h-5V4M9 20v-5H4m16 0h-5v5",
    play:"M7 4.8v14.4L19 12Z",pause:"M7 5h3v14H7zM14 5h3v14h-3z",
    prev:"M5 5v14m14-1L9 12l10-6z",next:"M19 5v14M5 18l10-6L5 6z",
    draw:"M4 20l4.8-1L21 6.8 17.2 3 5 15.2zM14 6l4 4",pen:"M3 16q1-13 4-6t4 2q4-13 4-1t6-2",
    rect:"M4 5h16v14H4z",circle:"M21 12a9 8 0 1 1-18 0 9 8 0 0 1 18 0",arrow:"M4 20 19 5M8 5h11v11",
    undo:"M4 10h10a5 5 0 1 1 0 10h-3M9 5l-5 5 5 5",desktop:"M3 4h18v13H3zM12 17v4m-4 0h8",
    send:"M5 11l7-7 7 7m-7-7v16",close:"M6 6l12 12M6 18 18 6",
    open:"M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0",done:"M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0M7.5 12l3 3 6-6"
  };
  function icon(button,key){
    const ns="http://www.w3.org/2000/svg",svg=document.createElementNS(ns,"svg"),path=document.createElementNS(ns,"path");
    for(const [name,value] of Object.entries({viewBox:"0 0 24 24",fill:"none",stroke:"currentColor","stroke-width":"1.9","stroke-linecap":"round","stroke-linejoin":"round","aria-hidden":"true"}))
      svg.setAttribute(name,value);
    path.setAttribute("d",paths[key]);svg.append(path);button.replaceChildren(svg);
  }
  all("[data-icon]").forEach(b=>icon(b,b.dataset.icon));
  const dark=value=>{
    document.documentElement.classList.toggle("dark",value);
    icon($("theme"),value?"sun":"moon");
  };
  dark(matchMedia("(prefers-color-scheme:dark)").matches);
  $("theme").onclick=()=>dark(!document.documentElement.classList.contains("dark"));
  function notify(message){
    const el=$("toast");
    el.textContent=message;
    el.classList.add("show");clearTimeout(notify.timer);
    notify.timer=setTimeout(()=>el.classList.remove("show"),2600);
  }
  function ask(title,detail,accept){
    const d=$("confirm");
    d.querySelector("h2").textContent=title;d.querySelector("p").textContent=detail;
    d.returnValue="cancel";d.onclose=()=>{if(d.returnValue==="ok")accept()};
    d.showModal();
  }
  function viewport(){
    const v=window.visualViewport;
    if(!v)return;
    document.body.style.setProperty("--height",v.height+"px");
    document.body.style.setProperty("--offset",v.pageTop+"px");
    document.body.classList.toggle("typing",document.activeElement===input);
    document.body.classList.toggle("pinning",document.activeElement===$("pin"));
  }
  // WebKit may pan and resize asynchronously while the keyboard animates.
  function keyboard(){
    viewport();
    clearTimeout(keyboard.timer);
    keyboard.timer=setTimeout(viewport,480);
  }
  document.addEventListener("focusin",keyboard);
  document.addEventListener("focusout",keyboard);
  window.addEventListener("resize",viewport);
  window.addEventListener("scroll",viewport);
  window.visualViewport?.addEventListener("resize",viewport);
  window.visualViewport?.addEventListener("scroll",viewport);
  viewport();

  // The QR fragment is consumed locally. No URL, credential or draft is put
  // into persistent web storage. The session cookie is HttpOnly.
  let ticket=location.hash.slice(1);
  if(ticket)history.replaceState(null,"",location.pathname);
  let live=false,revision=-1,notes=[],cues=[],filter="all",fps=30,last=0,at=0,start=0;
  let pending=false,polling=null,offline=false,lastAck=0,defaultKind="",kindLocked=false;
  let anchor=null,marks=[],stroke=null,retry=null,tool="rect",selected=null;
  const clamp=(v,max=1)=>Math.min(max,Math.max(0,v));
  const frame=t=>clamp(Math.floor(t*fps+0.0001),last);
  function time(f){
    const rate=Math.round(fps),sec=Math.floor(f/rate),pad=v=>String(v).padStart(2,"0");
    return pad(Math.floor(sec/60))+":"+pad(sec%60)+"."+pad(f%rate);
  }
  function connected(ok){
    offline=!ok;
    if(ok)lastAck=Date.now();
    $("connection").classList.toggle("offline",!ok);
    $("connection").querySelector("span").textContent=ok?"已加密":"重连中";
    if(ok&&!document.hidden)app.classList.remove("stale");
    else if(Date.now()-lastAck>7000){movie.pause();app.classList.add("stale")}
  }
  let opening=0;
  function end(message){
    ++opening;
    $("previewMeter").hidden=$("cancelPreview").hidden=true;
    live=false;ticket="";movie.pause();movie.removeAttribute("src");movie.load();
    $("confirm").close();app.hidden=true;app.classList.remove("wide","stale");
    notes=[];cues=[];selected=null;clearDraft();
    $("list").replaceChildren();$("dots").replaceChildren();$("caption").textContent=$("name").textContent="";
    $("connect").hidden=$("pin").hidden=true;$("gate").hidden=false;
    $("pair").querySelector("p").textContent="连接已结束";
    $("help").textContent=message||"请在 Mac 上重新开启手机审片并扫码";
  }
  async function request(path,data){
    const ctrl=new AbortController(),timeout=setTimeout(()=>ctrl.abort(),data?.op==="add"?30000:6000);
    try{
      const r=await fetch(path,{signal:ctrl.signal,cache:"no-store",credentials:"same-origin",
        ...(data?{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(data)}:{})});
      if(path==="/pair"&&!r.ok){
        if(r.status===410)end("二维码已过期，请在 Mac 重新开启");
        if(r.status===429)end("配对码错误次数已达上限，请在 Mac 重新开启");
        throw Error(r.status===401?"配对码不正确或二维码已失效":"连接未获许可，请在 Safari 重新扫码");
      }
      if(r.status===401||r.status===410){end();throw Error("共享已结束")}
      if(!r.ok)throw Error(r.status===409?"Mac 正在操作，请稍后再试":"Mac 未能保存，请重试");
      const state=await r.json();
      connected(true);
      if(state.error)throw Error(state.error);
      return state;
    }catch(e){
      if(e instanceof TypeError||e.name==="AbortError"){
        if(live)connected(false);
        throw Error("暂时连不上 Mac，请检查 Wi-Fi 和共享状态");
      }
      throw e;
    }finally{clearTimeout(timeout)}
  }
  function update(state){
    if(!live||state.revision<revision||!state.notes)return;
    revision=state.revision;notes=state.notes;cues=state.subtitles;
    render();paint();
  }
  async function sync(){
    if(!live||pending||polling||document.hidden)return;
    polling=request("/action",{op:"sync",revision});
    try{
      update(await polling);
      if(live&&movie.error&&movie.error.code===2)load(at);
    }catch{if(live)connected(false)}finally{polling=null}
  }
  // Keep one write in flight. Reuse the request ID after a lost response.
  async function change(payload,success){
    if(!live||pending)return;
    pending=true;draftUI();
    try{
      if(polling)await polling.catch(()=>{});
      if(!live)return;
      const state=await request("/action",{...payload,revision});
      if(!live)return;
      update(state);success();
    }catch(e){if(live)notify(e.message)}
    finally{pending=false;draftUI()}
  }
  async function open(){
    const run=++opening;
    let s=await request("/state");
    if(run!==opening)return;
    while(s.preview){
      const {percent,elapsed}=s.preview;
      $("pin").hidden=$("connect").hidden=true;
      $("previewMeter").hidden=$("cancelPreview").hidden=false;
      $("previewMeter").value=percent;
      $("pair").querySelector("p").textContent="已加密连接 · 正在生成 720p 预览";
      $("help").textContent=percent+"% · 已用 "+elapsed+" 秒，完成后自动载入";
      await new Promise(resolve=>setTimeout(resolve,800));
      if(run!==opening)return;
      try{s=await request("/state")}
      catch(e){
        if(run!==opening)return;
        $("previewMeter").hidden=true;
        $("pair").querySelector("p").textContent="等待预览时连接中断";
        $("help").textContent="请检查 Mac 共享状态。换用原片后需要重新扫码。";
        $("connect").textContent="重新连接";$("connect").hidden=false;
        return;
      }
      if(run!==opening)return;
    }
    $("previewMeter").hidden=$("cancelPreview").hidden=true;
    live=true;$("gate").hidden=true;app.hidden=false;
    $("name").textContent=s.name;
    defaultKind=s.defaultKind;
    $("kind").replaceChildren(...s.kinds.map(k=>new Option(k,k)));
    fps=s.fps;last=Math.max(0,Math.ceil(s.duration*fps-0.001)-1);
    $("seek").max=last;$("duration").textContent=time(last+1);
    update(s);load(frame(s.position));draftUI();
    setInterval(sync,1800);
  }
  $("cancelPreview").onclick=async()=>{
    ++opening;
    $("cancelPreview").disabled=true;
    try{await request("/action",{op:"disconnect"});end("已断开，可关闭此页面")}
    catch{end("请在 Mac 上确认已停止共享")}
  };
  $("pair").onsubmit=async e=>{
    e.preventDefault();
    if($("connect").disabled)return;
    $("connect").disabled=true;
    try{
      if(ticket){
        await request("/pair",{token:ticket,pin:$("pin").value});
        ticket="";$("pin").value="";$("pin").required=false;$("pin").hidden=true;
        $("connect").textContent="重新连接";$("pair").querySelector("p").textContent="正在同步当前视频…";
      }
      await open();
    }catch(e){if(!$("connect").hidden){$("help").textContent=e.message;$("pin").select()}}
    finally{$("connect").disabled=false}
  };
  $("leave").onclick=()=>ask("断开与 Mac 的连接？",anchor==null?"已提交的批注会保留在 Mac 上。":"手机上的未提交草稿将被清空。",async()=>{
    try{await request("/action",{op:"disconnect"});end("已断开，可关闭此页面")}
    catch{end("本页已关闭，请在 Mac 上确认已停止共享")}
  });
  $("connection").onclick=()=>{if(offline)sync();else notify("已加密连接 · 点电脑图标在 Mac 接着看")};
  $("handoff").onclick=$("tc").onclick=()=>{
    movie.pause();change({op:"handoff",frame:at},()=>notify("Mac 已定位到这一帧"));
  };
  document.addEventListener("visibilitychange",()=>{
    if(!live)return;
    if(document.hidden){movie.pause();app.classList.add("stale")}else sync();
  });
  window.addEventListener("online",sync);
  window.addEventListener("pageshow",e=>{if(e.persisted)sync()});
  window.addEventListener("pagehide",()=>{if(live){movie.pause();app.classList.add("stale")}});
  $("retry").onclick=sync;
  $("forget").onclick=()=>ask("关闭此页？","将清空手机上未提交的内容。也请在 Mac 上确认已停止共享。",()=>end());

  function load(f){
    start=f;$("mediaError").hidden=true;
    movie.src="/movie";movie.load();
  }
  movie.onloadedmetadata=()=>{fit();go(start)};
  movie.onloadeddata=()=>{$("mediaError").hidden=true};
  movie.onerror=()=>{
    if(!live)return;
    $("mediaError").hidden=false;
    $("mediaError").textContent=movie.error?.code===2?"视频暂时中断，正在重连…":"手机无法播放。请在 Mac 停止共享，选用 720p 预览后重新开启。";
  };
  function show(f){
    at=f;$("seek").value=f;$("clock").textContent=time(f);
    $("fill").style.width=(100*f/(last||1))+"%";
    const t=(f+0.0001)/fps;
    const caption=cues.findLast(c=>c.start<=t&&c.end>t)?.text||"";
    if($("caption").textContent!==caption)$("caption").textContent=caption;
    if(marks.length||selected!=null)paint();
  }
  function go(f){
    movie.pause();
    f=clamp(f,last);start=f;
    // A nominal rate like 30.0000019 can round an exact boundary down
    // to the previous sample in WebKit. Seek inside the requested frame.
    if(movie.readyState)movie.currentTime=Math.max(0,Math.min((f+.25)/fps,movie.duration-.001));
    show(f);
  }
  function tick(){
    if(!movie.paused){const f=frame(movie.currentTime);if(at!==f)show(f)}
  }
  movie.ontimeupdate=tick;
  movie.onplay=()=>{
    drawing(false);icon($("play"),"pause");$("play").ariaLabel="暂停";
    function next(){if(!movie.paused){tick();requestAnimationFrame(next)}}
    requestAnimationFrame(next);
  };
  movie.onpause=()=>{icon($("play"),"play");$("play").ariaLabel="播放"};
  movie.onended=()=>show(last);
  function play(){
    if(movie.paused){
      if(at===last)go(0);
      movie.play().catch(()=>notify("无法播放，请确认 Mac 仍在共享"));
    }else{tick();movie.pause()}
  }
  $("play").onclick=play;
  $("prev").onclick=()=>go(at-1);$("next").onclick=()=>go(at+1);
  $("seek").oninput=e=>go(+e.target.value);
  $("rate").onclick=()=>{
    const rates=[1,1.25,1.5,2,0.5,0.75];
    movie.playbackRate=rates[(rates.indexOf(movie.playbackRate)+1)%rates.length];
    $("rate").textContent=movie.playbackRate+"×";
  };
  function wide(value){
    app.classList.toggle("wide",value);
    icon($("expand"),value?"collapse":"expand");
    $("expand").ariaLabel=value?"收起画面":"展开画面";
  }
  $("expand").onclick=()=>wide(!app.classList.contains("wide"));
  let swipe=null;
  $("stage").onpointerdown=e=>{
    if(e.target!==$("stage")||!$("tools").hidden||!e.isPrimary)return;
    $("stage").setPointerCapture(e.pointerId);
    swipe={x:e.clientX,f:at,moved:false};
  };
  $("stage").onpointermove=e=>{
    if(!swipe||!e.isPrimary)return;
    const dx=e.clientX-swipe.x;
    if(Math.abs(dx)>9)swipe.moved=true;
    if(swipe.moved)go(swipe.f+Math.round(dx/Math.max(1,$("stage").clientWidth)*Math.min(last,30*fps)));
  };
  $("stage").onpointerup=e=>{if(swipe&&e.isPrimary){if(!swipe.moved)play();swipe=null}};
  $("stage").onpointercancel=()=>{swipe=null};

  // Keep the overlay exactly over the decoded video, excluding letterboxing.
  function fit(){
    const stage=$("stage"),w=movie.videoWidth,h=movie.videoHeight;
    if(!w||!h)return;
    const scale=Math.min(stage.clientWidth/w,stage.clientHeight/h),ratio=Math.min(devicePixelRatio,2);
    ink.width=Math.round(w*scale*ratio);ink.height=Math.round(h*scale*ratio);
    Object.assign(ink.style,{width:w*scale+"px",height:h*scale+"px",
      left:(stage.clientWidth-w*scale)/2+"px",top:(stage.clientHeight-h*scale)/2+"px"});
    paint();
  }
  new ResizeObserver(fit).observe($("stage"));
  movie.onresize=fit;
  function paint(){
    ctx.clearRect(0,0,ink.width,ink.height);
    const draw=s=>drawShape(ctx,s,ink.width,ink.height,Math.min(devicePixelRatio,2)*.8);
    if(selected!=null){
      const n=notes.find(n=>n.id===selected);
      if(n&&noteFrame(n)===at)(n.shapes||[]).forEach(draw);
    }
    if(anchor===at)marks.forEach(draw);
    if(stroke)draw(stroke.mark);
  }
  function drawing(enabled){
    if(enabled){
      tick();movie.pause();input.blur();
      if(anchor!=null&&anchor!==at){go(anchor);notify("已回到草稿帧")}
      select(null);
    }
    $("tools").hidden=!enabled;$("draw").setAttribute("aria-pressed",enabled);
    ink.classList.toggle("armed",enabled);
    stroke=null;paint();
  }
  $("draw").onclick=()=>drawing($("tools").hidden);
  $("drawDone").onclick=()=>{drawing(false);if(marks.length)wide(false)};
  for(const b of all("[data-tool]"))b.onclick=()=>{
    tool=b.dataset.tool;
    all("[data-tool]").forEach(x=>x.setAttribute("aria-pressed",x===b));
  };
  $("undo").onclick=()=>{marks.pop();draftUI();paint()};
  function point(e,r){return {x:clamp((e.clientX-r.left)/r.width),y:clamp((e.clientY-r.top)/r.height)}}
  ink.onpointerdown=e=>{
    if(pending||stroke||!e.isPrimary||$("tools").hidden)return;
    if(movie.seeking||movie.readyState<2)return notify("等这一帧显示后再标注");
    if(marks.length>=64)return notify("本条已标满 64 处");
    if(anchor!=null&&anchor!==at){go(anchor);return notify("已回到草稿帧，请在此标注")}
    const rect=ink.getBoundingClientRect(),p=point(e,rect);
    const remaining=8000-marks.reduce((n,s)=>n+(s.points?.length||0),0);
    if(tool==="pen"&&remaining<2)return notify("画笔已满，请先提交这一条");
    try{ink.setPointerCapture(e.pointerId)}catch{/* Pointer already ended. */}
    const mark={type:tool,color:"#ff4d4f",...(tool==="pen"?{points:[p]}:{x1:p.x,y1:p.y,x2:p.x,y2:p.y})};
    stroke={id:e.pointerId,mark,rect,first:p,remaining,frame:at};
  };
  ink.onpointermove=e=>{
    if(stroke?.id!==e.pointerId)return;
    const {rect,mark,remaining}=stroke,p=point(e,rect);
    if(mark.type==="pen"){if(mark.points.length<remaining)mark.points.push(p)}
    else{mark.x2=p.x;mark.y2=p.y}
    paint();
  };
  ink.onpointerup=e=>{
    if(stroke?.id!==e.pointerId)return;
    ink.onpointermove(e);
    const {mark,first,rect,frame}=stroke,p=point(e,rect);
    if(at===frame&&(Math.hypot((p.x-first.x)*rect.width,(p.y-first.y)*rect.height)>3||mark.points?.length>4)){
      marks.push(mark);anchor=at;
    }
    stroke=null;draftUI();paint();
  };
  ink.onpointercancel=ink.onlostpointercapture=e=>{if(stroke?.id===e.pointerId){stroke=null;paint()}};

  function draftUI(){
    const filled=!!input.value.trim()||marks.length>0;
    if(filled)anchor??=at;else{anchor=null;kindLocked=false}
    if(!kindLocked)$("kind").value=reviewKind(input.value,marks.length,defaultKind);
    $("draft").hidden=!filled;$("send").disabled=!filled||pending;
    $("undo").disabled=pending||!marks.length;
    for(const id of ["kind","discard","leave","draw"])$(id).disabled=pending;
    input.readOnly=pending;
    $("goDraft").textContent=filled?time(anchor)+(marks.length?" · 标注 "+marks.length+" 处":""):"";
    input.style.height="auto";input.style.height=Math.min(96,input.scrollHeight+2)+"px";
  }
  input.onfocus=()=>{tick();movie.pause();drawing(false);viewport()};
  input.onblur=()=>requestAnimationFrame(viewport);
  input.oninput=draftUI;
  $("kind").onchange=()=>{kindLocked=true};
  $("goDraft").onclick=()=>go(anchor);
  function clearDraft(){
    input.value="";marks=[];retry=null;stroke=null;draftUI();paint();
  }
  $("discard").onclick=()=>ask("清空这条草稿？","这条草稿的文字和画面标注都将被清空。",clearDraft);
  $("composer").onsubmit=e=>{
    e.preventDefault();
    if(anchor==null||pending)return;
    input.blur();drawing(false);
    const payload={op:"add",frame:anchor,text:input.value.trim(),shapes:marks,kind:$("kind").value};
    const key=JSON.stringify(payload);
    if(retry?.key!==key)retry={key,uid:crypto.randomUUID()};
    change({...payload,uid:retry.uid},()=>{
      clearDraft();
      if(filter==="done")setFilter("open");
      notify("已保存到 Mac");
    });
  };
  function noteFrame(n){return clamp(n.frame??frame(n.seconds),last)}
  function select(id){
    selected=id;
    all("#list article").forEach(el=>el.classList.toggle("active",el.dataset.id===String(id)));
    paint();
  }
  function setFilter(value){
    filter=value;select(null);render();$("list").scrollTop=0;
  }
  const labels={all:"全部",open:"待改",done:"已完成"};
  all("[data-filter]").forEach(b=>b.onclick=()=>setFilter(b.dataset.filter));
  function render(){
    for(const b of all("[data-filter]")){
      const key=b.dataset.filter;
      b.setAttribute("aria-pressed",filter===key);
      b.textContent=labels[key]+" "+(key==="all"?notes.length:notes.filter(n=>n.status===key).length);
    }
    const shown=notes.filter(n=>filter==="all"||n.status===filter).sort((a,b)=>noteFrame(a)-noteFrame(b));
    const list=$("list"),scroll=list.scrollTop;
    list.replaceChildren();$("dots").replaceChildren();
    for(const n of shown){
      const done=n.status==="done",f=noteFrame(n);
      const el=tag=>document.createElement(tag);
      const row=el("article"),jump=el("button"),meta=el("small"),tc=el("time"),text=el("p"),check=el("button"),dot=el("i");
      row.dataset.id=n.id;
      row.classList.toggle("done",done);row.classList.toggle("active",selected===n.id);
      dot.style.left=(100*f/(last||1))+"%";dot.classList.toggle("done",done);$("dots").append(dot);
      jump.className="jump";tc.textContent=n.endTime?n.time+" → "+n.endTime:n.time||time(f);
      meta.append(tc,n.kind+(n.shapes?.length?" · 标注 "+n.shapes.length+" 处":""));
      text.textContent=n.text;jump.append(meta,text);
      jump.onclick=()=>{input.blur();drawing(false);go(f);select(n.id)};
      check.className="complete";check.setAttribute("aria-label",done?"改为待改":"标为已完成");
      icon(check,done?"done":"open");
      check.onclick=()=>change({op:"status",uid:crypto.randomUUID(),id:n.id,previous:n.status,status:done?"open":"done"},
        ()=>notify(done?"已恢复为待改":"已完成，导出时会跳过"));
      row.append(jump,check);list.append(row);
    }
    if(!shown.length){
      const tip=document.createElement("p");
      tip.textContent=filter==="all"?"暂停视频，写下第一条意见":filter==="done"?"暂无已完成的批注":"目前没有待改意见";
      list.append(tip);
    }
    list.scrollTop=scroll;
  }
  if(!ticket){
    $("pin").hidden=true;$("pin").required=false;$("connect").hidden=true;
    $("pair").querySelector("p").textContent="正在检查连接…";
    $("connect").disabled=true;
    open().catch(()=>end()).finally(()=>{$("connect").disabled=false});
  }
})();
