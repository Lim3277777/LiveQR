// Called inside the signed-in editor. Each call performs at most one transition.
const all = (root, selector) => Array.from(root.querySelectorAll(selector));
const visible = el => el && el.getClientRects().length && getComputedStyle(el).visibility !== "hidden";
const text = el => (el.innerText || el.textContent || "").replace(/\s+/g, "").trim();
const unique = list => list.length === 1 ? list[0] : null;
const control = (root, labels) => {
    const matches = all(root, 'a,button,[role="button"],span,div[data-tooltip-stop]').filter(e =>
        labels.includes(text(e)) && !e.disabled && visible(e));
    return unique(matches.filter(e => !matches.some(child => child !== e && e.contains(child))));
};
const result = (step, extra = {}) => ({step, ...extra});
if (editorPath && location.pathname.replace(/\/$/,"") !== editorPath.replace(/\/$/,"")) return result("switched");
const asset = src => { try { return new URL(src, location.href).pathname.split("/").pop(); } catch { return ""; } };
const imageSource = el => {
    if(el.tagName==="IMG") return el.currentSrc || el.src;
    const css=el.style.backgroundImage || "";
    const match=css.match(/^url\(["']?(.*?)["']?\)$/);
    return match ? match[1] : "";
};
const images = root => all(root,'img,[style*="background"]').filter(e=>imageSource(e) && visible(e));
const photos = (root,key) => images(root).filter(el=>asset(imageSource(el))===key);
const dialogs = () => all(document,'[role="dialog"],.ant-modal').filter(e => visible(e) && text(e).includes("图片设置"));
const dialog = () => dialogs().find(e=>!dialogs().some(other=>other!==e && e.contains(other)));
const imageURL = el => el.currentSrc || el.src;
const rect = el => {
    el.scrollIntoView({block:"nearest",inline:"nearest"});
    const r=el.getBoundingClientRect();
    return {x:r.x, y:r.y, width:r.width, height:r.height};
};
const click = el => { el.click(); };
if (phase === "find") {
    const rows=all(document,'tr,[role="row"],[data-row-key]').filter(e=>visible(e));
    const exact=rows.filter(row => all(row,'a,span,div,[title]').some(e=>text(e)===title.replace(/\s+/g,"") || e.title===title));
    let row=unique(exact.filter(e=>!exact.some(other=>other!==e && e.contains(other))));
    if (!exact.length && title) {
        const names=all(document,'a,span,[title]').filter(e=>visible(e) && (text(e)===title.replace(/\s+/g,"") || e.title===title));
        const name=unique(names.filter(e=>!names.some(other=>other!==e && e.contains(other))));
        for(let node=name?.parentElement,depth=0;node && depth<6;node=node.parentElement,depth++){
            if(control(node,["编辑"]) || node.querySelector('a[href*="/nedit/"],[title="编辑"]')) {row=node;break;}
        }
    }
    if (row && title) {
        row.dispatchEvent(new MouseEvent("mouseover",{bubbles:true}));
        const edit=control(row,["编辑"]) || unique(all(row,'a[href*="/nedit/"],[title="编辑"],[aria-label="编辑"]'));
        if (edit) { click(edit);return result("opening"); }
        const entry=control(row,[title.replace(/\s+/g,"")]);
        if (entry) {click(entry);return result("opening");}
    }
    if (/\/active\/activecode\/viewcode\/\d+/.test(location.pathname)) {
        const edit=control(document,["编辑","编辑内容"]);
        if(edit){click(edit);return result("opening");}
    }
    if (!exact.length && title) {
        const search=unique(all(document,'input[placeholder]').filter(e=>visible(e) && /搜索.*(二维码|活码|名称)|(二维码|活码)名称/.test(e.placeholder)));
        if(search && search.value!==title){
            Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,"value").set.call(search,title);
            search.dispatchEvent(new Event("input",{bubbles:true}));
            search.dispatchEvent(new KeyboardEvent("keydown",{key:"Enter",code:"Enter",keyCode:13,bubbles:true}));
            return result("opening");
        }
    }
    return result(exact.length>1?"ambiguous":"find");
}
if (phase === "proof") {
    const pane=document.querySelector(".cli-edit-active-code-action-new__qr-container");
    if (!pane) return result("wait");
    const qr=all(pane,"img,canvas").filter(e=>visible(e) && e.getBoundingClientRect().width>=52);
    const link=all(pane,"a[href]").some(e=>e.href===poster);
    if(link) return result("proved");
    const urls=all(pane,'img.__previewStyleImgLink,img').map(imageURL).filter(u=>u && u.startsWith("https:"));
    return result("rects",{urls:[...new Set(urls)].slice(0,5),rects:qr.slice(0,5).map(rect)});
}
const save=document.getElementById("__activeCodeSaveBtn");
if(!save || !visible(save)) return result("wait");
if (phase === "open") {
    if(dialog()) return result("opened");
    const old=unique(photos(document,oldAsset));
    if(!old) return result("wait");
    old.dispatchEvent(new MouseEvent("mouseover",{bubbles:true}));
    let zone=old.parentElement;
    for(let i=0;zone && i<7 && zone!==document.body;i++,zone=zone.parentElement){
        const edit=unique(all(zone,'[title="编辑图片"],[data-testid="basicinfo-gallery-edit"]')) ||
            control(zone,["图片设置","编辑图片"]);
        if(edit){click(edit);return result("opened");}
    }
    const edit=control(document,["图片设置"]);
    if(edit){click(edit);return result("opened");}
    return result("wait");
}
if (phase === "save") {
    if(dialog() || save.disabled || !photos(document,newAsset).length || photos(document,oldAsset).length) return result("wait");
    click(save);return result("submitted");
}
const box=dialog();
if(!box) return result("wait");
const row = unique(all(box,'[class*="uploadedRow"]').filter(visible));
const old=unique(photos(box,oldAsset)) || (window.__liveqrOriginalThumbnail && row
    ? unique(images(row).filter(el=>imageSource(el)===window.__liveqrOriginalThumbnail)) : null);

if (phase==="upload") {
    if (!old) {
        const original = row && unique(images(row));
        if(!original || !/已上传1张图片/.test(text(box))) return result("wait");
        window.__liveqrOriginalThumbnail=imageSource(original);
    }
    const inputs=all(box,'input[type=file]').filter(e=>!e.disabled && (!e.accept || /image|png|jpg|jpeg/i.test(e.accept)));
    const supply = input => {
        const bytes=Uint8Array.from(atob(png),c=>c.charCodeAt(0));
        const transfer=new DataTransfer();
        transfer.items.add(new File([bytes],"微信群码.png",{type:"image/png"}));
        input.files=transfer.files;
        input.dispatchEvent(new Event("change",{bubbles:true}));
    };
    if(inputs.length===1){supply(inputs[0]);return result("uploaded");}
    const button=control(box,["继续上传","上传图片","添加图片","点击上传"]) ||
        unique(all(box,"div,span,a").filter(e=>visible(e) && e.childElementCount===0 && text(e).endsWith("继续上传")));
    if(!button) return result("wait");
    // Some editor versions mount the file input in a portal outside the image dialog.
    let fileInput=null;
    const intercept=event=>{
        const e=event.target;
        if(e instanceof HTMLInputElement && e.type==="file"){
            event.preventDefault();
            fileInput=e;
        }
    };
    document.addEventListener("click",intercept,true);
    try {click(button);} finally {document.removeEventListener("click",intercept,true);}
    if(!fileInput) return result("wait");
    supply(fileInput);return result("uploaded");
}
if (phase==="inspect") {
    const pics=images(box).filter(e=>(e.tagName!=="IMG" || (e.complete && e.naturalWidth>=64)) && asset(imageSource(e))!==oldAsset);
    return result("candidates",{urls:[...new Set(pics.map(imageSource))].filter(u=>u.startsWith("https:")).slice(0,12)});
}
if (phase==="removeOld") {
    if(!old || !photos(box,newAsset).length)return result("wait");
    let node=old.parentElement;
    while(node && node!==box && images(node).length + (imageSource(node) ? 1 : 0)===1){
        const del=unique(all(node,'button[aria-label="删除"],[title="删除"],[aria-label="删除图片"],[title="删除图片"],[class*="deleteIcon"],[class*="delIcon"],.anticon-delete').filter(el=>!el.disabled));
        if(del){click(del);return result("removed");}
        node=node.parentElement;
    }
    return result("wait");
}
if (phase==="confirm") {
    if(old || photos(box,oldAsset).length || !photos(box,newAsset).length) return result("wait");
    const ok=control(box,["确定","完成"]);
    if(ok){click(ok);return result("confirmed");}
}
return result("wait");
