// Presentation only. Navigation, storage and playback never await a visual effect.
(() => {
  "use strict";
  const root=document.documentElement;
  const reduced=matchMedia("(prefers-reduced-motion: reduce)");
  const enabled=()=>root.dataset.motion==="on" && !reduced.matches;
  const ease="cubic-bezier(.2,.78,.22,1)";
  const running=new Set(), transients=new Set();
  const active=new WeakMap();
  let transition=null, paletteSerial=0;
  function play(node,frames,duration=260,options={}){
    if(!node || !enabled() || !node.isConnected || !node.animate)return;
    active.get(node)?.cancel();
    let a;
    try{a=node.animate(frames,{duration,easing:ease,...options})}
    catch{return} // An unsupported effect must not interrupt a save or deletion.
    active.set(node,a);
    running.add(a);
    // WebKit may pause the animation timeline when the window is covered.
    // A paused entry animation must never leave a control faded or clipped.
    const timeout=setTimeout(()=>{a.cancel();done()},duration+(options.delay||0)+140);
    function done(){
      clearTimeout(timeout);
      running.delete(a);
      if(active.get(node)===a)active.delete(node);
    }
    a.onfinish=a.oncancel=done;
    return a;
  }
  function transient(parent,cls,life){
    const node=document.createElement("span");
    node.className=cls;
    node.setAttribute("aria-hidden","true");
    parent.append(node);
    transients.add(node);
    // An occluded WKWebView can suspend its animation clock.
    setTimeout(()=>{node.remove();transients.delete(node)},life);
    return node;
  }
  function syncPalette(){
    // Commit all control colors in one frame. The mirror supplies the transition.
    root.setAttribute("data-changing","");
    root.dataset.palette=root.dataset.theme;
    window.dispatchEvent(new Event("themechange"));
    void root.offsetWidth;
    root.removeAttribute("data-changing");
  }
  function stop(){
    ++paletteSerial;
    transition?.skipTransition();
    transition=null;
    for(const a of running)a.cancel();
    running.clear();
    for(const node of transients)node.remove();
    transients.clear();
    if(root.dataset.palette!==root.dataset.theme)syncPalette();
  }
  function setEnabled(on){
    root.dataset.motion=on?"on":"off";
    if(!enabled())stop();
  }
  reduced.addEventListener("change",()=>{if(reduced.matches)stop()});
  function visibility(){
    root.toggleAttribute("data-suspended",document.hidden);
    if(document.hidden)stop();
  }
  document.addEventListener("visibilitychange",visibility);
  visibility();
  window.addEventListener("resize",stop);
  function mirror(){
    const serial=++paletteSerial;
    transition?.skipTransition();
    transition=null;
    document.querySelectorAll(".fx-mirror").forEach(el=>el.remove());
    if(!enabled() || document.hidden){syncPalette();return}
    const home=!document.getElementById("library").hidden;
    // Snapshot only opaque pages. The transparent AVPlayer surface must remain live.
    if(home && document.startViewTransition && document.hasFocus()){
      try{
        const current=document.startViewTransition(()=>{
          if(serial===paletteSerial)syncPalette();
        });
        transition=current;
        current.ready.catch(()=>{}); // A second click can skip the pending snapshot.
        current.finished.catch(()=>{}).finally(()=>{
          if(serial===paletteSerial){
            transition=null;
            if(root.dataset.palette!==root.dataset.theme)syncPalette();
          }
        });
      }catch{transition=null;syncPalette()}
    }else syncPalette();
    const seam=transient(document.body,"fx-mirror",470);
    if(!home)seam.classList.add("controls-only");
    const icon=document.querySelector(".display-switch[data-setting=theme] [aria-pressed=true] svg");
    play(icon,[{transform:"perspective(160px) rotateY(150deg) scale(.68)"},{transform:"perspective(160px) rotateY(0) scale(1)"}],410);
  }
  function spring(node){
    play(node,[{transform:"scale(1)"},{transform:"scale(.88,1.06)",offset:.25},
      {transform:"scale(1.08,.94)",offset:.53},{transform:"scale(.98,1.025)",offset:.8},
      {transform:"scale(1)"}],320,{easing:"ease-out"});
  }
  // A single elastic highlight crosses the gap, joining the old and new selections.
  function liquid(from,to){
    if(!enabled() || !from || !to || from===to || from.parentNode!==to.parentNode)return;
    const group=to.parentElement;
    if(!group.offsetWidth)return;
    group.querySelector(".fx-liquid")?.remove();
    const dx=from.offsetLeft-to.offsetLeft, w=to.offsetWidth;
    if(!w)return;
    const ratio=from.offsetWidth/w;
    const bar=transient(group,"fx-liquid",340);
    Object.assign(bar.style,{left:to.offsetLeft+"px",top:to.offsetTop+"px",width:w+"px",height:to.offsetHeight+"px"});
    const center=dx+(from.offsetWidth-w)/2;
    const frame=(x,s,h)=>({transform:"translateX("+x+"px) scale("+s+","+h+")"});
    play(bar,[frame(center,ratio,1),{...frame(center*.48,Math.min(2.4,1+Math.abs(center)*.8/w),.76),offset:.43},
      {...frame(-Math.sign(center)*2,.95,1.055),offset:.81},frame(0,1,1)],325,{easing:"cubic-bezier(.38,.01,.24,1)"});
  }
  function fold(node,back=false){
    if(!node || node.hidden)return;
    play(node,[{opacity:.3,transform:"perspective(1000px) translateX("+(back?-12:12)+"px) rotateY("+(back?-7:7)+"deg)"},
      {opacity:1,transform:"perspective(1000px) translateX(0) rotateY(0deg)"}],260);
  }
  function enter(node,delay=0){
    play(node,[{opacity:.14,transform:"perspective(980px) translateY(10px) rotateX(-5deg) scale(.99)"},
      {opacity:1,transform:"none"}],290,{delay,fill:"backwards"});
  }
  function stack(parent,selector){
    if(!enabled()||!parent)return;
    let n=0;
    for(const node of parent.querySelectorAll(selector)){
      if(node.hidden)continue;
      const r=node.getBoundingClientRect();
      if(r.top>=innerHeight || n===7)break;
      if(r.bottom>0)enter(node,24*n++);
    }
  }
  function launch(header){
    const mark=header.querySelector(".brand-mark");
    if(!mark||!enabled())return;
    mark.querySelectorAll("path").forEach((path,i)=>{
      play(path,[{opacity:0,transform:"translate("+(i===2?11:-8)+"px,4px) scale(.78)"},
        {opacity:1,transform:"translate(0,-1px) scale(1.06)",offset:.7},{opacity:1,transform:"none"}],
        450,{delay:60*i,fill:"backwards"});
    });
    enter(header.querySelector("h1"),90);
  }
  // Measure just the visible thumbnails before changing grid geometry.
  function layout(change){
    if(!enabled()){change();return}
    const boxes=[];
    for(const node of document.querySelectorAll(".lib-visual")){
      const rect=node.getBoundingClientRect();
      if(rect.top>innerHeight||boxes.length>=12)break;
      if(rect.bottom>0)boxes.push({node,rect});
    }
    change();
    // Retain the current on-screen starting points on a rapid second click,
    // then measure the untransformed destinations just once.
    for(const {node} of boxes)active.get(node)?.cancel();
    const after=boxes.map(({node})=>node.getBoundingClientRect());
    boxes.forEach(({node,rect},i)=>{
      const end=after[i];
      if(!end.width||end.top>innerHeight||end.bottom<=0)return;
      const x=rect.left-end.left,y=rect.top-end.top,s=rect.width/end.width;
      play(node,[{transform:"translate("+x+"px,"+y+"px) scale("+s+")",opacity:.65},
        {transform:"translate(0,0) scale(1)",opacity:1}],330,{delay:i*10,fill:"backwards"});
    });
  }
  function island(node){
    if(!enabled() || !node || node.hidden)return;
    const width=node.offsetWidth;
    if(!width)return;
    const edge=Math.max(0,(width-40)/2);
    play(node,[{clipPath:"inset(11% "+edge+"px round 28px)",opacity:.36,scale:".94 .76"},
      {clipPath:"inset(0 0 round 22px)",opacity:1,scale:"1.02 1.045",offset:.74},
      {clipPath:"inset(0 0 round 18px)",opacity:1,scale:"1 1"}],360);
  }
  // Small fragments inherit the cached thumbnail, never the active video or annotation canvas.
  function dissolve(node){
    if(!enabled()||!node||document.hidden)return;
    const rect=node.getBoundingClientRect();
    if(rect.bottom<0 || rect.top>innerHeight || !rect.width)return;
    const wrap=transient(document.body,"fx-burst",610);
    const src=node.querySelector("img")?.getAttribute("src");
    const width=Math.min(162,rect.width),height=Math.min(76,rect.height);
    wrap.style.left=rect.left+"px";wrap.style.top=rect.top+"px";
    if(src?.startsWith("data:image/"))wrap.style.setProperty("--fragment","url("+src+")");
    for(let i=0;i<18;i++){
      const bit=document.createElement("i"),x=(i%6+.5)*width/6,y=(Math.floor(i/6)+.5)*height/3;
      const size=4+(i*7)%8;
      Object.assign(bit.style,{left:x+"px",top:y+"px",width:size+"px",height:size+"px"});
      if(src?.startsWith("data:image/")){
        bit.style.backgroundSize=width+"px "+height+"px";
        bit.style.backgroundPosition=-x+"px "+(-y)+"px";
      }
      wrap.append(bit);
      const dx=Math.round((x-width*.24)*.46+Math.sin(i*8)*24),dy=-16-(i*37)%51;
      play(bit,[{opacity:.94,transform:"scale(1.16)"},{opacity:0,transform:"translate("+dx+"px,"+dy+"px) rotate("+(i*49%210)+"deg) scale(.1)"}],
        340+i%4*41,{delay:i%6*18,fill:"both",easing:"ease-out"});
    }
  }
  document.addEventListener("click",e=>{
    if(!enabled())return;
    const button=e.target.closest("button");
    if(!button||button.disabled||button.matches(".lib-open,.cue-row,.archive-item,.timeline-dot,[data-filter],[data-mode]"))return;
    const child=button.querySelector("svg:not([hidden])");
    if(child && child.getClientRects().length)spring(child);
  },true);
  document.addEventListener("change",e=>{
    if(e.target.matches(".record-check,#checkAll,#resumeAfterNote,.reference-check input"))spring(e.target);
  });
  window.reviewMotion={
    get enabled(){return enabled()},
    get settled(){return !running.size && !transients.size && !transition},
    setEnabled,stop,mirror,liquid,fold,enter,stack,launch,layout,island,dissolve,spring
  };
})();
