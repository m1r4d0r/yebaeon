/* 배치 편집의 그림: 새 그림 넣기, 그림 바꾸기, 자르기.
   그림 파일은 서버에 올리고 교회 Mac 경로(ImportedImages)를 받는다. 자르기는 자른 부분을 새 그림 파일(이름-crop)로 만들어
   원래 그림 옆에 두고 요소가 그 파일을 가리키게 한다. 원래 그림 파일은 그대로 남는다. */
(function(){'use strict';
 const E=YebaeonEditor,P=PP6,L=()=>window.YebaeonLayout,A=()=>window.YebaeonImageAdd,$=id=>document.getElementById(id);
 const DIRS={nw:[-1,-1],n:[0,-1],ne:[1,-1],e:[1,0],se:[1,1],s:[0,1],sw:[-1,1],w:[-1,0]};
 const originals=new Map();
 let crop=null,busy=false;
 const input=document.createElement('input');input.type='file';input.accept='image/png,image/jpeg,image/webp,image/gif,image/bmp';input.hidden=true;document.body.append(input);
 let onPick=null;input.onchange=()=>{const file=input.files[0];input.value='';if(file&&onPick)onPick(file);};
 function pick(then){if(busy||!E.ready()||!YebaeonCloud.needUser())return;onPick=then;input.value='';input.click();}
 const stemOf=path=>String(path).split('/').pop().replace(/\.[^.]+$/,'');
 async function natural(e){const file=await window.YebaeonResources?.media(P.attr(e,'source'));if(!file)throw Error('그림 파일을 아직 불러오지 못했어요. 잠시 뒤 다시 해 보세요.');const m=await PP6Render.media(file,'RVImageElement');if(!m)throw Error('브라우저가 이 그림을 열지 못했어요.');return {file,...m};}
 function say(text){E.status(text);}
 async function run(label,fn){if(busy)return;busy=true;say(label);try{await fn();}catch(error){say(error.message);}finally{busy=false;}}

 /* 새 그림: 가운데에 비율을 지켜 놓고 맨 앞에 둔다. */
 function addFile(file){if(!E.ready()||!YebaeonCloud.needUser())return;run('그림을 올리는 중…',async()=>{
  const bitmap=await createImageBitmap(file).catch(()=>null);if(!bitmap)throw Error('브라우저가 이 그림을 열지 못했어요.');const nw=bitmap.width,nh=bitmap.height;bitmap.close();
  const name=/\.(png|jpe?g|webp|gif|bmp)$/i.test(file.name||'')?file.name:'붙여넣은 그림.'+((file.type.split('/')[1]||'png').replace('jpeg','jpg'));
  const {url}=await A().upload(file,{name});const m=E.model(),k=Math.min(1,m.width*.6/nw,m.height*.6/nh),w=Math.round(nw*k),h=Math.round(nh*k);
  let made;L().edit('',()=>{made=m.doc.importNode(new DOMParser().parseFromString(P.imageElementXML({source:url,rect:{x:Math.round((m.width-w)/2),y:Math.round((m.height-h)/2),w,h},scale:'0'}),'application/xml').documentElement,true);
   made.setAttribute('displayName',stemOf(name));P.ivar(E.current(),'array','displayElements').prepend(made);});L().select(made);say('그림을 넣었어요. 문서를 저장하면 교회 Mac에도 반영돼요.');});}
 function replace(e){pick(file=>run('그림을 올리는 중…',async()=>{const id=L().idOf(e),{url}=await A().upload(file,{beside:A().plain(P.attr(e,'source'))}),target=L().byId(id);if(!target)return;
  L().edit('',()=>{target.setAttribute('source',url);target.setAttribute('format',/\.jpe?g$/i.test(file.name)?'JPEG 이미지':'PNG 이미지');});originals.delete(id);L().panel();say('그림을 바꿨어요.');}));}

 /* 자르기: 보이는 그림 틀(D) 안에서 자를 창(win)을 정한다. 창 안을 끌면 그림이 움직이고, 손잡이는 창 크기를 바꾼다. */
 function frame(e,nw,nh){const b=P.rect(e),s=P.attr(e,'scaleBehavior','0');if(s==='3')return {x:b.x,y:b.y,w:b.w,h:b.h};const k=s==='0'?Math.min(b.w/nw,b.h/nh):Math.max(b.w/nw,b.h/nh);return {x:b.x+(b.w-nw*k)/2,y:b.y+(b.h-nh*k)/2,w:nw*k,h:nh*k};}
 function startCrop(e){if(crop||busy||!e||e.tagName!=='RVImageElement')return;if(Number(P.attr(e,'rotation','0'))){say('돌린 그림은 회전을 0°로 바꾼 뒤 자를 수 있어요.');return;}if(L().locked(e))return;
  run('그림을 불러오는 중…',async()=>{const m=await natural(e),b=P.rect(e),D=frame(e,m.width,m.height),x0=Math.max(b.x,D.x),y0=Math.max(b.y,D.y);
   crop={e,id:L().idOf(e),m,D,win:{x:x0,y:y0,w:Math.min(b.x+b.w,D.x+D.w)-x0,h:Math.min(b.y+b.h,D.y+D.h)-y0},url:URL.createObjectURL(m.file),hflip:P.attr(e,'flippedHorizontally')==='true',vflip:P.attr(e,'flippedVertically')==='true'};
   crop.start={D:{...crop.D},win:{...crop.win}};build();L().hide(crop.id);L().overlay();L().panel();L().hint();say('자를 범위를 정한 뒤 Enter나 [자르기 끝]을 누르세요.');});}
 function build(){const view=document.createElement('div');view.id='layoutCropView';const flip=`scale(${crop.hflip?-1:1},${crop.vflip?-1:1})`;
  view.innerHTML=`<img class="crop-ghost" alt="" draggable="false"><div class="crop-win"><img alt="" draggable="false">${Object.keys(DIRS).map(d=>`<b class="layout-handle" data-d="${d}"></b>`).join('')}</div>`;
  for(const img of view.querySelectorAll('img')){img.src=crop.url;img.style.transform=flip;}L().space().append(view);crop.view=view;draw();
  view.addEventListener('pointerdown',onDown);}
 function draw(){const {D,win,view}=crop,g=view.querySelector('.crop-ghost'),w=view.querySelector('.crop-win'),i=w.querySelector('img');
  Object.assign(g.style,{left:D.x+'px',top:D.y+'px',width:D.w+'px',height:D.h+'px'});Object.assign(w.style,{left:win.x+'px',top:win.y+'px',width:win.w+'px',height:win.h+'px'});Object.assign(i.style,{left:(D.x-win.x)+'px',top:(D.y-win.y)+'px',width:D.w+'px',height:D.h+'px'});}
 function onDown(ev){if(ev.button!==0||!crop)return;ev.preventDefault();ev.stopPropagation();const handle=ev.target.closest('.layout-handle'),p0=L().toModel(ev),g={dir:handle?.dataset.d,D:{...crop.D},win:{...crop.win},p0};
  const move=e2=>{const p=L().toModel(e2),dx=p.x-g.p0.x,dy=p.y-g.p0.y,D=crop.D,win=crop.win;
   if(!g.dir){D.x=Math.min(g.win.x,Math.max(g.win.x+g.win.w-D.w,g.D.x+dx));D.y=Math.min(g.win.y,Math.max(g.win.y+g.win.h-D.h,g.D.y+dy));}
   else{const [hx,hy]=DIRS[g.dir],min=10;let {x,y,w,h}=g.win;
    if(hx>0)w=Math.min(D.x+D.w-x,Math.max(min,w+dx));if(hx<0){const r=x+w;x=Math.max(D.x,Math.min(r-min,x+dx));w=r-x;}
    if(hy>0)h=Math.min(D.y+D.h-y,Math.max(min,h+dy));if(hy<0){const bt=y+h;y=Math.max(D.y,Math.min(bt-min,y+dy));h=bt-y;}
    Object.assign(win,{x,y,w,h});}
   draw();};
  const up=()=>{window.removeEventListener('pointermove',move);window.removeEventListener('pointerup',up);};window.addEventListener('pointermove',move);window.addEventListener('pointerup',up);}
 function close(){if(!crop)return;crop.view?.remove();URL.revokeObjectURL(crop.url);const id=crop.id;crop=null;L().hide(null);if(L().byId(id))L().select(id);L().overlay();L().panel();L().hint();}
 function endCrop(apply){if(!crop)return;const c=crop;const same=['x','y','w','h'].every(k=>Math.abs(c.win[k]-c.start.win[k])<.5&&Math.abs(c.D[k]-c.start.D[k])<.5);
  if(!apply||same||busy){close();return;}if(!YebaeonCloud.needUser())return;
  run('자른 그림을 만드는 중…',async()=>{const {m,D,win}=c,kx=m.width/D.w,ky=m.height/D.h;let sx=(win.x-D.x)*kx,sy=(win.y-D.y)*ky;const sw=win.w*kx,sh=win.h*ky;
   if(c.hflip)sx=m.width-sx-sw;if(c.vflip)sy=m.height-sy-sh;const k=Math.min(1,4096/Math.max(sw,sh)),canvas=document.createElement('canvas');canvas.width=Math.max(1,Math.round(sw*k));canvas.height=Math.max(1,Math.round(sh*k));
   canvas.getContext('2d').drawImage(m.image,sx,sy,sw,sh,0,0,canvas.width,canvas.height);
   const source=A().plain(P.attr(c.e,'source')),jpeg=/\.jpe?g$/i.test(source),blob=await new Promise(r=>canvas.toBlob(r,jpeg?'image/jpeg':'image/png',.92));if(!blob)throw Error('자른 그림을 만들지 못했어요.');
   const name=`${stemOf(source)}-crop.${jpeg?'jpg':'png'}`,file=new File([blob],name,{type:blob.type});say('자른 그림을 올리는 중…');const {url}=await A().upload(file,{name,beside:source});
   const target=L().byId(c.id);close();if(!target)return;
   if(!originals.has(c.id))originals.set(c.id,{source:P.attr(target,'source'),rect:P.rect(target),scale:P.attr(target,'scaleBehavior','0'),format:P.attr(target,'format')});
   L().edit('',()=>{target.setAttribute('source',url);target.setAttribute('scaleBehavior','0');target.setAttribute('format',jpeg?'JPEG 이미지':'PNG 이미지');P.setRect(target,{x:Math.round(win.x),y:Math.round(win.y),w:Math.round(win.w),h:Math.round(win.h)});});
   L().panel();say('잘랐어요. 원래 그림 파일은 그대로 남아 있어요.');});}
 function restore(e){const id=L().idOf(e),o=originals.get(id);if(!o)return;L().edit('',()=>{e.setAttribute('source',o.source);e.setAttribute('scaleBehavior',o.scale);if(o.format)e.setAttribute('format',o.format);P.setRect(e,o.rect);});originals.delete(id);L().panel();}
 window.addEventListener('keydown',ev=>{if(!crop||ev.isComposing)return;if(ev.key==='Escape'||ev.key==='Enter'){ev.preventDefault();ev.stopPropagation();endCrop(ev.key==='Enter');}},true);
 $('layerAddImage').onclick=()=>pick(addFile);
 window.YebaeonLayoutImage={startCrop,endCrop,cropping:()=>!!crop,element:()=>crop?.e||null,hasOriginal:e=>originals.has(L().idOf(e)),restore,replace,addFile};
})();
