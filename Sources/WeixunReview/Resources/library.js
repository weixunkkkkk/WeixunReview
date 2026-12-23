(()=>{
  "use strict";
  const $=id=>document.getElementById(id);
  const canvas=$('library'),shell=document.querySelector('.shell');
  const lib=(action,id="",props={})=>window.webkit.messageHandlers.review.postMessage({op:"library",project:"",action,id,...props});
  const invoke=(...a)=>lib(...a).catch(e=>window.appToast(e.message||String(e),3500));
  const symbol={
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
  const home=button("首页","home",()=>invoke("home"),"","返回审片首页  ⌘1");
  home.id="btnHome";
  document.querySelector(".file-info").before(home);
  const originalLoad=window.loadProject;
  window.loadProject=p=>{
    if(p){
      canvas.hidden=true;
      shell.hidden=false;
      canvas.replaceChildren();
      covers.disconnect();
      pictureSerial++;
    }
    return originalLoad(p);
  };
  document.addEventListener("keydown",e=>{
    if(canvas.hidden)return;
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
  let history=[],mode="all",query="",pictureSerial=0;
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
    lib("poster",image.dataset.id).then(src=>{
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
  function makeCard(item){
    const row=el("article","lib-card");
    const main=button("",null,()=>invoke("open",item.id),"lib-visual",item.live?"继续审片":"查看历史批注");
    const image=el("img");
    image.alt="";
    image.dataset.id=item.id;
    image.decoding="async";
    main.append(image);
    covers.observe(image);
    const status=item.live?(item.time>0?"继续审片":"已关联视频"):item.removed?"视频已清理":"视频未找到";
    main.append(span("lib-badge"+(item.live?"":" offline"),status));
    if(item.duration)main.append(span("lib-length",time(item.duration)));
    if(item.height)main.append(span("lib-res",item.height===2160?"4K":item.height+"P"));
    const hover=span("lib-hover");
    hover.append(icon(item.live?"play":"note"));
    main.append(hover);
    if(item.time>0 && item.duration>0 && item.live){
      const progress=span("lib-progress");progress.style.width=Math.min(100,100*item.time/item.duration)+"%"; main.append(progress);
    }
    const body=el("div","lib-card-info");
    const title=el("h3","lib-name",item.name.replace(/\.[^.]+$/,""));
    title.title=item.path;
    const meta=el("div","lib-facts");
    meta.append(span("",item.saved));
    if(item.live)meta.append(span("","·"),span("",item.size));
    meta.append(span("spacer"));
    if(item.pending)meta.append(span("waiting",item.pending+" 待改"));
    else if(item.draft)meta.append(span("waiting","有草稿"));
    else if(item.total)meta.append(span("","已完成"));
    const actions=el("div","lib-actions");
    actions.append(button(item.total+" 条批注","note",()=>invoke("notes",item.id),"","查看批注和保存的截图"),span("spacer"),
      button("","folder",()=>invoke("find",item.id),"icon-btn","在访达中显示"),
      button("","link",()=>invoke("link",item.id),"icon-btn","复制本机审片链接"));
    if(item.live)actions.append(button("清理视频","trash",()=>invoke("trash",item.id),"recycle","仅将关联视频移到废纸篓，保留批注和字幕"));
    else actions.append(button("重新关联","import",()=>invoke("relink",item.id)));
    body.append(title,meta,actions); row.append(main,body);
    row.dataset.record=item.id;
    return row;
  }
  function populate(){
    const root=$("libContent");
    covers.disconnect();
    root.replaceChildren();
    const subset=history.filter(r=>(
      mode==="all" || mode==="pending"&&r.pending || mode==="gone"&&r.removed || mode==="missing"&&!r.live&&!r.removed
    ) && r.name.toLowerCase().includes(query.trim().toLowerCase()));
    $("recCount").textContent=subset.length;
    if(!subset.length){
      const blank=el("div","blank-library");
      blank.append(placeholder(),el("strong","",history.length?"没有匹配的记录":"开始第一次审片"),
        span("",history.length?"换个文件名或筛选条件试试":"拖入视频，或导入已有的 .review 记录文件夹"));
      if(!history.length)blank.append(button("选择本地视频","folder",openVideo,"primary"));
      root.append(blank);
    }else{
      const grid=el("div","lib-cards");
      grid.append(...subset.map(makeCard));
      root.append(grid);
    }
  }
  function showPage(){
    shell.hidden=true;
    canvas.hidden=false;
    canvas.replaceChildren();
    covers.disconnect();
    pictureSerial++;
  }
  window.unavailable=id=>{
    const entry=history.find(r=>r.id===id);
    if(!entry || !entry.live || canvas.hidden || !$("libContent"))return;
    entry.live=false;
    populate();
  };
  window.showLibrary=rows=>{
    showPage();
    history=rows;
    const top=header();
    top.append(span("spacer"),button("导入记录","import",()=>invoke("import"),"","关联已有的 .review 文件夹"),button("打开视频","plus",openVideo,"primary"));
    const page=el("div","library-scroll"),inner=el("div","library-inner");
    const head=el("div","shelf-head"),title=el("h2","","审片记录"),count=span("");
    count.id="recCount";
    title.append(count);
    const hint=span("linked-hint","原地读取视频，仅保存记录和小图");
    hint.prepend(icon("lock"));
    const find=el("label","lib-find"),search=el("input");
    search.type="search";search.placeholder="搜索视频名称";search.value=query;
    search.oninput=()=>{query=search.value; populate()};
    find.append(icon("search"),search);
    head.append(title,hint,span("spacer"),find);
    const legend=el("div","shelf-legend"),tabs=el("div","shelf-modes");
    for(const [value,label] of modes){
      const tab=button(label,null,()=>{
        mode=value;
        for(const x of tabs.children){x.classList.toggle("chosen",x===tab);x.setAttribute("aria-pressed",String(x===tab))}
        populate();
      },value===mode?"chosen":"");
      tab.dataset.mode=value;
      tab.setAttribute("aria-pressed",String(value===mode));
      tabs.append(tab);
    }
    legend.append(tabs,span("spacer"),span("sort-order","最近审片优先"));
    const content=el("div");content.id="libContent";
    inner.append(head,legend,content);page.append(inner);canvas.append(top,page);
    populate();
  };
  window.showRecord=(row,notes)=>{
    showPage();
    const top=header();
    top.append(button("首页","left",()=>invoke("list"),"lib-back"),span("spacer"),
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
      },"archive-item","查看 "+labelTime+" 批注");
      const meta=el("div","archive-meta");
      meta.append(el("b","",labelTime),span("",n.kind),span("spacer"),el("i",n.status==="done"?"resolved":"",n.status==="done"?"已完成":"待改"));
      sel.append(meta,el("p","",n.text||"见截图标注"));
      if(n.caption) sel.append(el("div","note-quote",n.caption));
      list.append(sel);
    }
    record.append(stage,aside);canvas.append(top,record);
    if(list.firstChild)list.firstChild.click();
    else frame.textContent=row.draft?"有未提交的草稿，关联视频后可继续编辑":"还没有提交批注";
  };
})();
