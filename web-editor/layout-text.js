/* 배치 편집의 글 편집: 글상자 자리에 편집 칸을 띄워 글자를 고치고, 고른 글자에만 글꼴·크기·모양·색을 바꾼다.
   편집 칸의 문단·글자 조각은 RTF 조각(run)과 하나씩 맞물린다. 고칠 때마다 PP6.setRuns로 문서에 바로 쓴다.
   편집 중 실행취소는 이 칸 안에서 먼저 되돌리고, 더 되돌릴 것이 없으면 편집을 끝내고 문서 실행취소로 넘긴다. */
(function(){'use strict';
 const E=YebaeonEditor,P=PP6,L=()=>window.YebaeonLayout,$=id=>document.getElementById(id);
 let element=null,id=null,root=null,body=null,styles=[],keys=[],base=null,saved=[0,0],began=false,undo=[],redo=[],lastPush=0,selQueued=0;
 const parsed=()=>P.parseRTF(P.textNode(element)?.textContent||'');
 function styleIndex(s){const k=JSON.stringify(s);let i=keys.indexOf(k);if(i<0){keys.push(k);styles.push(s);i=styles.length-1;}return i;}
 function spanCSS(s){const sw=Math.abs(s.strokeWidth||0)*s.size/100,deco=[s.underline&&'underline',s.strike&&'line-through'].filter(Boolean).join(' ')||'none';
  return `font:${PP6Fonts.css(s)};color:${s.strokeWidth>0?'transparent':s.color};text-decoration:${deco};letter-spacing:${s.tracking||0}px;${sw?`-webkit-text-stroke:${sw}px ${s.strokeColor||'#000'};`:''}`;}
 function lineHeight(s){const m=PP6Fonts.metrics?.(s);return m?`${m.ascent+m.descent+Math.max(0,s.leading||0)}px`:'normal';}

 /* 글 → 편집 칸 */
 function build(){const p=parsed(),paras=[];let cur={pieces:[],style:null};
  for(const run of p.runs){run.text.split('\n').forEach((part,j)=>{if(j>0){cur.style=cur.style||run.style;paras.push(cur);cur={pieces:[],style:null};}if(part)cur.pieces.push({text:part,style:run.style});});}
  paras.push(cur);body.replaceChildren();
  for(const para of paras){const lead=para.pieces[0]?.style||para.style||p.emptyStyle,div=document.createElement('div');div.dataset.s=String(styleIndex(lead));
   div.style.cssText=`text-align:${lead.align==='justify'?'justify':lead.align||'left'};line-height:${lineHeight(lead)};`;
   if(!para.pieces.length){div.style.font=PP6Fonts.css(lead);div.append(document.createElement('br'));}
   for(const piece of para.pieces){const span=document.createElement('span');span.dataset.s=String(styleIndex(piece.style));span.style.cssText=spanCSS(piece.style);span.textContent=piece.text;div.append(span);}
   body.append(div);}}

 /* 편집 칸 → 글. 문단 경계와 줄바꿈 태그를 \n으로 읽고, 글자는 가장 가까운 data-s 조각 서식을 따른다. */
 function linear(container){const out=[];let prev=null,started=false;
  const styleOf=node=>{const h=node.nodeType===1?node:node.parentElement,s=h?.closest?.('[data-s]');return s&&styles[+s.dataset.s]||prev||base;};
  const block=n=>n.nodeType===1&&/^(DIV|P|LI)$/.test(n.tagName);
  const push=(text,style)=>{out.push({text,style});prev=style;started=true;};
  function walk(node){for(const child of Array.from(node.childNodes)){
   if(child.nodeType===3){if(child.data)push(child.data.replace(/​/g,''),styleOf(child));}
   else if(child.nodeName==='BR'){const parent=child.parentNode,last=parent.lastChild===child&&block(parent)&&parent!==container;if(!last)push('\n',styleOf(child));}
   else if(block(child)){if(started)push('\n',styleOf(child));walk(child);started=true;}
   else if(child.nodeType===1)walk(child);}}
  walk(container);return out;}
 function read(){const runs=[];for(const r of linear(body)){if(!r.text)continue;const last=runs.at(-1);if(last&&JSON.stringify(last.style)===JSON.stringify(r.style))last.text+=r.text;else runs.push({text:r.text,style:r.style});}return runs;}
 const textOf=runs=>runs.map(r=>r.text).join('');
 function offsetOf(node,offset){const range=document.createRange();range.setStart(body,0);try{range.setEnd(node,offset);}catch{return 0;}return textOf(linear(range.cloneContents()));}
 function offsets(){const s=getSelection();if(!s.rangeCount||!body.contains(s.anchorNode))return saved;const r=s.getRangeAt(0),a=offsetOf(r.startContainer,r.startOffset).length,b=offsetOf(r.endContainer,r.endOffset).length;return [Math.min(a,b),Math.max(a,b)];}
 // 새로 그린 편집 칸에서 글자 위치를 찾아 고른 범위를 되살린다.
 function point(o){let left=o;const divs=Array.from(body.children);for(const [i,div] of divs.entries()){const spans=Array.from(div.querySelectorAll('span'));const len=spans.reduce((n,s)=>n+s.textContent.length,0);
   if(left<=len){if(!spans.length)return [div,0];for(const s of spans){const t=s.firstChild;if(left<=t.length)return [t,left];left-=t.length;}const t=spans.at(-1).firstChild;return [t,t.length];}left-=len+1;if(i===divs.length-1){const t=spans.at(-1)?.firstChild;return t?[t,t.length]:[div,0];}}
  return [body,body.childNodes.length];}
 function restore([a,b]){const s=getSelection(),r=document.createRange(),[n1,o1]=point(a),[n2,o2]=point(b);r.setStart(n1,o1);r.setEnd(n2,o2);s.removeAllRanges();s.addRange(r);saved=[a,b];}

 /* 문서에 쓰기 */
 function write(runs){if(!began){E.beginEdit();began=true;}else E.markDirty();P.setRuns(element,runs,base);E.refreshPreview();}
 function remember(force){const t=Date.now();if(!force&&t-lastPush<700){lastPush=t;return;}lastPush=t;undo.push({rtf:P.textNode(element).textContent,sel:[...saved]});if(undo.length>200)undo.shift();redo=[];}
 function onInput(){const runs=read(),before=parsed();if(textOf(runs)===before.text&&JSON.stringify(runs)===JSON.stringify(before.runs))return;write(runs);saved=offsets();queueSelection();}
 function step(from,to){const item=from.pop();if(!item)return false;to.push({rtf:P.textNode(element).textContent,sel:[...saved]});if(!began){E.beginEdit();began=true;}else E.markDirty();P.textNode(element).textContent=item.rtf;E.refreshPreview();build();body.focus();restore(item.sel);L().panel();return true;}

 /* 서식: 고른 범위가 없으면 글상자 전체, 문단 서식은 문단 전체로 넓힌다. */
 function range(paragraph){let [a,b]=saved;const text=parsed().text;if(a===b){a=0;b=text.length;}if(paragraph){a=text.lastIndexOf('\n',a-1)+1;const end=text.indexOf('\n',Math.max(a,b-1));b=end<0?text.length:end;}return [a,b];}
 function format(patch,paragraph=false){if(!element)return;const keep=[...saved],[a,b]=range(paragraph);remember(true);if(!began){E.beginEdit();began=true;}else E.markDirty();
  P.formatRange(element,a,b,patch);E.refreshPreview();build();body.focus();restore(keep);L().panel();showMini();}
 function runsIn(a,b){const p=parsed();if(a===b){a=0;b=p.text.length;}let at=0;const out=[];for(const r of p.runs){const end=at+r.text.length;if(end>a&&at<b)out.push(r);at=end;}return out.length?out:[{style:p.runs[0]?.style||p.emptyStyle}];}
 function toggle(k){const all=runsIn(...saved).every(r=>!!r.style[k]);format({[k]:!all});}
 function selectionStyle(){const p=parsed();let [a,b]=saved;if(a===b&&a>0)a--;let at=0;for(const r of p.runs){if(a<at+r.text.length||r===p.runs.at(-1))return r.style;at+=r.text.length;}return p.emptyStyle;}
 function sizeStep(d){format({size:Math.max(1,Math.round(selectionStyle().size+d))});}
 const queueSelection=()=>{cancelAnimationFrame(selQueued);selQueued=requestAnimationFrame(()=>{if(!body)return;saved=offsets();L().panel();showMini();});};

 /* 고른 글자 위 작은 도구 막대 */
 const mini=document.createElement('div');mini.className='layout-mini';mini.hidden=true;mini.setAttribute('role','toolbar');mini.setAttribute('aria-label','고른 글자 서식');document.body.append(mini);
 function showMini(){const s=getSelection();if(!body||!s.rangeCount||s.isCollapsed||!body.contains(s.anchorNode)){if(!mini.contains(document.activeElement))mini.hidden=true;return;}
  const st=selectionStyle(),fonts=[...new Set([st.font,...PP6Fonts.choices().map(f=>f.name)])],has=k=>runsIn(...saved).every(r=>!!r.style[k]);
  mini.innerHTML=`<select data-mf aria-label="고른 글자 글꼴">${fonts.map(f=>`<option${f===st.font?' selected':''}>${f.replace(/[&<>"]/g,'')}</option>`).join('')}</select><span class="dv"></span>`
   +[['bold','B','굵게'],['italic','I','기울임'],['underline','U','밑줄'],['strike','S','취소선']].map(([k,l,t])=>`<button type="button" data-mt="${k}" class="lp-${k}${has(k)?' on':''}" title="${t}" aria-label="${t}">${l}</button>`).join('')
   +'<span class="dv"></span>'+L().palette(4).map(c=>`<button type="button" class="lp-sw" data-mc="${c}" style="background:${c}" aria-label="색 ${c}"></button>`).join('')+'<input type="color" class="lp-pick" data-mpick value="#ffffff" title="다른 색" aria-label="다른 색">'
   +'<span class="dv"></span><button type="button" data-ms="-4">작게</button><button type="button" data-ms="4">크게</button><button type="button" data-mclear>서식 지우기</button>';
  mini.hidden=false;const r=s.getRangeAt(0).getBoundingClientRect(),mh=mini.offsetHeight,mw=mini.offsetWidth;let y=r.top-mh-10;if(y<8)y=r.bottom+10;mini.style.top=y+'px';mini.style.left=Math.max(8,Math.min(innerWidth-mw-8,r.left+r.width/2-mw/2))+'px';}
 mini.addEventListener('mousedown',ev=>{if(ev.target.closest('button'))ev.preventDefault();});
 mini.addEventListener('click',ev=>{const b=ev.target.closest('button');if(!b||!element)return;const d=b.dataset;
  if(d.mt)toggle(d.mt);else if(d.mc){L().useColor(d.mc);format({color:d.mc});}else if(d.ms)sizeStep(Number(d.ms));else if('mclear' in d)format({bold:false,italic:false,underline:false,strike:false,font:base.font,size:base.size,color:base.color});});
 mini.addEventListener('change',ev=>{if(!element)return;if(ev.target.dataset.mf!=null)format({font:ev.target.value});else if(ev.target.dataset.mpick!=null){L().useColor(ev.target.value);format({color:ev.target.value});}});

 /* 시작·끝 */
 function start(e,ev,selectAll){if(!e||e.tagName!=='RVTextElement')return;if(element)stop(true);const lay=L();if(lay.locked(e))return;
  element=e;id=lay.idOf(e);const p=parsed();base=p.runs[0]?.style||p.emptyStyle;styles=[];keys=[];began=false;undo=[];redo=[];lastPush=0;
  root=document.createElement('div');root.id='layoutTextEditor';const v=P.attr(e,'verticalAlignment','0');root.style.justifyContent=v==='1'?'flex-start':v==='2'?'flex-end':'center';
  if(P.attr(e,'useAllCaps')==='true')root.style.textTransform='uppercase';if(P.attr(e,'drawingFill')==='true')root.style.background=P.color(P.attr(e,'fillColor'));root.style.borderRadius=(Number(P.attr(e,'bezelRadius','0'))||0)+'px';root.style.opacity=P.attr(e,'opacity','1');
  body=document.createElement('div');body.className='lt-body';body.contentEditable='true';body.spellcheck=false;body.setAttribute('role','textbox');body.setAttribute('aria-multiline','true');body.setAttribute('aria-label','글 편집');root.append(body);
  lay.place(root,{...P.rect(e),rot:Number(P.attr(e,'rotation','0'))||0});lay.space().append(root);build();lay.hide(id);
  body.addEventListener('input',onInput);body.addEventListener('keydown',onKey);body.addEventListener('paste',onPaste);body.addEventListener('beforeinput',onBefore);
  body.addEventListener('copy',ev=>ev.stopPropagation());body.addEventListener('cut',ev=>ev.stopPropagation());
  body.focus({preventScroll:true});
  const at=ev&&(document.caretRangeFromPoint?.(ev.clientX,ev.clientY)||(()=>{const c=document.caretPositionFromPoint?.(ev.clientX,ev.clientY);if(!c)return null;const r=document.createRange();r.setStart(c.offsetNode,c.offset);return r;})());
  if(selectAll){const r=document.createRange();r.selectNodeContents(body);getSelection().removeAllRanges();getSelection().addRange(r);}
  else if(at&&body.contains(at.startContainer)){getSelection().removeAllRanges();getSelection().addRange(at);}else restore([p.text.length,p.text.length]);
  saved=offsets();lay.overlay();lay.panel();lay.hint();showMini();}
 function stop(silent){if(!element)return;const lay=L();root?.remove();root=body=null;element=null;id=null;mini.hidden=true;lay.hide(null);if(!silent){lay.overlay();lay.panel();lay.hint();lay.layers();lay.focus();}}

 function onKey(ev){if(ev.isComposing||ev.keyCode===229)return;const mod=ev.ctrlKey||ev.metaKey,k=/^Key[A-Z]$/.test(ev.code||'')?ev.code.slice(3).toLowerCase():'';
  const own=()=>{ev.preventDefault();ev.stopPropagation();};
  if(ev.key==='Escape'){own();stop();return;}
  if(mod&&!ev.altKey&&['b','i','u'].includes(k)){own();saved=offsets();toggle({b:'bold',i:'italic',u:'underline'}[k]);return;}
  if(mod&&!ev.altKey&&(k==='z'||k==='y')){own();saved=offsets();const back=k==='z'&&!ev.shiftKey;
   if(back){if(!step(undo,redo)){stop();E.undo();}}else step(redo,undo);return;}
  if(mod&&!ev.altKey&&k==='a'){ev.stopPropagation();return;}
  if(ev.key==='Tab'){own();document.execCommand('insertText',false,'\t');return;}
  ev.stopPropagation();if(!mod&&(ev.key.length===1||ev.key==='Enter'||ev.key==='Backspace'||ev.key==='Delete'))remember(false);}
 function onBefore(ev){if(/^format/.test(ev.inputType)){ev.preventDefault();saved=offsets();const k={formatBold:'bold',formatItalic:'italic',formatUnderline:'underline',formatStrikeThrough:'strike'}[ev.inputType];if(k)toggle(k);}
  else if(ev.inputType==='historyUndo'||ev.inputType==='historyRedo'){ev.preventDefault();saved=offsets();if(ev.inputType==='historyUndo'){if(!step(undo,redo)){stop();E.undo();}}else step(redo,undo);}}
 function onPaste(ev){ev.preventDefault();ev.stopPropagation();const text=(ev.clipboardData?.getData('text/plain')||'').replace(/\r\n?/g,'\n');if(text){remember(true);document.execCommand('insertText',false,text);}}
 document.addEventListener('selectionchange',()=>{if(body&&document.activeElement===body)queueSelection();});
 window.YebaeonLayoutText={start,stop,active:()=>!!element,element:()=>element,selectionStyle,format,toggle,sizeStep};
})();
