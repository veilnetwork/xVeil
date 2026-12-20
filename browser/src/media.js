import { ui } from "./language.js";
// Only use locally decrypted attachments. Never navigate to an attachment URL
// or treat a remote filename as markup, a URL or an executable format.
const formats = new Map(Object.entries({
  mp3:"audio/mpeg", wav:"audio/wav", m4a:"audio/mp4", flac:"audio/flac",
  opus:"audio/ogg", ogg:"audio/ogg", mp4:"video/mp4", webm:"video/webm",
  mov:"video/quicktime", png:"image/png", jpg:"image/jpeg", jpeg:"image/jpeg",
  webp:"image/webp", gif:"image/gif"
}));
export function mediaType(name) {
  return formats.get(/\.([a-z0-9]+)$/i.exec(name)?.[1].toLowerCase());
}
export function catalog(lines) {
  return lines.filter(l=>(l.slot || l.data) && mediaType(l.b))
    .map(l=>({id:l.i,name:l.b})).reverse();
}

// A file ID can have concurrent versions. Bind the viewer to the exact
// verified entry, including its holder, rather than a filename or UI index.
export function cloudCatalog(rows,local) {
  return rows.filter(r=>r.type==="file" && r.source && r.cid && mediaType(r.name))
    .sort((a,b)=>b.modified-a.modified)
    .map(r=>({
      id:JSON.stringify([r.id,r.cid,r.source,r.modified,r.revision,r.name]),
      name:r.name,remote:r.source!==local,
    }));
}

const tabs = () => [["",ui("Все", "All")],["audio",ui("Музыка", "Music")],["video",ui("Видео", "Video")],["image",ui("Фото", "Photos")]];
export function library(send,cloud=false) {
  const heading=()=>cloud?ui("Медиа облака", "Cloud media"):ui("Медиа чата", "Chat media");
  let dialog, url, stage, pending, selected, title, list, items, request;
  function unload() {
    if(cloud && pending) send("cancelPreview",{request:pending});
    pending=undefined;
    const player=stage?.firstElementChild;
    if(player) {
      player.onended=player.onerror=null;
      player.pause?.();
      player.removeAttribute("src");
      player.load?.();
      player.remove();
    }
    if(url) URL.revokeObjectURL(url);
    url=undefined;
  }
  function close() {
    request=undefined;
    unload();
    dialog?.close();
    dialog?.remove();
    dialog=stage=list=items=title=selected=undefined;
  }
  function add(root,tag,text) {
    const node=document.createElement(tag);
    if(text) node.textContent=text;
    root.append(node);
    return node;
  }
  function choose(index) {
    unload();
    selected=index;
    Array.from(list.children).forEach((el,i)=>el.setAttribute("aria-current",String(i===index)));
    title.textContent=items[index].name;
    stage.textContent=items[index].remote?ui("Получаем файл с другого устройства…", "Getting file from another device…"):ui("Открываем файл…", "Opening file…");
    pending=crypto.randomUUID();
    send("preview",{id:items[index].id,request:pending});
  }
  function render(file) {
    const {name}=items[selected];
    const type=mediaType(name);
    if(!file || file.name!==name || !type) {
      stage.textContent=cloud?ui("Не удалось открыть файл. Проверьте связь с устройством и откройте медиатеку заново.", "Could not open the file. Check the connection to your device and reopen the media library."):ui("Файл больше не доступен в этом чате.", "This file is no longer available in the chat.");
      return;
    }
    stage.replaceChildren();
    const tag=type.split("/")[0];
    const player=add(stage,tag==="image"?"img":tag);
    player.onerror=()=>{
      unload();
      stage.textContent=cloud?ui("Браузер не поддерживает этот файл. Его можно скачать из облака.", "Your browser does not support this file. Download it from the cloud."):ui("Браузер не смог открыть файл. Его можно сохранить из чата.", "Your browser could not open this file. Save it from the chat.");
    };
    if(tag==="image") player.alt=name;
    else {
      player.controls=true;
      player.playsInline=true;
      player.onended=()=>{
        if(tag==="audio" && !items[selected+1]?.remote && mediaType(items[selected+1]?.name)?.startsWith("audio/"))
          choose(selected+1);
      };
    }
    url=URL.createObjectURL(new Blob([file.bytes],{type}));
    player.src=url;
    player.play?.().catch(()=>{}); // Native controls stay available if autoplay is denied.
  }
  function show(all) {
    dialog=add(document.body,"dialog");
    dialog.className="xv-call xv-library";
    dialog.setAttribute("aria-label",heading());
    dialog.oncancel=e=>{e.preventDefault();close();};
    const head=add(dialog,"header");
    add(head,"h2",heading());
    add(head,"button",ui("Закрыть", "Close")).onclick=close;
    const filters=add(dialog,"div");
    title=add(dialog,"strong");
    stage=add(dialog,"section");
    stage.setAttribute("aria-live","polite");
    list=add(dialog,"nav");
    for(const [kind,label] of tabs()){
      const button=add(filters,"button",label);
      button.onclick=()=>{
        unload();
        title.textContent="";
        list.replaceChildren();
        items=all.filter(item=>mediaType(item.name)?.startsWith(kind));
        for(const tab of filters.children) tab.setAttribute("aria-pressed",String(tab===button));
        stage.textContent=items.length?ui("Выберите файл", "Choose a file"):cloud?ui("В облаке пока нет доступных медиа.", "No media available in the cloud yet."):ui("Здесь появятся загруженные файлы этого чата.", "Files downloaded in this chat will appear here.");
        items.forEach(({name,remote},i)=>{
          const row=add(list,"button",name);
          if(remote) add(row,"small",ui(" · С другого устройства", " · From another device"));
          row.onclick=()=>choose(i);
        });
      };
    }
    filters.firstElementChild.click();
    dialog.showModal();
  }
  return {
    close,
    open(){
      close();
      request=crypto.randomUUID();
      send("catalog",{request});
    },
    receive(m){
      if(m.catalog && request && m.request===request){
        request=undefined;
        show(m.catalog);
      } else if(pending && m.request===pending){
        pending=undefined;
        render(m.preview);
      }
    }
  };
}
