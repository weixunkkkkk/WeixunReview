(()=>{
  "use strict";
  const $=id=>document.getElementById(id);
  const canvas=$('library'),shell=document.querySelector('.shell');
  const fx=window.reviewMotion;
  let firstPaint=true;
  const lib=(action,id="",props={})=>window.webkit.messageHandlers.review.postMessage({op:"library",project:"",action,id,...props});
  const invoke=(...a)=>lib(...a).catch(e=>window.appToast(e.message||String(e),3500));
  const symbol={
    sun:"M16.5 12a4.5 4.5 0 1 1-9 0 4.5 4.5 0 1 1 9 0ZM12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M5 19l1.5-1.5m11-11L19 5",
    moon:"M20.9 14.4A9.2 9.2 0 0 1 9.6 3.1a9.2 9.2 0 1 0 11.3 11.3Z",
    list:"M3 5h3v3H3ZM3 11h3v3H3ZM3 17h3v3H3ZM10 6.5h11m-11 6h11m-11 6h11",
    grid:"M3 3h7v7H3ZM14 3h7v7h-7ZM3 14h7v7H3ZM14 14h7v7h-7Z",
    home:"M3 10 12 3 21 10v10H14v-7h-4v7H3Z",
    link:"M9 15 15 9M7 11l-2 2a4.25 4.25 0 0 0 6 6l2-2M11 7l2-2a4.25 4.25 0 1 1 6 6l-2 2",
    search:"M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0ZM15 15l6 6",
    note:"M5 4h14q2 0 2 2v10q0 2-2 2H9l-5 3v-3q-1 0-1-2V6q0-2 2-2ZM8 9h8m-8 4h5",
    import:"M4 4h6l2 3h8q1 0 1 2v9q0 2-2 2H5q-2 0-2-2V6q0-2 1-2ZM9 13h6m-3-3v6"
  };
  function icon(name){
    const source=document.querySelector(".shell .i-"+name);
    if(source) return source.cloneNode(true);
    const svg=document.createElementNS("http://www.w3.org/2000/svg","svg");
    for(const [k,v] of Object.entries({class:"icon",viewBox:"0 0 24 24",fill:"none",stroke:"currentColor","stroke-width":"1.8","stroke-linejoin":"round","stroke-linecap":"round","aria-hidden":"true"}))svg.setAttribute(k,v);
    const path=document.createElementNS(svg.namespaceURI,"path");
    path.setAttribute("d",symbol[name]);svg.append(path);
    return svg;
  }
  function el(tag,css,text){
    const node=document.createElement(tag);
    if(css)node.className=css;
    if(text!==undefined)node.textContent=text;
    return node;
  }
  const span=(css,text)=>el("span",css,text);
  function button(text,sym,fn,css="",title=""){
    const node=el("button",css);
    if(sym) node.append(icon(sym));
    if(text)node.append(document.createTextNode(text));
    node.title=title||text;
    node.setAttribute("aria-label",node.title);
    node.onclick=fn;
    return node;
  }
  const openVideo=()=>$("btnOpenVideo").click();
  const display=document.documentElement.dataset;
  function choose(key,value){
    if(display[key]===value)return;
    const group=document.querySelector('[data-setting="'+key+'"]');
    fx.liquid(group?.querySelector('[aria-pressed=true]'),group?.querySelector('[value="'+value+'"]'));
    if(key==="layout")fx.layout(()=>{display.layout=value});
    else display.theme=value;
    document.querySelectorAll('[data-setting="'+key+'"] button').forEach(b=>{
      b.setAttribute("aria-pressed",String(b.value===value));
    });
    if(key==="theme"){
      updateThemeAction();
      fx.mirror();
    }
    window.webkit.messageHandlers.review.postMessage({op:"display",project:"",key,value})
      .catch(e=>window.appToast(e.message||String(e),3500));
  }
  function choices(key,label,options){
    const group=el("div","display-switch");
    group.dataset.setting=key;
    group.setAttribute("role","group");
    group.setAttribute("aria-label",label);
    for(const [value,name,sym] of options){
      const b=button(key==="theme"?"":name,sym,()=>choose(key,value),"",name+label);
      b.value=value;
      b.setAttribute("aria-pressed",String(display[key]===value));
      group.append(b);
    }
    return group;
  }
  function appearance(){
    return choices("theme","外观",[["light","浅色","sun"],["dark","深色","moon"]]);
  }
  const themeAction=el("button");
  themeAction.id="btnTheme";
  function updateThemeAction(){
    const light=display.theme==="light";
    themeAction.replaceChildren(icon(light?"moon":"sun"),light?"切换到深色外观":"切换到浅色外观");
  }
  themeAction.onclick=()=>choose("theme",display.theme==="light"?"dark":"light");
  updateThemeAction();
  $("btnKeys").before(themeAction);
  const home=button("首页","home",()=>invoke("home"),"","返回审片首页  ⌘1");
  home.id="btnHome";
  document.querySelector(".file-info").before(home);
  const originalLoad=window.loadProject;
  window.loadProject=p=>{
    if(p){
      fx.stop();
      rememberScroll();
      canvas.hidden=true;
      shell.hidden=false;
      canvas.replaceChildren();
      covers.disconnect();
      pictureSerial++;
    }
    const result=originalLoad(p);
    if(p){
      fx.enter(shell.querySelector(".file-info"));
      fx.fold(shell.querySelector(".side-panel:not([hidden])"));
    }
    return result;
  };
  document.addEventListener("keydown",e=>{
    if(canvas.hidden)return;
    if(e.key==="Escape" && $("selectionBar") && !$("selectionBar").hidden){
      e.preventDefault();
      checkAll(false);
    }
    if(e.key==="Escape" && $("recordPage")) invoke("list");
    if($("recordPage") && (e.key==="ArrowRight"||e.key==="ArrowLeft")){
      e.preventDefault();const target=document.querySelector(".archive-item.chosen");
      (e.key==="ArrowRight"?target?.nextElementSibling:target?.previousElementSibling)?.click();
    }
    e.stopImmediatePropagation();
  },true);
  function header(){
    const top=el("header","topbar");
    const brand=document.querySelector(".shell .brand").cloneNode(true);
    const mark=brand.querySelector("svg");
    for(const gradient of ["filmLight","cutLight"]){
      mark.querySelector("#"+gradient).id=gradient+"Home";
      mark.querySelectorAll("path").forEach(path=>{
        if(path.getAttribute("fill")==="url(#"+gradient+")")path.setAttribute("fill","url(#"+gradient+"Home)");
      });
    }
    top.append(brand);
    return top;
  }
  let history=[],mode="all",query="",pictureSerial=0,homePage=0,scrollTop=0,checking=false;
  function rememberScroll(){
    const page=canvas.querySelector(".library-scroll");
    if($("libContent") && page) scrollTop=page.scrollTop;
    homePage++;
    checking=false;
  }
  async function checkMedia(){
    if(checking || !history.length || mode!=="missing") return;
    const token=homePage;
    checking=true;
    populate();
    try{
      const live=await lib("availability");
      if(token!==homePage) return;
      for(const item of history) if(typeof live[item.id]==="boolean") item.live=live[item.id];
    }catch(e){
      if(token===homePage) window.appToast("未能检查全部视频，请重新筛选");
    }finally{
      if(token===homePage){checking=false;populate()}
    }
  }
  const modes=[["all","全部"],["pending","待修改"],["gone","视频已清理"],["missing","需重新关联"]];
  const time=t=>[Math.floor(t/60),Math.floor(t%60)].map(n=>String(n).padStart(2,"0")).join(":");
  function placeholder(){
    const art=document.querySelector(".shell .film-art").cloneNode(true);
    const key="tile"+(++pictureSerial);
    for(const def of [...art.querySelectorAll("[id]")]){
      const orig=def.id;
      def.id=key+orig;
      for(const node of art.querySelectorAll("[fill],[stroke],[clip-path]")){
        for(const a of ["fill","stroke","clip-path"]) if(node.getAttribute(a)==="url(#"+orig+")")node.setAttribute(a,"url(#"+def.id+")");
      }
    }
    return art;
  }
  function noCover(image){
    if(!image.isConnected||image.nextElementSibling?.classList.contains("film-art"))return;
    image.after(placeholder());
  }
  function refreshCover(image){
    if(!image || !image.visible || image.hasAttribute("src"))return;
    if(image.busy){image.refresh=true;return}
    image.busy=true;
    lib("poster",image.dataset.id,{checkLive:mode!=="missing",page:homePage}).then(src=>{
      if(!image.isConnected||!image.visible)return;
      if(src){
        image.parentNode.querySelector(".film-art")?.remove();
        image.src=src;
      }else noCover(image);
    }).catch(()=>noCover(image)).finally(()=>{
      image.busy=false;
      if(image.refresh){image.refresh=false;refreshCover(image)}
    });
  }
  window.updateCover=id=>refreshCover(canvas.querySelector('img[data-id="'+id+'"]'));
  const covers=new IntersectionObserver(entries=>{
    for(const e of entries){
      const image=e.target;
      if(!e.isIntersecting) {image.removeAttribute("src");image.visible=false;continue}
      image.visible=true;
      refreshCover(image);
    }
  },{rootMargin:"180px"});
  // The mounted cards are the entire filtered result. Hidden records cannot be selected.
  const checkedIDs=()=>new Set([...canvas.querySelectorAll(".record-check:checked")].map(box=>box.value));
  function syncSelection(){
    const count=canvas.querySelectorAll(".record-check:checked").length;
    const total=canvas.querySelectorAll(".record-check").length;
    const wasHidden=$("selectionBar").hidden;
    $("selectionBar").hidden=count===0;
    $("fileButtons").hidden=count>0;
    $("selectionCount").textContent="已选 "+count+" 条";
    $("checkAll").checked=count>0 && count===total;
    $("checkAll").indeterminate=count>0 && count<total;
    if(count && wasHidden)fx.island($("selectionBar"));
    else if(count)fx.spring($("selectionCount"));
    else if(!wasHidden)fx.enter($("fileButtons"));
  }
  function checkAll(checked){
    for(const box of canvas.querySelectorAll(".record-check"))box.checked=checked;
    syncSelection();
  }
  function selectionBar(){
    const bar=el("div","selection-bar"),count=span(""),all=el("input"),label=el("label");
    bar.id="selectionBar";bar.hidden=true;
    count.id="selectionCount";count.setAttribute("aria-live","polite");
    all.type="checkbox";all.id="checkAll";all.onchange=()=>checkAll(all.checked);
    label.append(all,"全选当前结果");
    const remove=button("删除记录","trash",async()=>{
      const ids=checkedIDs();
      if(!ids.size)return;
      remove.disabled=true;
      try{
        if(await invoke("deleteRecords","",{ids:[...ids]}) && bar.isConnected){
          let visible=0;
          for(const box of canvas.querySelectorAll(".record-check:checked")){
            const preview=box.closest(".lib-card").querySelector(".lib-visual");
            const bounds=preview.getBoundingClientRect();
            if(bounds.top>innerHeight || visible===3)break;
            if(bounds.bottom>0){fx.dissolve(preview);visible++}
          }
          if(!visible)fx.dissolve(remove);
          history=history.filter(item=>!ids.has(item.id));
          populate();
          window.appToast("已删除 "+ids.size+" 条记录，视频和批注文件已保留");
        }
      }finally{remove.disabled=false}
    },"delete-records","删除选中的首页记录，保留视频和批注文件");
    bar.append(label,count,button("取消选择",null,()=>checkAll(false),"","取消选择  Esc"),remove);
    return bar;
  }
  function makeCard(item,checked){
    const row=el("article","lib-card");
    const name=item.name.replace(/\.[^.]+$/,"");
    const pick=el("label","record-pick"),box=el("input","record-check");
    box.type="checkbox";box.value=item.id;box.checked=checked;
    box.setAttribute("aria-label","选择记录 · "+name);
    box.onchange=syncSelection;
    pick.title="选择记录";pick.append(box);
    const open=button("",null,()=>invoke("open",item.id),"lib-open",(item.live?"继续审片 · ":"查看历史批注 · ")+name);
    const main=span("lib-visual");
    const image=el("img");
    image.alt="";
    image.dataset.id=item.id;
    image.decoding="async";
    main.append(image);
    covers.observe(image);
    const status=item.live?(item.time>0?"继续审片":"已关联视频"):item.removed?"视频已清理":"视频未找到";
    const badge=span("lib-badge"+(item.live?"":" offline"),status);
    if(item.duration)main.append(span("lib-length",time(item.duration)));
    const hover=span("lib-hover");
    hover.append(icon(item.live?"play":"note"));
    main.append(hover);
    if(item.time>0 && item.duration>0 && item.live){
      const progress=span("lib-progress");progress.style.width=Math.min(100,100*item.time/item.duration)+"%"; main.append(progress);
    }
    const title=span("lib-name",name);
    title.title=item.path;
    const meta=span("lib-facts");
    const res=item.height===2160?"4K":item.height?item.height+"P":"";
    if(res)main.append(span("lib-res",res));
    const specs=span("lib-specs");
    if(res)specs.append(span("lib-format",res));
    if(item.live)specs.append(span("lib-size",item.size));
    meta.append(span("lib-saved",item.saved),specs);
    const summary=item.pending?item.pending+" 待改":item.draft?"有草稿":item.total?"已完成":"";
    if(summary)meta.append(span("lib-summary"+(item.pending||item.draft?" waiting":""),summary));
    open.setAttribute("aria-label",[open.title,item.live?"":status,summary,item.saved].filter(Boolean).join("，"));
    open.append(main,title,meta,badge);
    const actions=el("div","lib-actions");
    actions.append(button(item.total+" 条批注","note",()=>invoke("notes",item.id),"lib-notes","查看 "+item.total+" 条批注和保存的截图"),span("spacer"),
      button("","folder",()=>invoke("find",item.id),"icon-btn","在访达中显示"),
      button("","link",()=>invoke("link",item.id),"icon-btn","复制本机审片链接"));
    if(item.live)actions.append(button("清理视频","trash",()=>invoke("trash",item.id),"recycle","仅将关联视频移到废纸篓，保留批注和字幕"));
    else actions.append(button("重新关联","import",()=>invoke("relink",item.id)));
    row.append(pick,open,actions);
    row.dataset.record=item.id;
    return row;
  }
  function populate(){
    const root=$("libContent");
    const selected=checkedIDs();
    covers.disconnect();
    root.replaceChildren();
    const subset=history.filter(r=>(
      mode==="all" || mode==="pending"&&r.pending || mode==="gone"&&r.removed || mode==="missing"&&!r.live&&!r.removed
    ) && r.name.toLowerCase().includes(query.trim().toLowerCase()));
    $("recCount").textContent=subset.length;
    const scanning=checking && mode==="missing";
    root.setAttribute("aria-busy",String(scanning));
    if(!subset.length){
      const blank=el("div","blank-library");
      if(scanning) blank.append(placeholder(),el("strong","","正在检查视频是否可用…"));
      else blank.append(placeholder(),el("strong","",history.length?"没有匹配的记录":"开始第一次审片"),
        span("",history.length?"换个文件名或筛选条件试试":"拖入视频，或导入已有的 .review 记录文件夹"));
      if(!history.length)blank.append(button("选择本地视频","folder",openVideo,"primary"));
      root.append(blank);
    }else{
      const grid=el("div","lib-cards");
      grid.append(...subset.map(item=>makeCard(item,selected.has(item.id))));
      root.append(grid);
    }
    syncSelection();
  }
  function showPage(){
    rememberScroll();
    fx.stop();
    shell.hidden=true;
    canvas.hidden=false;
    canvas.replaceChildren();
    covers.disconnect();
    pictureSerial++;
  }
  window.unavailable=(id,token)=>{
    if(token!==homePage || mode==="missing")return;
    const entry=history.find(r=>r.id===id);
    if(!entry || !entry.live || canvas.hidden || !$("libContent"))return;
    entry.live=false;
    populate();
  };
  window.showLibrary=rows=>{
    showPage();
    history=rows;
    const top=header();
    const files=el("div");files.id="fileButtons";
    files.append(button("导入记录","import",()=>invoke("import"),"","关联已有的 .review 文件夹"),button("打开视频","plus",openVideo,"primary"));
    top.append(span("spacer"),appearance(),files,selectionBar());
    const page=el("div","library-scroll"),inner=el("div","library-inner");
    const head=el("div","shelf-head"),title=el("h2","","审片记录"),count=span("");
    count.id="recCount";
    title.append(count);
    const hint=span("linked-hint","原地读取视频，仅保存记录和小图");
    hint.prepend(icon("lock"));
    const find=el("label","lib-find"),search=el("input");
    search.type="search";search.placeholder="搜索视频名称";search.value=query;
    search.setAttribute("aria-label",search.placeholder);
    search.oninput=()=>{query=search.value; populate()};
    find.append(icon("search"),search);
    head.append(title,hint,span("spacer"),find);
    const legend=el("div","shelf-legend"),tabs=el("div","shelf-modes");
    for(const [value,label] of modes){
      const tab=button(label,null,()=>{
        if(mode===value)return checkMedia();
        fx.liquid(tabs.querySelector(".chosen"),tab);
        mode=value;
        for(const x of tabs.querySelectorAll("button")){x.classList.toggle("chosen",x===tab);x.setAttribute("aria-pressed",String(x===tab))}
        if(mode==="missing" && history.length && !checking) checkMedia();else populate();
        fx.stack($("libContent"),".lib-card,.blank-library");
      },value===mode?"chosen":"");
      tab.dataset.mode=value;
      tab.setAttribute("aria-pressed",String(value===mode));
      tabs.append(tab);
    }
    legend.append(tabs,span("spacer"),span("sort-order","最近审片优先"),
      choices("layout","视图",[["list","列表","list"],["grid","网格","grid"]]));
    const content=el("div");content.id="libContent";
    inner.append(head,legend,content);page.append(inner);canvas.append(top,page);
    if(mode==="missing" && history.length) checkMedia();else populate();
    page.scrollTop=scrollTop;
    if(firstPaint){fx.launch(top);firstPaint=false}
    fx.enter(head);
    fx.stack(content,".lib-card,.blank-library");
  };
  window.showRecord=(row,notes)=>{
    showPage();
    const top=header();
    top.append(button("首页","left",()=>invoke("list"),"lib-back"),span("spacer"),appearance(),
      button("复制链接","link",()=>invoke("link",row.id)),
      row.live?button("继续审片","play",()=>invoke("open",row.id),"primary"):button("重新关联视频","import",()=>invoke("relink",row.id),"primary"));
    const record=el("div");record.id="recordPage";
    const stage=el("div","archive-stage"),heading=el("div","archive-heading");
    heading.append(span("",row.live?"批注回看":row.removed?"视频已清理":"视频未找到"),el("strong","",row.name));
    const frame=el("div","archive-shot"),foot=el("div","archive-foot");
    stage.append(heading,frame,foot);
    const aside=el("aside","archive-side"),label=el("h2","archive-list-header","审片意见");
    label.append(span("spacer"),el("small","",notes.length+" 条 · "+row.pending+" 条待改"));
    const list=el("div","archive-list");aside.append(label,list);
    for(const n of notes){
      const labelTime=n.endTime ? n.time+" → "+n.endTime : n.time;
      const sel=button("",null,async()=>{
        for(const other of list.children) other.classList.toggle("chosen",sel===other);
        sel.scrollIntoView({block:"nearest"});
        const serial=++pictureSerial;
        foot.replaceChildren(span("mono",labelTime),span("quote",n.caption || n.kind),span("spacer"),span("","←  → 切换批注"));
        frame.replaceChildren(span("",n.shot?"正在读取截图…":"这条批注没有保存截图"));
        if(!n.shot)return;
        const timer=setTimeout(()=>{
          if(serial===pictureSerial)frame.textContent="仍在读取截图，请检查原记录所在磁盘及 macOS 文件访问提示";
        },3000);
        const src=await lib("image",row.id,{number:n.id}).catch(()=>"");
        clearTimeout(timer);
        if(serial!==pictureSerial)return;
        if(!src){frame.textContent="截图文件不可用，批注文字已保留";return}
        const img=el("img");img.src=src;img.alt="第 "+n.id+" 条批注截图";frame.replaceChildren(img);
        fx.enter(foot);
      },"archive-item","查看 "+labelTime+" 批注");
      const meta=el("div","archive-meta");
      meta.append(el("b","",labelTime),span("",n.kind),span("spacer"),el("i",n.status==="done"?"resolved":"",n.status==="done"?"已完成":"待改"));
      sel.append(meta,el("p","",n.text||"见截图标注"));
      if(n.caption) sel.append(el("div","note-quote",n.caption));
      list.append(sel);
    }
    record.append(stage,aside);canvas.append(top,record);
    fx.fold(aside);fx.enter(heading);
    if(list.firstChild)list.firstChild.click();
    else frame.textContent=row.draft?"有未提交的草稿，关联视频后可继续编辑":"还没有提交批注";
  };
})();
