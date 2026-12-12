/* 배치 편집: 슬라이드 위 요소를 고르고 끌어 옮기고 크기·회전을 바꾸며, 오른쪽 칸에서 서식을 고친다.
   바꾼 값은 곧바로 PP6 XML에 쓴다. 잠금은 이 화면에서만 쓰는 표시라 문서에 들어가지 않는다.
   요소는 UUID로 기억한다(실행취소는 문서를 다시 읽어 요소 객체가 바뀐다). */
(function(){'use strict';
 const E=YebaeonEditor,P=PP6,$=id=>document.getElementById(id);
 const DIRS={nw:[-1,-1],n:[0,-1],ne:[1,-1],e:[1,0],se:[1,1],s:[0,1],sw:[-1,1],w:[-1,0]};
 const FILLS=['rgba(0,0,0,0.45)'];
 const locks=new Set();
 let sel=null,multi=[],tab='text',alignTo='sel',slideIndex=-1,key='',gesture=null,drawID=0,armed=null,swipe=null,lastTap={id:null,t:0},paintQueued=0,lastEdit={k:'',t:0},clip=null,pasteCount=0,clipFired=false,hideId=null,scale=1,menuOpen=false;
 const T=()=>window.YebaeonLayoutText,I=()=>window.YebaeonLayoutImage;
 const list=()=>Array.from(P.ivar(E.current(),'array','displayElements')?.children||[]);
 const idOf=e=>P.attr(e,'UUID')||P.attr(e,'uuid')||'i'+list().indexOf(e);
 const byId=id=>id?list().find(e=>idOf(e)===id)||null:null;
 const editable=e=>!!e&&!!P.ivar(e,'RVRect3D','position');
 const isText=e=>e?.tagName==='RVTextElement',isImage=e=>e?.tagName==='RVImageElement';
 const rot=e=>Number(P.attr(e,'rotation','0'))||0;
 const ids=()=>multi.length?multi:(sel?[sel]:[]);
 const W=()=>E.model().width,H=()=>E.model().height;
 const f6=n=>(Math.round(Number(n)*1e6)/1e6).toFixed(6);
 const esc=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
 const box=e=>({...P.rect(e),rot:rot(e)});
 function safe(fn){return (...args)=>{try{return fn(...args);}catch(error){E.status(error.message);}};}
 function name(e){const i=list().indexOf(e);return P.attr(e,'displayName')||(isText(e)?'글상자 '+(i+1):isImage(e)?'그림':'영상');}
 // 이어지는 같은 종류의 변경(밀기·슬라이더·색)은 실행취소 한 번으로 묶는다.
 function edit(k,fn){const t=Date.now();if(!k||k!==lastEdit.k||t-lastEdit.t>900)E.beginEdit();else E.markDirty();lastEdit={k:k||'',t};fn();E.refreshPreview();overlay();queuePaint();}

 /* 색: PP6는 "r g b a"(0~1) 실수로 적는다. */
 const toHex=c=>{const s=String(c||'');if(s.startsWith('#'))return s.slice(0,7);const m=s.match(/[\d.]+/g)||[];return '#'+[0,1,2].map(i=>Math.round(Number(m[i]||0)).toString(16).padStart(2,'0')).join('');};
 /* 색 원: 흰색·검정 다음에 최근 쓴 색(이 브라우저에 저장) */
 const RECENT_KEY='yebaeon.layout.recentColors';
 const recentColors=()=>{try{const l=JSON.parse(localStorage.getItem(RECENT_KEY)||'[]');return Array.isArray(l)?l.filter(c=>/^#[0-9a-f]{6}$/.test(c)):[];}catch{return [];}};
 function useColor(c){const h=toHex(c).toLowerCase();if(!/^#[0-9a-f]{6}$/.test(h)||h==='#ffffff'||h==='#000000')return;try{localStorage.setItem(RECENT_KEY,JSON.stringify([h,...recentColors().filter(x=>x!==h)].slice(0,8)));}catch{}}
 const palette=n=>['#ffffff','#000000',...recentColors().slice(0,n)];
 function floats(css,alpha){const s=String(css).trim();let r,g,b,a=1;if(s.startsWith('#')){r=parseInt(s.slice(1,3),16);g=parseInt(s.slice(3,5),16);b=parseInt(s.slice(5,7),16);}else{const m=s.match(/[\d.]+/g)||[0,0,0];[r,g,b]=m.slice(0,3).map(Number);if(m[3]!=null)a=Number(m[3]);}if(alpha!=null)a=alpha;return [r/255,g/255,b/255,a].map(n=>String(Math.round(n*1e6)/1e6)).join(' ');}
 function cssOf(fl){const v=String(fl||'').trim().split(/\s+/).map(Number);if(v.length<3||!v.every(Number.isFinite))return null;return {hex:'#'+v.slice(0,3).map(n=>Math.round(n*255).toString(16).padStart(2,'0')).join(''),alpha:v[3]??1};}

 /* 테두리(stroke 사전)와 그림자 문자열 */
 function strokeOf(e){const d=P.ivar(e,'dictionary','stroke'),c=cssOf(d?.querySelector('[rvXMLDictionaryKey="RVShapeElementStrokeColorKey"]')?.textContent);return {on:P.attr(e,'drawingStroke')==='true',width:Number(d?.querySelector('[rvXMLDictionaryKey="RVShapeElementStrokeWidthKey"]')?.textContent)||0,color:c?.hex||'#ffffff'};}
 function setStroke(e,{on,width,color}){let d=P.ivar(e,'dictionary','stroke');if(!d){d=e.ownerDocument.createElement('dictionary');d.setAttribute('rvXMLIvarName','stroke');P.ivar(e,'RVRect3D','position')?.after(d);}
  const item=(tag,k,hint)=>{let n=d.querySelector(`[rvXMLDictionaryKey="${k}"]`);if(!n){n=e.ownerDocument.createElement(tag);n.setAttribute('rvXMLDictionaryKey',k);if(hint)n.setAttribute('hint',hint);d.append(n);}return n;};
  if(color!=null)item('NSColor','RVShapeElementStrokeColorKey').textContent=floats(color,1);if(width!=null)item('NSNumber','RVShapeElementStrokeWidthKey','float').textContent=f6(width);if(on!=null)e.setAttribute('drawingStroke',String(on));}
 function shadowOf(e){const parts=(P.ivar(e,'shadow','shadow')?.textContent||'').split('|'),c=cssOf(parts[1])||{hex:'#000000',alpha:.33},o=parts[2]?.match(/-?\d+(?:\.\d+)?/g)?.map(Number)||[4,-4];
  const dist=Math.round(Math.hypot(o[0]||0,o[1]||0)),angle=dist?Math.round((Math.atan2(o[1]||0,o[0]||0)*180/Math.PI+360)%360):270;return {on:P.attr(e,'drawingShadow')==='true',color:c.hex,alpha:Math.round(c.alpha*100),blur:Math.round(Number(parts[0])||0),angle,dist};}
 // PP6 그림자 y는 위쪽이 +다. 각도 270°는 아래로 떨어지는 그림자.
 function setShadow(e,s){let n=P.ivar(e,'shadow','shadow');if(!n){n=e.ownerDocument.createElement('shadow');n.setAttribute('rvXMLIvarName','shadow');P.ivar(e,'RVRect3D','position')?.after(n);}
  const a=s.angle*Math.PI/180,x=Math.round(s.dist*Math.cos(a)*100)/100,y=Math.round(s.dist*Math.sin(a)*100)/100;n.textContent=`${f6(s.blur)}|${floats(s.color,s.alpha/100)}|{${x}, ${y}}`;e.setAttribute('drawingShadow',String(!!s.on));}

 /* 글자 서식: 글 편집 중이면 고른 글자에, 아니면 글상자 전체에 */
 const runsOf=e=>P.parseRTF(P.textNode(e)?.textContent||'');
 const editingThis=e=>!!T()?.active()&&T().element()===e;
 function textStyle(e){if(editingThis(e))return T().selectionStyle();const p=runsOf(e);return p.runs[0]?.style||p.emptyStyle;}
 function textPatch(e,patch,paragraph=false,k){if(!isText(e))return;if(editingThis(e)){T().format(patch,paragraph);return;}edit(k||'fmt',()=>P.formatRange(e,0,Infinity,patch));panel();}
 function toggleStyle(e,k){if(editingThis(e)){T().toggle(k);return;}const p=runsOf(e),all=p.runs.length?p.runs.every(r=>!!r.style[k]):!!p.emptyStyle[k];textPatch(e,{[k]:!all});}

 /* 좌표: 겹친 층은 문서 단위(px) 그대로 두고 화면 크기에 맞게 줄인다. */
 function space(){let s=$('layoutSpace');if(!s){s=document.createElement('div');s.id='layoutSpace';s.innerHTML='<div id="layoutBoxes"></div><div id="layoutGuides"></div><div id="layoutMulti"></div><div id="layoutMarquee" hidden></div><div id="layoutSel" hidden><i class="layout-stem"></i><b class="layout-rot" title="돌리기"></b>'+Object.keys(DIRS).map(d=>`<b class="layout-handle" data-d="${d}"></b>`).join('')+'</div>';$('layoutOverlay').replaceChildren(s);}return s;}
 function fitSpace(){if(!E.ready())return;const s=space(),w=$('layoutStage').getBoundingClientRect().width||1;scale=w/W();s.style.width=W()+'px';s.style.height=H()+'px';s.style.transform=`scale(${scale})`;s.style.setProperty('--k',String(1/scale));}
 const toModel=ev=>{const r=space().getBoundingClientRect();return {x:(ev.clientX-r.left)/scale,y:(ev.clientY-r.top)/scale};};
 const place=(n,b)=>{n.style.left=b.x+'px';n.style.top=b.y+'px';n.style.width=b.w+'px';n.style.height=b.h+'px';n.style.transform=`rotate(${b.rot||0}deg)`;};
 const bounds=bs=>{const x=Math.min(...bs.map(b=>b.x)),y=Math.min(...bs.map(b=>b.y));return {x,y,w:Math.max(...bs.map(b=>b.x+b.w))-x,h:Math.max(...bs.map(b=>b.y+b.h))-y};};
 function overlay(){if(!E.ready()||E.view()!=='editor')return;fitSpace();const root=$('layoutBoxes');root.replaceChildren();
  for(const e of list().slice().reverse()){if(!editable(e))continue;const id=idOf(e),n=document.createElement('div');n.className='layer-box'+(ids().includes(id)?' active':'')+(locks.has(id)?' locked':'')+(id===hideId?' hidden-box':'');n.dataset.id=id;n.setAttribute('aria-label',name(e));place(n,box(e));root.append(n);}
  const m=$('layoutMulti'),s=$('layoutSel');m.replaceChildren();
  if(multi.length){s.hidden=true;for(const id of multi){const e=byId(id);if(!e)continue;const n=document.createElement('i');n.className=locks.has(id)?'locked':'';place(n,box(e));m.append(n);}const frame=document.createElement('b');place(frame,{...bounds(multi.map(byId).filter(Boolean).map(e=>P.rect(e))),rot:0});m.append(frame);return;}
  const e=byId(sel);if(!e||!editable(e)||I()?.cropping()){s.hidden=true;return;}s.hidden=false;place(s,box(e));s.classList.toggle('locked',locks.has(sel));s.classList.toggle('editing',!!T()?.active());}
 function queuePaint(){cancelAnimationFrame(paintQueued);paintQueued=requestAnimationFrame(()=>paint());}
 async function paint(){if(!E.ready()||E.view()!=='editor')return;const token=++drawID,model=E.model(),canvas=$('layoutCanvas');PP6Render.fit(canvas,model,1280);overlay();
  // 글 편집·자르기 중인 요소는 캔버스에서 빼고 그 위 편집 층으로 보여 준다.
  let target=E.current();const skip=hideId?list().findIndex(e=>idOf(e)===hideId):-1;if(skip>=0){target=target.cloneNode(true);P.ivar(target,'array','displayElements')?.children[skip]?.remove();}
  const warnings=await PP6Render.draw(canvas,model,target,new Map());if(token===drawID)$('layoutMessage').textContent=warnings.join(' · ');}

 /* 고르기 */
 function setSel(next,primary){next=[...new Set(next)].filter(id=>byId(id));if(T()?.active()&&!(next.length===1&&next[0]===idOf(T().element())))T().stop();if(I()?.cropping()&&!(next.length===1&&next[0]===idOf(I().element())))I().endCrop(true);
  multi=next.length>1?next:[];sel=next.length?(next.includes(primary)?primary:next[next.length-1]):null;overlay();panel();layers();hint();}
 const select=e=>{const id=!e?null:typeof e==='string'?e:idOf(e);setSel(id?[id]:[],id);};

 /* 스냅: 슬라이드 가장자리·가운데와 다른 요소의 가장자리·가운데 */
 function snapLines(skip){const xs=[0,W()/2,W()],ys=[0,H()/2,H()];for(const e of list()){if(skip.includes(idOf(e))||!editable(e))continue;const b=P.rect(e);xs.push(b.x,b.x+b.w/2,b.x+b.w);ys.push(b.y,b.y+b.h/2,b.y+b.h);}return {xs,ys};}
 function nearest(lines,values){const limit=8/scale;let best=null;for(const v of values)for(const t of lines){const d=t-v;if(Math.abs(d)<limit&&(!best||Math.abs(d)<Math.abs(best.d)))best={d,t};}return best;}
 function guides(g,axis){const el=$('layoutGuides');if(!el)return;el.className=axis?'axis':'';el.innerHTML=(g.x!=null?`<i class="gv" style="left:${g.x}px"></i>`:'')+(g.y!=null?`<i class="gh" style="top:${g.y}px"></i>`:'');}
 function badge(text,ev){let b=$('layoutBadge');if(!b){b=document.createElement('div');b.id='layoutBadge';b.className='layout-badge';document.body.append(b);}if(text==null){b.hidden=true;return;}b.textContent=text;b.hidden=false;b.style.left=Math.min(innerWidth-130,(ev?.clientX??innerWidth/2)+16)+'px';b.style.top=((ev?.clientY??80)+18)+'px';}

 /* 손가락: 한 번 누른 상자만 움직인다. 빈 곳이나 누르지 않은 상자를 가로로 밀면 장을 넘긴다. */
 function startSwipe(ev,id){if(ev.button!==0||!ev.isPrimary)return;swipe={id:ev.pointerId,x:ev.clientX,y:ev.clientY,element:id};}
 function turn(delta){const count=P.slides(E.model()).length,next=E.selected()+delta;if(!E.ready()||next<0||next>=count)return false;E.selection.select(String(next));$('slides').querySelector(`[data-key="${next}"]`)?.scrollIntoView({block:'nearest',inline:'center'});return true;}
 window.addEventListener('pointerup',ev=>{const s=swipe;if(!s||s.id!==ev.pointerId)return;swipe=null;const dx=ev.clientX-s.x,dy=ev.clientY-s.y;
  if(Math.abs(dx)>48&&Math.abs(dx)>Math.abs(dy)*1.5){turn(dx<0?1:-1);return;}
  if(Math.hypot(dx,dy)<10&&s.element&&byId(s.element)){armed=s.element;lastTap={id:s.element,t:Date.now()};select(s.element);}});
 window.addEventListener('pointercancel',ev=>{if(swipe?.id===ev.pointerId)swipe=null;});

 /* 마우스·펜·누른 상자 끌기: 옮기기, 크기, 돌리기, 범위 고르기 */
 $('layoutOverlay').addEventListener('pointerdown',safe(ev=>{
  if(ev.button!==0||!E.ready())return;if(ev.target.closest('#layoutTextEditor,#layoutCropView'))return;
  closeMenu();const handle=ev.target.closest('.layout-handle,.layout-rot'),hit=ev.target.closest('.layer-box'),id=hit?.dataset.id,add=ev.shiftKey||ev.metaKey||ev.ctrlKey,p0=toModel(ev);
  if(T()?.active()&&!handle)T().stop();if(I()?.cropping())I().endCrop(true);
  if(ev.pointerType==='touch'&&!handle&&(!id||id!==armed)){startSwipe(ev,id||null);return;}
  ev.preventDefault();$('layoutStage').focus({preventScroll:true});
  if(handle&&sel&&!multi.length){const e=byId(sel);if(!e||locks.has(sel))return;const b=box(e);gesture={mode:handle.classList.contains('layout-rot')?'rotate':'resize',dir:handle.dataset.d,e0:b,image:isImage(e),p0,moved:false};if(gesture.mode==='rotate')gesture.ang0=Math.atan2(p0.y-(b.y+b.h/2),p0.x-(b.x+b.w/2));return;}
  if(id){if(add){const c=ids();setSel(c.includes(id)?c.filter(x=>x!==id):[...c,id],id);if(!ids().includes(id))return;}else if(!ids().includes(id))select(id);else sel=id;
   const move=ids().filter(x=>!locks.has(x));gesture={mode:move.length?'move':'tap',tap:id,add,list:move,e0s:Object.fromEntries(move.map(x=>[x,P.rect(byId(x))])),p0,moved:false};return;}
  gesture={mode:'marquee',p0,moved:false,base:add?[...ids()]:[],key:''};if(!add)select(null);}));
 window.addEventListener('pointermove',safe(ev=>{const g=gesture;if(!g)return;const p=toModel(ev),dx=p.x-g.p0.x,dy=p.y-g.p0.y,free=ev.metaKey||ev.ctrlKey;
  if(!g.moved){if(Math.hypot(dx,dy)*scale<3||g.mode==='tap')return;g.moved=true;if(g.mode!=='marquee'){E.beginEdit();lastEdit={k:'',t:0};}if(g.mode==='move'&&ev.altKey)duplicateForDrag(g);}
  if(g.mode==='marquee'){const x0=Math.min(g.p0.x,p.x),y0=Math.min(g.p0.y,p.y),x1=Math.max(g.p0.x,p.x),y1=Math.max(g.p0.y,p.y),mq=$('layoutMarquee');mq.hidden=false;place(mq,{x:x0,y:y0,w:x1-x0,h:y1-y0});
   const hit=list().filter(e=>{if(!editable(e))return false;const b=P.rect(e);return b.x<x1&&b.x+b.w>x0&&b.y<y1&&b.y+b.h>y0;}).map(idOf),all=[...new Set([...g.base,...hit])],k=all.join();if(k!==g.key){g.key=k;setSel(all);}return;}
  if(g.mode==='move'){let mx=dx,my=dy,lockX=false,lockY=false;if(ev.shiftKey){if(Math.abs(dx)>=Math.abs(dy)){my=0;lockY=true;}else{mx=0;lockX=true;}}
   const b=bounds(g.list.map(x=>g.e0s[x])),gs={};
   if(!free){const {xs,ys}=snapLines(g.list);if(!lockX){const s=nearest(xs,[b.x+mx,b.x+mx+b.w/2,b.x+mx+b.w]);if(s){mx+=s.d;gs.x=s.t;}}if(!lockY){const s=nearest(ys,[b.y+my,b.y+my+b.h/2,b.y+my+b.h]);if(s){my+=s.d;gs.y=s.t;}}}
   if(lockX)gs.x=b.x+b.w/2;if(lockY)gs.y=b.y+b.h/2;
   for(const x of g.list){const e=byId(x),r=g.e0s[x];if(e)P.setRect(e,{...r,x:Math.round(r.x+mx),y:Math.round(r.y+my)});}
   guides(gs,lockX||lockY);badge(g.list.length>1?`${Math.round(mx)>=0?'+':''}${Math.round(mx)}, ${Math.round(my)>=0?'+':''}${Math.round(my)}`:`X ${Math.round(b.x+mx)}  Y ${Math.round(b.y+my)}`,ev);overlay();queuePaint();return;}
  const e=byId(sel),e0=g.e0;if(!e)return;
  if(g.mode==='resize'){const [hx,hy]=DIRS[g.dir],a=e0.rot*Math.PI/180,c=Math.cos(a),s=Math.sin(a),k=ev.altKey?2:1,keep=(g.image?!ev.shiftKey:ev.shiftKey)&&hx&&hy;
   const lx=dx*c+dy*s,ly=-dx*s+dy*c;let w=e0.w+hx*lx*k,h=e0.h+hy*ly*k;if(keep&&e0.h){const r=e0.w/e0.h;if(Math.abs(w/e0.w)>Math.abs(h/e0.h))h=w/r;else w=h*r;}
   w=Math.max(10,hx?w:e0.w);h=Math.max(10,hy?h:e0.h);const ox=ev.altKey?0:hx*(w-e0.w)/2,oy=ev.altKey?0:hy*(h-e0.h)/2,cx=e0.x+e0.w/2+ox*c-oy*s,cy=e0.y+e0.h/2+ox*s+oy*c;
   const r={x:cx-w/2,y:cy-h/2,w,h},gs={};
   if(!free&&!keep&&!ev.altKey&&e0.rot===0){const {xs,ys}=snapLines([sel]);
    if(hx>0){const t=nearest(xs,[r.x+r.w]);if(t&&r.w+t.d>=10){r.w+=t.d;gs.x=t.t;}}if(hx<0){const t=nearest(xs,[r.x]);if(t&&r.w-t.d>=10){r.x+=t.d;r.w-=t.d;gs.x=t.t;}}
    if(hy>0){const t=nearest(ys,[r.y+r.h]);if(t&&r.h+t.d>=10){r.h+=t.d;gs.y=t.t;}}if(hy<0){const t=nearest(ys,[r.y]);if(t&&r.h-t.d>=10){r.y+=t.d;r.h-=t.d;gs.y=t.t;}}}
   P.setRect(e,{x:Math.round(r.x),y:Math.round(r.y),w:Math.round(r.w),h:Math.round(r.h)});guides(gs);badge(`${Math.round(r.w)} × ${Math.round(r.h)}`,ev);}
  else if(g.mode==='rotate'){const cx=e0.x+e0.w/2,cy=e0.y+e0.h/2;let r=e0.rot+(Math.atan2(p.y-cy,p.x-cx)-g.ang0)*180/Math.PI;r=((r+540)%360)-180;
   if(ev.shiftKey)r=Math.round(r/15)*15;else{const q=Math.round(r/90)*90;if(Math.abs(r-q)<3)r=q;}r=Math.round(r);if(r===-180)r=180;e.setAttribute('rotation',f6(r));badge(`${r}°`,ev);}
  overlay();queuePaint();}));
 function endGesture(ev){const g=gesture;if(!g)return;gesture=null;guides({});badge(null);const mq=$('layoutMarquee');if(mq)mq.hidden=true;if(g.mode==='marquee')return;
  if(g.moved){E.markDirty();E.refreshPreview();panel();return;}
  if((g.mode==='move'||g.mode==='tap')&&!g.add){if(multi.length){select(g.tap);lastTap={id:g.tap,t:Date.now()};return;}const now=Date.now();if(lastTap.id===sel&&now-lastTap.t<400){lastTap={id:null,t:0};open(byId(sel),ev);}else lastTap={id:sel,t:now};}}
 window.addEventListener('pointerup',endGesture);window.addEventListener('pointercancel',endGesture);
 function duplicateForDrag(g){const made=[];for(const x of g.list){const e=byId(x),copy=e.cloneNode(true);P.refreshIDs(copy);e.before(copy);const id=idOf(copy);g.e0s[id]=g.e0s[x];made.push(id);}g.list=made;setSel(made);}
 // 두 번 누르기와 Enter: 글상자는 그 자리에서 글 편집, 그림은 자르기
 function open(e,ev){if(!e||!editable(e))return;if(locks.has(idOf(e))){E.status('잠긴 요소예요. 레이어 목록에서 풀 수 있어요.');return;}if(isText(e))T()?.start(e,ev);else if(isImage(e))I()?.startCrop(e);}

 /* 여러 개 맞춤·간격 */
 function align(how){const all=multi.map(byId).filter(Boolean),es=all.filter(e=>!locks.has(idOf(e)));if(!es.length)return;const b=alignTo==='slide'?{x:0,y:0,w:W(),h:H()}:bounds(all.map(e=>P.rect(e)));
  edit('',()=>{for(const e of es){const r=P.rect(e);if(how==='l')r.x=b.x;if(how==='cx')r.x=Math.round(b.x+b.w/2-r.w/2);if(how==='r')r.x=b.x+b.w-r.w;if(how==='t')r.y=b.y;if(how==='cy')r.y=Math.round(b.y+b.h/2-r.h/2);if(how==='b')r.y=b.y+b.h-r.h;P.setRect(e,r);}});}
 function distribute(axis){const es=multi.map(byId).filter(e=>e&&!locks.has(idOf(e)));if(es.length<3){E.status('세 개 이상 골라야 해요.');return;}const p=axis==='h'?'x':'y',l=axis==='h'?'w':'h',rs=es.map(e=>({e,r:P.rect(e)})).sort((a,b)=>a.r[p]-b.r[p]);
  const first=rs[0].r,last=rs[rs.length-1].r,gap=(last[p]+last[l]-first[p]-rs.reduce((t,x)=>t+x.r[l],0))/(rs.length-1);let at=first[p];edit('',()=>{for(const {e,r} of rs){r[p]=Math.round(at);at+=r[l]+gap;P.setRect(e,r);}});}

 /* 요소 동작: 복제·삭제·순서·잠금 */
 function act(a){const chosen=ids().map(byId).filter(Boolean);if(!chosen.length)return;const free=chosen.filter(e=>!locks.has(idOf(e)));
  if(a==='lock'){const v=!chosen.every(e=>locks.has(idOf(e)));for(const e of chosen){if(v)locks.add(idOf(e));else locks.delete(idOf(e));}overlay();panel();layers();hint();return;}
  if(a==='del'){if(!free.length){E.status('잠긴 요소는 지울 수 없어요.');return;}if(T()?.active())T().stop();edit('',()=>free.forEach(e=>e.remove()));setSel([]);return;}
  if(a==='dup'){const made=[];edit('',()=>{for(const e of chosen.slice().reverse()){const copy=e.cloneNode(true);P.refreshIDs(copy);if(editable(copy)){const r=P.rect(copy);P.setRect(copy,{...r,x:r.x+40,y:r.y+40});}e.before(copy);made.push(idOf(copy));}});setSel(made);return;}
  const order=list(),picked=order.filter(e=>chosen.includes(e)),parent=order[0]?.parentNode;if(!parent)return;
  edit('',()=>{if(a==='front')for(const e of picked.slice().reverse())parent.prepend(e);
   else if(a==='back')for(const e of picked)parent.append(e);
   else if(a==='forward')for(const e of picked){const prev=e.previousElementSibling;if(prev&&!picked.includes(prev))prev.before(e);}
   else if(a==='backward')for(const e of picked.slice().reverse()){const next=e.nextElementSibling;if(next&&!picked.includes(next))next.after(e);}});
  layers();panel();}

 /* 새 글상자: 이 장(없으면 문서)의 글상자 모양을 빌린다. */
 function newText(text,at){const source=P.textElements(E.current())[0]||P.slides(E.model()).flatMap(P.textElements)[0];let copy;
  if(source){copy=source.cloneNode(true);P.refreshIDs(copy);copy.setAttribute('rotation',f6(0));P.setText(copy,text);}
  else{const style={font:PP6Fonts.choices()[0]?.name||'NanumGothicOTF',size:Math.round(72*H()/1080),color:'rgb(255,255,255)',align:'center',bold:false};copy=E.model().doc.importNode(new DOMParser().parseFromString(P.textElementXML({rect:{x:0,y:0,w:1,h:1},rtf:P.textRTF(text,style)}),'application/xml').documentElement,true);}
  copy.setAttribute('displayName','글상자 '+(P.textElements(E.current()).length+1));const w=Math.round(W()*.6),h=Math.round(H()*.2);P.setRect(copy,at||{x:Math.round((W()-w)/2),y:Math.round((H()-h)/2),w,h});
  P.ivar(E.current(),'array','displayElements').prepend(copy);return copy;}
 function addText(){if(!E.ready())return;let made;edit('',()=>{made=newText('새 글');});select(made);T()?.start(made,null,true);}

 /* 복사·잘라내기·붙여넣기: 우리 요소는 PP6 XML로, 바깥 글은 새 글상자로, 그림 파일은 새 그림으로 */
 const MIME='application/x-yebaeon-pp6';
 const inStage=()=>E.ready()&&E.view()==='editor'&&!!document.activeElement?.closest?.('#layoutStage')&&!T()?.active();
 const inField=t=>!!t?.closest?.('input,textarea,select,[contenteditable="true"]');
 function copySelection(cut){const chosen=list().filter(e=>ids().includes(idOf(e)));if(!chosen.length)return false;const s=new XMLSerializer();
  clip={xml:chosen.map(e=>s.serializeToString(e)),text:chosen.filter(isText).map(e=>runsOf(e).text).join('\n')||' '};pasteCount=0;
  if(cut){const free=chosen.filter(e=>!locks.has(idOf(e)));if(free.length){edit('',()=>free.forEach(e=>e.remove()));setSel([]);}}
  E.status(cut?`${chosen.length}개를 잘라 냈어요.`:`${chosen.length}개를 복사했어요.`);return true;}
 function pasteXML(xml){pasteCount++;const made=[],parent=P.ivar(E.current(),'array','displayElements');if(!parent)return;
  edit('',()=>{for(const text of xml.slice().reverse()){const doc=new DOMParser().parseFromString(text,'application/xml'),node=doc.documentElement;if(doc.querySelector('parsererror')||!['RVTextElement','RVImageElement','RVVideoElement'].includes(node?.tagName))continue;
   const copy=E.model().doc.importNode(node,true);P.refreshIDs(copy);if(editable(copy)){const r=P.rect(copy);P.setRect(copy,{...r,x:r.x+40*pasteCount,y:r.y+40*pasteCount});}parent.prepend(copy);made.push(idOf(copy));}});setSel(made);}
 function pasteText(text){let made;edit('',()=>{made=newText(text.trim().replace(/\r\n?/g,'\n'));});select(made);}
 for(const type of ['copy','cut'])document.addEventListener(type,ev=>{if(!inStage()||inField(ev.target)||!ids().length)return;clipFired=true;ev.preventDefault();copySelection(type==='cut');try{ev.clipboardData.setData('text/plain',clip.text);ev.clipboardData.setData(MIME,JSON.stringify(clip.xml));}catch{}});
 document.addEventListener('paste',ev=>{if(!inStage()||inField(ev.target))return;clipFired=true;ev.preventDefault();const data=ev.clipboardData,file=[...(data?.files||[])].find(f=>/^image\//.test(f.type));
  if(file){I()?.addFile(file);return;}let ours='';try{ours=data.getData(MIME);}catch{}if(ours){try{pasteXML(JSON.parse(ours));return;}catch{}}
  const text=data?.getData('text/plain')||'';if(clip&&text===clip.text){pasteXML(clip.xml);return;}if(text.trim()){pasteText(text);return;}if(clip)pasteXML(clip.xml);});
 // 복사 이벤트가 오지 않는 브라우저에서는 단축키로 직접 처리한다.
 function clipKey(k){clipFired=false;setTimeout(()=>{if(clipFired)return;if(k==='v'){if(clip)pasteXML(clip.xml);}else copySelection(k==='x');},60);}

 /* 자판 */
 $('layoutStage').addEventListener('keydown',safe(ev=>{
  if(ev.isComposing||ev.keyCode===229||T()?.active()||inField(ev.target))return;
  const mod=ev.ctrlKey||ev.metaKey,k=/^Key[A-Z]$/.test(ev.code||'')?ev.code.slice(3).toLowerCase():'',stop=()=>{ev.preventDefault();ev.stopPropagation();};
  if(I()?.cropping()){if(ev.key==='Escape'){stop();I().endCrop(false);}else if(ev.key==='Enter'){stop();I().endCrop(true);}return;}
  if(mod&&!ev.altKey&&k==='a'){stop();setSel(list().filter(editable).map(idOf));return;}
  if(mod&&!ev.altKey&&!ev.shiftKey&&['c','x','v'].includes(k)){clipKey(k);return;}
  if(ev.key==='PageDown'||ev.key==='PageUp'){stop();turn(ev.key==='PageDown'?1:-1);return;}
  const chosen=ids();if(!chosen.length)return;const e=byId(sel);
  if(ev.key==='Delete'||ev.key==='Backspace'){stop();act('del');}
  else if(mod&&k==='d'){stop();act('dup');}
  else if(mod&&['b','i','u'].includes(k)&&!multi.length&&isText(e)){stop();toggleStyle(e,{b:'bold',i:'italic',u:'underline'}[k]);}
  else if(ev.key==='Enter'&&!multi.length){stop();open(e);}
  else if(ev.key==='Escape'){stop();setSel([]);}
  else if(ev.key.startsWith('Arrow')){stop();const step=ev.shiftKey?10:1,d={ArrowLeft:[-1,0],ArrowRight:[1,0],ArrowUp:[0,-1],ArrowDown:[0,1]}[ev.key],move=chosen.map(byId).filter(x=>x&&editable(x)&&!locks.has(idOf(x)));if(!move.length)return;
   edit('nudge',()=>{for(const x of move){const r=P.rect(x);P.setRect(x,{...r,x:r.x+d[0]*step,y:r.y+d[1]*step});}});panel();}}));

 /* 오른쪽 메뉴 */
 const scrim=document.createElement('div');scrim.className='layout-scrim';scrim.hidden=true;const menu=document.createElement('div');menu.className='layout-menu';menu.setAttribute('role','menu');menu.hidden=true;document.body.append(scrim,menu);
 function closeMenu(){if(!menuOpen)return;menuOpen=false;menu.hidden=true;scrim.hidden=true;}
 scrim.addEventListener('pointerdown',ev=>{ev.preventDefault();closeMenu();});scrim.addEventListener('contextmenu',ev=>{ev.preventDefault();closeMenu();});
 $('layoutOverlay').addEventListener('contextmenu',ev=>{const hit=ev.target.closest('.layer-box');if(!hit||ev.target.closest('#layoutTextEditor'))return;ev.preventDefault();const id=hit.dataset.id;
  if(!ids().includes(id))select(id);const many=multi.length>1,locked=ids().every(x=>locks.has(x)),e=byId(sel);
  menu.innerHTML=(many?'':`<button type="button" data-m="open">${isImage(e)?'자르기':isText(e)?'글 편집':'열기'}</button><hr>`)+'<button type="button" data-m="front">맨 앞으로</button><button type="button" data-m="forward">앞으로</button><button type="button" data-m="backward">뒤로</button><button type="button" data-m="back">맨 뒤로</button><hr>'+`<button type="button" data-m="dup">복제</button><button type="button" data-m="lock">${locked?'잠금 풀기':'잠그기'}</button><button type="button" data-m="del" class="danger">삭제</button>`;
  menu.hidden=false;scrim.hidden=false;menuOpen=true;menu.style.left=Math.min(ev.clientX,innerWidth-menu.offsetWidth-8)+'px';menu.style.top=Math.min(ev.clientY,innerHeight-menu.offsetHeight-8)+'px';});
 menu.addEventListener('click',safe(ev=>{const b=ev.target.closest('[data-m]');if(!b)return;closeMenu();$('layoutStage').focus({preventScroll:true});if(b.dataset.m==='open')open(byId(sel));else act(b.dataset.m);}));

 /* 오른쪽 칸(PP6처럼 도구는 오른쪽): 탭으로 나눈 서식, 여러 개 맞춤, 레이어 */
 const row=(cap,inner)=>`<div class="lp-row">${cap?`<span class="lp-cap">${cap}</span>`:''}${inner}</div>`;
 const num=(id,v,step,min,max,label)=>`<input type="number" data-f="${id}" value="${Math.round(Number(v)*100)/100}" step="${step}"${min!=null?` min="${min}"`:''}${max!=null?` max="${max}"`:''} aria-label="${label||id}">`;
 const pick=(k,items,cur)=>`<span class="lp-join">${items.map(([v,l])=>`<button type="button" data-${k}="${v}" class="${String(cur)===String(v)?'on':''}">${l}</button>`).join('')}</span>`;
 const swatches=(items,cur,k)=>items.map(c=>`<button type="button" class="lp-sw${cur&&toHex(cur)===toHex(c)?' on':''}" data-${k}="${c}" style="background:${c}" title="${c}" aria-label="색 ${c}"></button>`).join('');
 const val=v=>`<span class="lp-val">${v}</span>`;
 function boxRows(e){const s=strokeOf(e),fill=P.attr(e,'drawingFill')==='true'?cssOf(P.attr(e,'fillColor')):null,o=Math.round(Number(P.attr(e,'opacity','1'))*100);
  return (isText(e)?row('바탕색',`<button type="button" class="lp-sw none${fill?'':' on'}" data-fill="" title="없음" aria-label="바탕 없음"></button>${[...FILLS,...palette(4)].map(c=>{const f=cssOf(floats(c)),on=fill&&fill.hex===f.hex&&Math.abs(fill.alpha-f.alpha)<.02;return `<button type="button" class="lp-sw${on?' on':''}" data-fill="${c}" style="background:${c}" title="${c}" aria-label="바탕 ${c}"></button>`;}).join('')}<input type="color" class="lp-pick" data-f="fillColor" value="${fill?.hex||'#000000'}" title="다른 바탕색">`):'')
  +row('테두리',`${num('strokeWidth',s.on?s.width:0,1,0,100,'테두리 두께')}<input type="color" class="lp-pick" data-f="strokeColor" value="${s.color}" title="테두리 색">`)
  +row('모서리',num('radius',Number(P.attr(e,'bezelRadius','0')),2,0,2000,'모서리 둥글기'))
  +row('투명도',`<input type="range" data-f="opacity" min="0" max="100" value="${o}" aria-label="투명도">${val(o+'%')}`);}
 function fxRows(e){const d=shadowOf(e),off=d.on?'':' disabled',s=isText(e)?textStyle(e):null;
  return (s?row('외곽선',`${num('outline',Math.abs(s.strokeWidth||0),1,0,100,'글자 외곽선')}<span class="lp-cap">%</span><input type="color" class="lp-pick" data-f="outlineColor" value="${toHex(s.strokeColor||'#000000')}" title="외곽선 색">`):'')
  +row('그림자',`${pick('shadow',[['1','켜기'],['0','끄기']],d.on?'1':'0')}<input type="color" class="lp-pick" data-f="shadowColor" value="${d.color}" title="그림자 색"${off}>`)
  +row('진하기',`<input type="range" data-f="shadowAlpha" min="0" max="100" value="${d.alpha}" aria-label="그림자 진하기"${off}>${val(d.alpha+'%')}`)
  +row('흐림',`<input type="range" data-f="shadowBlur" min="0" max="60" value="${d.blur}" aria-label="그림자 흐림"${off}>${val(d.blur)}`)
  +row('거리',`<input type="range" data-f="shadowDist" min="0" max="60" value="${d.dist}" aria-label="그림자 거리"${off}>${val(d.dist)}`)
  +row('각도',`<span class="lp-dial${d.on?'':' off'}" data-dial title="끌어서 각도 바꾸기"><i style="transform:rotate(${-d.angle}deg)"></i></span>${num('shadowAngle',d.angle,15,0,359,'그림자 각도')}<span class="lp-cap">°</span>`);}
 function panel(){const root=$('layerProperties');if(!root||!E.ready()||E.view()!=='editor')return;$('inspector').classList.toggle('layout-has-layer',ids().length>0);let h='';const e=byId(sel);
  if(multi.length){const n=multi.length,lk=multi.every(x=>locks.has(x));
   h=`<h3 class="lp-title">${n}개 고름</h3>`+row('기준',pick('alto',[['sel','고른 범위'],['slide','슬라이드']],alignTo))
   +row('가로',`<span class="lp-join"><button type="button" data-al="l">왼쪽</button><button type="button" data-al="cx">가운데</button><button type="button" data-al="r">오른쪽</button></span>`)
   +row('세로',`<span class="lp-join"><button type="button" data-al="t">위</button><button type="button" data-al="cy">가운데</button><button type="button" data-al="b">아래</button></span>`)
   +row('간격',`<button type="button" data-dist="h"${n<3?' disabled':''}>가로 같게</button><button type="button" data-dist="v"${n<3?' disabled':''}>세로 같게</button>`)
   +row('',`<button type="button" data-act="dup">복제</button><button type="button" data-act="lock" class="${lk?'on':''}">${lk?'잠김':'잠그기'}</button><button type="button" data-act="del">삭제</button>`);}
  else if(!e)h=`<h3 class="lp-title">슬라이드 <span class="lp-cap">${E.selected()+1}번 장</span></h3><p class="lp-note">요소를 누르면 여기서 서식을 고쳐요.</p>`;
  else{const image=isImage(e),text=isText(e),tabs=image?[['pic','그림'],['box','테두리'],['fx','효과'],['place','배치']]:text?[['text','글자'],['box','바탕'],['fx','효과'],['place','배치']]:[['box','테두리'],['place','배치']];
   if(!tabs.some(t=>t[0]===tab))tab=tabs[0][0];const status=T()?.active()?' · 글 편집 중':I()?.cropping()?' · 자르는 중':locks.has(sel)?' · 잠김':'';
   h=`<h3 class="lp-title">${esc(name(e))} <span class="lp-cap">${image?'그림':text?'글상자':'영상'}${status}</span></h3><div class="lp-tabs" role="tablist">${tabs.map(([k,l])=>`<button type="button" role="tab" data-tab="${k}" class="${tab===k?'on':''}">${l}</button>`).join('')}</div>`;
   if(tab==='text'){const s=textStyle(e),fonts=[...new Set([s.font,...PP6Fonts.choices().map(f=>f.name)])],p=runsOf(e),has=k=>editingThis(e)?!!s[k]:(p.runs.length?p.runs.every(r=>!!r.style[k]):!!s[k]);
    h+=row('글꼴',`<select data-f="font" aria-label="글꼴">${fonts.map(f=>`<option${f===s.font?' selected':''}>${esc(f)}</option>`).join('')}</select>`)
    +row('크기',`<span class="lp-join"><button type="button" data-act="sz-" title="작게">−</button><button type="button" data-act="sz+" title="크게">+</button></span>${num('size',s.size,1,1,1000,'글자 크기')}`)
    +row('모양',`<span class="lp-join">${[['bold','B','굵게 ⌘B'],['italic','I','기울임 ⌘I'],['underline','U','밑줄 ⌘U'],['strike','S','취소선']].map(([k,l,t])=>`<button type="button" data-tog="${k}" class="lp-${k}${has(k)?' on':''}" title="${t}" aria-label="${t.split(' ')[0]}">${l}</button>`).join('')}</span><button type="button" data-caps class="${P.attr(e,'useAllCaps')==='true'?'on':''}" title="모두 대문자">Aa</button>`)
    +row('색',`${swatches(palette(5),s.color,'color')}<input type="color" class="lp-pick" data-f="color" value="${toHex(s.color)}" title="다른 색">`)
    +row('정렬',pick('align',[['left','왼쪽'],['center','가운데'],['right','오른쪽'],['justify','양쪽']],s.align))
    +row('세로',pick('valign',[['1','위'],['0','가운데'],['2','아래']],P.attr(e,'verticalAlignment','0')))
    +row('줄간격',`${num('leading',s.leading||0,1,-1000,1000,'줄간격')}<span class="lp-cap">자간</span>${num('tracking',s.tracking||0,1,-1000,1000,'자간')}`)
    +row('',`<button type="button" data-act="applyAll" title="다른 장의 같은 이름 상자에 이 서식을 넣기">모든 장에 적용</button>`);}
   else if(tab==='pic'){const orig=I()?.hasOriginal(e);
    h+=row('자르기',I()?.cropping()?`<button type="button" class="on" data-act="cropApply">자르기 끝</button><button type="button" data-act="cropCancel">취소</button>`:`<button type="button" data-act="crop"${rot(e)?' disabled title="돌린 그림은 0°로 돌린 뒤 자를 수 있어요"':''}>자르기</button>${orig?'<button type="button" data-act="cropRestore">원래 그림</button>':''}`)
    +row('맞춤',pick('scale',[['0','맞추기'],['1','채우기'],['3','늘이기']],P.attr(e,'scaleBehavior','0')))
    +row('뒤집기',`<button type="button" data-flip="flippedHorizontally" class="${P.attr(e,'flippedHorizontally')==='true'?'on':''}">좌우</button><button type="button" data-flip="flippedVertically" class="${P.attr(e,'flippedVertically')==='true'?'on':''}">상하</button>`)
    +row('',`<button type="button" data-act="replace">그림 바꾸기</button>`);}
   else if(tab==='box')h+=boxRows(e);else if(tab==='fx')h+=fxRows(e);
   else{const b=box(e);h+=row('위치',`<span class="lp-cap">X</span>${num('x',b.x,1,null,null,'X')}<span class="lp-cap">Y</span>${num('y',b.y,1,null,null,'Y')}`)+row('크기',`<span class="lp-cap">W</span>${num('w',b.w,1,1,null,'너비')}<span class="lp-cap">H</span>${num('h',b.h,1,1,null,'높이')}`)
    +row('회전',`${num('rotation',b.rot,1,-180,180,'회전')}<button type="button" data-act="rot0">0°</button>`)+row('맞춤',`<button type="button" data-act="cx">가로 가운데</button><button type="button" data-act="cy">세로 가운데</button>`);}}
  root.innerHTML=h;if(e&&locks.has(sel)&&!multi.length)root.querySelectorAll('input,select,button:not([data-tab])').forEach(x=>{x.disabled=true;});}
 function applyAll(e){const nameValue=P.attr(e,'displayName');if(!nameValue){E.status('이름이 있는 상자만 다른 장에 같은 서식을 넣을 수 있어요.');return;}
  const keys=['verticalAlignment','useAllCaps','drawingFill','fillColor','drawingStroke','bezelRadius','opacity','drawingShadow'],style=textStyle(e),here=E.current();let count=0;
  edit('',()=>{for(const s of P.slides(E.model())){if(s===here)continue;for(const o of Array.from(P.ivar(s,'array','displayElements')?.children||[])){if(o.tagName!==e.tagName||P.attr(o,'displayName')!==nameValue)continue;
   for(const k of keys)if(e.hasAttribute(k))o.setAttribute(k,e.getAttribute(k));for(const [tag,iv] of [['shadow','shadow'],['dictionary','stroke']]){const src=P.ivar(e,tag,iv),old=P.ivar(o,tag,iv);if(src){const c=src.cloneNode(true);if(old)old.replaceWith(c);else P.ivar(o,'RVRect3D','position')?.after(c);}}
   if(isText(o)){const {font,size,color,bold,italic,underline,strike,align,leading,tracking,strokeWidth,strokeColor}=style;P.formatRange(o,0,Infinity,{font,size,color,bold,italic,underline,strike:!!strike,align,leading,tracking,strokeWidth,strokeColor});}count++;}}});
  E.status(count?`다른 장의 '${nameValue}' 상자 ${count}개에 같은 서식을 넣었어요.`:`다른 장에 '${nameValue}' 상자가 없어요.`);}
 const props=$('layerProperties');
 props.addEventListener('mousedown',ev=>{if(ev.target.closest('button'))ev.preventDefault();});
 props.addEventListener('click',ev=>{const b=ev.target.closest('button[data-color],button[data-fill]');if(b&&!b.disabled)useColor(b.dataset.color||b.dataset.fill);},true);
 props.addEventListener('change',ev=>{if(ev.target.type==='color')useColor(ev.target.value);},true);
 props.addEventListener('click',safe(ev=>{const b=ev.target.closest('button');if(!b||b.disabled)return;const d=b.dataset,e=byId(sel);
  if(d.tab){tab=d.tab;panel();return;}if(d.alto){alignTo=d.alto;panel();return;}if(d.al){align(d.al);return;}if(d.dist){distribute(d.dist);return;}
  if(d.act&&['dup','del','lock'].includes(d.act)&&multi.length){act(d.act);return;}
  if(!e||locks.has(sel)&&d.act!=='lock')return;
  if(d.tog){toggleStyle(e,d.tog);return;}if(d.color){textPatch(e,{color:d.color},false,'color');return;}
  if(d.align){textPatch(e,{align:d.align},true);return;}
  if(d.valign!=null){edit('',()=>e.setAttribute('verticalAlignment',d.valign));panel();return;}
  if('caps' in d){edit('',()=>e.setAttribute('useAllCaps',String(P.attr(e,'useAllCaps')!=='true')));panel();return;}
  if(d.fill!=null){edit('fill',()=>{if(!d.fill)e.setAttribute('drawingFill','false');else{e.setAttribute('drawingFill','true');e.setAttribute('fillColor',floats(d.fill));}});panel();return;}
  if(d.shadow){const s=shadowOf(e);edit('',()=>setShadow(e,{...s,on:d.shadow==='1'}));panel();return;}
  if(d.scale){edit('',()=>e.setAttribute('scaleBehavior',d.scale));panel();return;}
  if(d.flip){edit('',()=>e.setAttribute(d.flip,String(P.attr(e,d.flip)!=='true')));panel();return;}
  const a=d.act,r=P.rect(e);
  if(a==='sz-'||a==='sz+'){if(editingThis(e))T().sizeStep(a==='sz+'?4:-4);else{const s=textStyle(e);textPatch(e,{size:Math.max(1,Math.round(s.size+(a==='sz+'?4:-4)))},false,'size');}return;}
  if(a==='applyAll')applyAll(e);else if(a==='crop')I()?.startCrop(e);else if(a==='cropApply')I()?.endCrop(true);else if(a==='cropCancel')I()?.endCrop(false);else if(a==='cropRestore')I()?.restore(e);else if(a==='replace')I()?.replace(e);
  else if(a==='rot0'){edit('',()=>e.setAttribute('rotation',f6(0)));panel();}else if(a==='cx'){edit('',()=>P.setRect(e,{...r,x:Math.round((W()-r.w)/2)}));panel();}else if(a==='cy'){edit('',()=>P.setRect(e,{...r,y:Math.round((H()-r.h)/2)}));panel();}
  else if(a)act(a);}));
 props.addEventListener('change',safe(ev=>{const t=ev.target,f=t.dataset.f,e=byId(sel);if(!f||!e||locks.has(sel)||t.type==='range')return;const v=t.value,n=Number(v);
  if(f==='font'){textPatch(e,{font:v});return;}if(f==='size'){if(n>=1&&n<=1000)textPatch(e,{size:n});return;}if(f==='color'){textPatch(e,{color:v},false,'color');return;}
  if(f==='leading'){if(Number.isFinite(n))textPatch(e,{leading:n},true);return;}if(f==='tracking'){if(Number.isFinite(n))textPatch(e,{tracking:n});return;}
  if(f==='outline'){if(n>=0&&n<=100)textPatch(e,{strokeWidth:-n});return;}if(f==='outlineColor'){textPatch(e,{strokeColor:v},false,'outline');return;}
  if(f==='fillColor'){edit('fill',()=>{e.setAttribute('drawingFill','true');e.setAttribute('fillColor',floats(v));});panel();return;}
  if(f==='strokeWidth'){if(n>=0)edit('stroke',()=>setStroke(e,{on:n>0,width:n}));return;}if(f==='strokeColor'){edit('stroke',()=>setStroke(e,{color:v,on:true,width:strokeOf(e).width||4}));panel();return;}
  if(f==='radius'){if(n>=0)edit('radius',()=>e.setAttribute('bezelRadius',f6(n)));return;}
  if(f==='shadowColor'){edit('shadow',()=>setShadow(e,{...shadowOf(e),color:v}));return;}if(f==='shadowAngle'){if(Number.isFinite(n))edit('shadow',()=>setShadow(e,{...shadowOf(e),angle:((Math.round(n)%360)+360)%360}));panel();return;}
  if(['x','y','w','h'].includes(f)){if(!Number.isFinite(n)||(f==='w'||f==='h')&&n<=0)throw Error('올바른 위치·크기를 입력하세요.');edit('',()=>P.setRect(e,{...P.rect(e),[f]:n}));return;}
  if(f==='rotation'){if(Number.isFinite(n))edit('',()=>e.setAttribute('rotation',f6(Math.max(-360,Math.min(360,n)))));}}));
 props.addEventListener('input',safe(ev=>{const t=ev.target,f=t.dataset.f,e=byId(sel);if(!f||!e||t.type!=='range'||locks.has(sel))return;const n=Number(t.value),label=t.nextElementSibling;
  if(f==='opacity'){edit('opacity',()=>e.setAttribute('opacity',f6(n/100)));label.textContent=n+'%';}
  else if(f==='shadowAlpha'){edit('shadow',()=>setShadow(e,{...shadowOf(e),alpha:n}));label.textContent=n+'%';}
  else if(f==='shadowBlur'){edit('shadow',()=>setShadow(e,{...shadowOf(e),blur:n}));label.textContent=n;}
  else if(f==='shadowDist'){edit('shadow',()=>setShadow(e,{...shadowOf(e),dist:n}));label.textContent=n;}}));
 props.addEventListener('pointerdown',ev=>{const dial=ev.target.closest('[data-dial]'),e=byId(sel);if(!dial||dial.classList.contains('off')||!e||locks.has(sel))return;ev.preventDefault();dial.setPointerCapture?.(ev.pointerId);const r=dial.getBoundingClientRect(),cx=r.left+r.width/2,cy=r.top+r.height/2;
  const move=p=>{let a=Math.round(Math.atan2(cy-p.clientY,p.clientX-cx)*180/Math.PI);if(p.shiftKey)a=Math.round(a/15)*15;a=(a+360)%360;edit('shadow',()=>setShadow(e,{...shadowOf(e),angle:a}));dial.firstElementChild.style.transform=`rotate(${-a}deg)`;const field=props.querySelector('[data-f="shadowAngle"]');if(field)field.value=a;};
  move(ev);const up=()=>{dial.removeEventListener('pointermove',move);dial.removeEventListener('pointerup',up);};dial.addEventListener('pointermove',move);dial.addEventListener('pointerup',up);});

 /* 레이어 목록: 위가 앞. 끌어서 순서, 두 번 눌러 이름, 잠금 */
 function layers(){const root=$('layerList');if(!root||!E.ready()||E.view()!=='editor')return;
  root.innerHTML=`<h3>레이어 <span class="lp-cap">위가 앞</span></h3><ol class="layer-list">${list().map(e=>{const id=idOf(e);return `<li class="${ids().includes(id)?'on':''}${locks.has(id)?' locked':''}" data-id="${esc(id)}" draggable="true"><span class="layer-kind">${isText(e)?'글':isImage(e)?'그림':'영상'}</span><span class="layer-name">${esc(name(e))}</span><button type="button" data-lock title="${locks.has(id)?'잠금 풀기':'잠그기'}">${locks.has(id)?'잠김':'잠금'}</button></li>`;}).join('')}</ol>`;}
 const layerRoot=$('layerList');let dragId=null;
 layerRoot.addEventListener('click',safe(ev=>{const li=ev.target.closest('li[data-id]');if(!li||ev.target.closest('input'))return;const id=li.dataset.id;
  if(ev.target.closest('[data-lock]')){if(locks.has(id))locks.delete(id);else locks.add(id);overlay();layers();panel();hint();return;}
  if(ev.shiftKey||ev.metaKey||ev.ctrlKey){const c=ids();setSel(c.includes(id)?c.filter(x=>x!==id):[...c,id],id);return;}
  if(ev.detail>=2&&ev.target.closest('.layer-name')){rename(li,id);return;}select(id);$('layoutStage').focus({preventScroll:true});}));
 function rename(li,id){const e=byId(id),label=li.querySelector('.layer-name');if(!e||!label)return;const input=document.createElement('input');input.value=name(e);input.setAttribute('aria-label','레이어 이름');label.replaceWith(input);input.focus();input.select();let done=false;
  const finish=ok=>{if(done)return;done=true;const v=input.value.trim();if(ok&&v&&v!==name(e))edit('',()=>e.setAttribute('displayName',v));layers();panel();};
  input.addEventListener('keydown',k=>{k.stopPropagation();if(k.key==='Enter')finish(true);if(k.key==='Escape')finish(false);});input.addEventListener('blur',()=>finish(true));}
 layerRoot.addEventListener('dragstart',ev=>{const li=ev.target.closest('li[data-id]');if(!li)return;dragId=li.dataset.id;ev.dataTransfer.effectAllowed='move';ev.dataTransfer.setData('text/plain','레이어');li.classList.add('dragging');});
 layerRoot.addEventListener('dragover',ev=>{const li=ev.target.closest('li[data-id]');if(!li||!dragId)return;ev.preventDefault();const r=li.getBoundingClientRect(),up=ev.clientY<r.top+r.height/2;layerRoot.querySelectorAll('li').forEach(x=>x.classList.remove('drop-before','drop-after'));if(li.dataset.id!==dragId)li.classList.add(up?'drop-before':'drop-after');});
 layerRoot.addEventListener('dragend',()=>{dragId=null;layerRoot.querySelectorAll('li').forEach(x=>x.classList.remove('drop-before','drop-after','dragging'));});
 layerRoot.addEventListener('drop',safe(ev=>{const li=ev.target.closest('li[data-id]');if(!li||!dragId)return;ev.preventDefault();const before=li.classList.contains('drop-before'),target=byId(li.dataset.id),moving=byId(dragId);dragId=null;
  if(!target||!moving||target===moving){layers();return;}edit('',()=>{if(before)target.before(moving);else target.after(moving);});select(moving);}));

 function hint(){const el=$('layoutHint');if(!el)return;const e=byId(sel);
  el.textContent=I()?.cropping()?'손잡이로 자를 범위 · 그림 안을 끌어 보일 부분 옮기기 · Enter 확정 · Esc 취소'
  :T()?.active()?'글자를 끌어 고른 뒤 서식 · ⌘B·I·U · Esc나 바깥을 누르면 끝'
  :multi.length?`${multi.length}개 고름 · 함께 끌어 옮기기 · 오른쪽에서 맞춤과 간격`
  :e?(locks.has(sel)?'잠긴 요소 · 레이어 목록에서 풀기':'끌 때 Shift 직선 · ⌥ 복제 · ⌘ 스냅 끔 · '+(isImage(e)?'모서리로 크기(Shift 자유) · 두 번 눌러 자르기':'모서리로 크기(Shift 비율) · 두 번 눌러 글 편집'))
  :'빈 곳을 끌어 여러 개 고르기 · ⌘A 모두 고르기';}

 const pager=document.createElement('div');pager.className='layout-pager';pager.innerHTML='<button id="layoutPrevious" type="button" aria-label="앞 장">‹</button><span id="layoutPage" role="status"></span><button id="layoutNext" type="button" aria-label="다음 장">›</button>';$('layoutStage').after(pager);
 $('layoutPrevious').onclick=()=>turn(-1);$('layoutNext').onclick=()=>turn(1);
 function render(){const shown=E.ready()&&E.view()==='editor';$('layoutStagePane').hidden=!shown;$('editorBody').classList.toggle('layout-mode',shown);
  if(!shown){T()?.stop(true);I()?.endCrop(false);gesture=null;closeMenu();return;}
  if(slideIndex!==E.selected()||key!==E.state().key){slideIndex=E.selected();key=E.state().key;armed=null;gesture=null;T()?.stop(true);I()?.endCrop(false);const first=list().find(isText)||list().find(editable);sel=first?idOf(first):null;multi=[];}
  else{if(T()?.active()&&!list().includes(T().element()))T().stop(true);if(I()?.cropping()&&!list().includes(I().element()))I().endCrop(false);multi=multi.filter(id=>byId(id));if(multi.length<2)multi=[];if(!byId(sel)){const first=list().find(isText)||list().find(editable);sel=first?idOf(first):null;}}
  const count=P.slides(E.model()).length;$('layoutPage').textContent=(E.selected()+1)+' / '+count;$('layoutPrevious').disabled=E.selected()<=0;$('layoutNext').disabled=E.selected()>=count-1;
  layers();panel();hint();paint();}
 $('layerAdd').onclick=safe(addText);
 for(const event of ['yebaeonrender','yebaeonselection'])window.addEventListener(event,render);window.addEventListener('pp6fontschange',()=>paint());
 const stageResize=typeof ResizeObserver==='function'?new ResizeObserver(()=>{if(E.view()==='editor'){overlay();queuePaint();}}):null;stageResize?.observe($('layoutStage'));
 window.YebaeonLayout={paint,turn,focus:()=>{$('layoutStage').focus({preventScroll:true});},render,select,active:()=>byId(sel),selected:()=>ids().map(byId).filter(Boolean),
  edit,overlay,panel,hint,layers,hide:id=>{hideId=id;paint();},idOf,byId,space,scale:()=>scale,toModel,place,floats,toHex,newText,locked:e=>locks.has(idOf(e)),palette,useColor};
})();
