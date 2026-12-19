/* Small, offline PP6 reader/editor. Unedited XML elements and RTF are retained. */
(function () {
  'use strict';
  const all = (node, selector) => Array.from(node.querySelectorAll(selector));
  const ivar = (node, tag, name) => Array.from(node.children).find(e => e.tagName === tag && e.getAttribute('rvXMLIvarName') === name);
  const attr = (node, key, fallback = '') => node.getAttribute(key) ?? fallback;
  const nfc = s => s.normalize('NFC');
  function basename(source) {
    let path = source;
    try { path = decodeURIComponent(path); } catch (_) { /* Retain malformed paths for diagnosis. */ }
    return nfc(path.replace(/\\/g, '/').split('/').pop() || '');
  }
  function uuid() {
    const bytes = crypto.getRandomValues(new Uint8Array(16));
    bytes[6] = (bytes[6] & 15) | 64; bytes[8] = (bytes[8] & 63) | 128;
    const h = Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('').toUpperCase();
    return `${h.slice(0,8)}-${h.slice(8,12)}-${h.slice(12,16)}-${h.slice(16,20)}-${h.slice(20)}`;
  }
  function rect(node) {
    const v = (ivar(node, 'RVRect3D', 'position')?.textContent || '').match(/-?\d+(?:\.\d+)?/g)?.map(Number) || [];
    return {x:v[0] || 0, y:v[1] || 0, w:v[3] || 0, h:v[4] || 0};
  }
  function color(value, fallback = '#ffffff') {
    const v = value.trim().split(/\s+/).map(Number);
    return v.length >= 3 && v.every(Number.isFinite) ? `rgba(${v.slice(0,3).map(x=>Math.round(x*255)).join(',')},${v[3] ?? 1})` : fallback;
  }
  function groupAt(raw, start) {
    let depth = 0;
    for (let i=start;i<raw.length;i++) {
      if (raw[i] === '\\') { i++; continue; }
      if (raw[i] === '{') depth++;
      if (raw[i] === '}' && --depth === 0) return raw.slice(start, i+1);
    }
    return '';
  }
  // RTF results are immutable; repeated font/layout/title reads share a bounded cache.
  const rtfCache=new Map();let rtfCacheBytes=0;
  function parseRTF(b64) {
    if(rtfCache.has(b64)){const cached=rtfCache.get(b64);rtfCache.delete(b64);rtfCache.set(b64,cached);return cached;}
    const result=parseRTFUncached(b64);
    for(const run of result.runs){Object.freeze(run.style);Object.freeze(run);}
    Object.freeze(result.runs);Object.freeze(result.emptyStyle);Object.freeze(result.fonts);Object.freeze(result.warnings);Object.freeze(result);
    if(b64.length<=131072){rtfCache.set(b64,result);rtfCacheBytes+=b64.length;while(rtfCache.size>512||rtfCacheBytes>4194304){const first=rtfCache.keys().next().value;rtfCacheBytes-=first.length;rtfCache.delete(first);}}
    return result;
  }
  function parseRTFUncached(b64) {
    let raw;
    try { raw = atob(b64.trim()); } catch (_) { throw new Error('읽을 수 없는 RTF 텍스트가 있습니다.'); }
    const fonts = {};
    const fontStart = raw.indexOf('{\\fonttbl');
    const fontTable = fontStart < 0 ? '' : groupAt(raw, fontStart);
    for (const m of fontTable.matchAll(/\\f(\d+)((?:(?!\\f\d)[\s\S])*?);/g)) {
      const fontName=m[2].replace(/\\u(-?\d+)\??/g,(_,n)=>String.fromCharCode((Number(n)+65536)%65536)).replace(/(?:\\'[a-f\d]{2})+/gi,bytes=>new TextDecoder(raw.includes('\\ansicpg949')?'euc-kr':'windows-1252').decode(Uint8Array.from([...bytes.matchAll(/\\'([a-f\d]{2})/gi)],x=>parseInt(x[1],16))));
      fonts[m[1]] = fontName.replace(/\\[a-z]+-?\d*\s?/gi, '').replace(/[{}\r\n]/g, '').trim();
    }
    const colors = ['#ffffff'];
    const colorStart = raw.indexOf('{\\colortbl');
    const table = colorStart < 0 ? '' : groupAt(raw, colorStart);
    table.split(';').slice(1).forEach(part => {
      const rgb = ['red','green','blue'].map(k => Number(part.match(new RegExp('\\\\'+k+'(\\d+)'))?.[1] || 0));
      if (/\\red/.test(part)) colors.push(`rgb(${rgb.join(',')})`);
    });
    const defaults = {font:0, size:48, bold:false, italic:false, underline:false, color:1, align:'left', leading:0, tracking:0, kerning:null, strokeWidth:0, strokeColor:0, paragraphControls:'', strike:false};
    let state = {...defaults, skip:false, uc:1, cp:1252};
    const stack = [], runs = [], warnings = new Set();
    let bytes = [], fallback = 0, lastStyle = null;
    function currentStyle() { return {font:fonts[state.font] || 'Arial', size:state.size, bold:state.bold, italic:state.italic,
      underline:state.underline, color:colors[state.color] || '#ffffff', align:state.align, leading:state.leading, tracking:state.tracking, kerning:state.kerning, strokeWidth:state.strokeWidth, strokeColor:state.strokeColor===0?'rgb(0,0,0)':colors[state.strokeColor]||'rgb(0,0,0)', paragraphControls:state.paragraphControls, ...(state.strike?{strike:true}:{})}; }
    function emit(text) {
      if (state.skip || !text) return;
      const style = currentStyle();
      const previous = runs[runs.length-1];
      if (previous && JSON.stringify(previous.style) === JSON.stringify(style)) previous.text += text;
      else runs.push({text, style});
    }
    function flush() {
      if (!bytes.length) return;
      const encoding = ({949:'euc-kr', 1252:'windows-1252', 65001:'utf-8', 932:'shift_jis', 936:'gbk', 950:'big5'})[state.cp];
      if (!encoding) warnings.add(`문자 인코딩 ${state.cp} 근사 처리`);
      const decoded = new TextDecoder(encoding || 'windows-1252').decode(new Uint8Array(bytes));
      if (decoded.includes('\uFFFD')) warnings.add('해석하지 못한 문자가 있습니다');
      emit(decoded); bytes = [];
    }
    function byte(value) { if (fallback) fallback--; else bytes.push(value); }
    const destinations = new Set(['fonttbl','colortbl','expandedcolortbl','stylesheet','info','pict','object','header','footer','fldinst','listtable','listoverridetable']);
    for (let i=0; i<raw.length;) {
      const c=raw[i++];
      if (c==='{' || c==='}') {
        flush();
        if(c==='}' && !state.skip)lastStyle=currentStyle();
        if (c==='{') stack.push({...state}); else state=stack.pop() || state;
        continue;
      }
      if (c==='\r' || c==='\n') continue;
      if (c!=='\\') { byte(c.charCodeAt(0)); continue; }
      const next=raw[i];
      if (next==="'") { byte(parseInt(raw.slice(i+1,i+3),16)); i+=3; continue; }
      if ('\\{}'.includes(next)) { byte(next.charCodeAt(0)); i++; continue; }
      flush();
      if (next==='*') { state.skip=true; i++; continue; }
      if (next==='\n' || next==='\r') { emit('\n'); i++; if(next==='\r' && raw[i]==='\n')i++; continue; }
      if (next==='~' || next==='_') { if(fallback)fallback--; else emit(next==='~'?'\u00A0':'\u2011'); i++; continue; }
      const m=/^([a-zA-Z]+)(-?\d+)? ?/.exec(raw.slice(i));
      if (!m) { i++; continue; }
      i+=m[0].length;
      const word=m[1], value=m[2] === undefined ? 1 : Number(m[2]);
      if(destinations.has(word))state.skip=true;
      if(state.skip)continue;
      if(word==='ansicpg')state.cp=value;
      else if(word==='uc')state.uc=Math.max(0,value);
      else if(word==='u'){emit(String.fromCharCode((value+65536)%65536));fallback=state.uc;}
      else if(word==='f')state.font=value;
      else if(word==='fs')state.size=Math.max(1,value/2);
      else if(word==='b')state.bold=value!==0;
      else if(word==='i')state.italic=value!==0;
      else if(word==='ul')state.underline=value!==0;
      else if(word==='ulnone')state.underline=false;
      else if(word==='strike'||word==='striked')state.strike=value!==0;
      else if(word==='cf')state.color=value;
      else if(['ql','qc','qr','qj'].includes(word))state.align=({ql:'left',qc:'center',qr:'right',qj:'justify'})[word];
      else if(word==='slleading')state.leading=value/20;
      else if(word==='expnd')state.tracking=value/4;
      else if(word==='expndtw')state.tracking=value/20;
      else if(word==='kerning')state.kerning=value;
      // Cocoa RTF uses twentieths of a percentage; negative means stroke + fill.
      else if(word==='strokewidth')state.strokeWidth=value/20;
      else if(word==='strokec')state.strokeColor=value;
      else if(['sl','slmult','sb','sa','fi','li','ri','tx','pardeftab','partightenfactor'].includes(word)){
        state.paragraphControls=state.paragraphControls.replace(new RegExp('\\\\'+word+'-?\\d+','g'),'')+'\\'+word+value;
        if(['sl','sb','sa','fi','li','ri','tx'].includes(word)&&value!==0)warnings.add('일부 문단 조판은 Mac에서 확인하세요');
      }
      else if(word==='pard'){state.align='left';state.leading=0;state.paragraphControls='';}
      else if(word==='plain')Object.assign(state,defaults);
      else if(word==='par' || word==='line')emit('\n');
      else if(word==='tab')emit('\t');
      else if(['emdash','endash','bullet','lquote','rquote','ldblquote','rdblquote'].includes(word))emit(({emdash:'—',endash:'–',bullet:'•',lquote:'‘',rquote:'’',ldblquote:'“',rdblquote:'”'})[word]);
    }
    flush();
    return {text:runs.map(r=>r.text).join(''), runs, emptyStyle:lastStyle || currentStyle(), fonts:Object.values(fonts), warnings:[...warnings]};
  }
  function escapeRTF(text) {
    let result='';
    for(let i=0;i<text.length;i++) {
      const c=text[i], code=text.charCodeAt(i);
      if(c==='\n')result+='\\line\n';
      else if(c==='\t')result+='\\tab ';
      else if('\\{}'.includes(c))result+='\\'+c;
      else if(code>126)result+='\\u'+(code>32767?code-65536:code)+'?';
      else if(code>=32)result+=c;
    }
    return result;
  }
  function textRTF(text, style) {
    return runsRTF([{text,style:style||{font:'Arial',size:90,color:'#ffffff',align:'center',bold:false}}]);
  }
  function textNode(element) { return element.querySelector('NSString[rvXMLIvarName="RTFData"]'); }
  function parse(xml, name) {
    if(/<!DOCTYPE/i.test(xml))throw new Error('DOCTYPE가 포함된 문서는 지원하지 않습니다.');
    const doc=new DOMParser().parseFromString(xml,'application/xml');
    if(doc.querySelector('parsererror') || doc.documentElement.tagName!=='RVPresentationDocument')throw new Error('올바른 PP6 .pro6 문서가 아닙니다.');
    const width=Number(attr(doc.documentElement,'width')), height=Number(attr(doc.documentElement,'height'));
    if(!(width>0 && height>0 && width<=16384 && height<=16384))throw new Error('지원하지 않는 슬라이드 크기입니다.');
    const model={doc,name,original:xml,width,height};
    const slides=all(doc,'RVDisplaySlide');
    if(!slides.length || slides.length>1000)throw new Error('슬라이드가 1~1,000개인 문서를 열어 주세요.');
    for(const t of all(doc,'RVTextElement'))parseRTF(textNode(t)?.textContent || '');
    return model;
  }
  function slides(model) { return all(model.doc,'RVSlideGrouping > array[rvXMLIvarName="slides"] > RVDisplaySlide'); }
  function textElements(slide) { return all(slide,'RVTextElement'); }
  function mediaElements(slide) { return all(slide,'RVImageElement, RVVideoElement'); }
  function setText(element,text) {
    const node=textNode(element);
    if(!node)throw new Error('텍스트 데이터가 없는 상자입니다.');
    const original=parseRTF(node.textContent);
    if(original.text===text)return;
    node.textContent=runsRTF(replaceRuns(original.runs,original.text,text,original.emptyStyle),original.emptyStyle);
  }
  function sliceRuns(runs,start,end) {
    let at=0;const result=[];
    for(const run of runs){const from=Math.max(0,start-at),to=Math.min(run.text.length,end-at);if(to>from)result.push({text:run.text.slice(from,to),style:{...run.style}});at+=run.text.length;}
    return result;
  }
  function replaceRuns(runs,before,after,fallback){
    let start=0,end=0;while(start<before.length&&start<after.length&&before[start]===after[start])start++;
    while(end<before.length-start&&end<after.length-start&&before[before.length-1-end]===after[after.length-1-end])end++;
    // Keep UTF-16 surrogate pairs together when choosing inherited formatting.
    if(start&&/[\uD800-\uDBFF]/.test(before[start-1]))start--;
    if(end&&/[\uDC00-\uDFFF]/.test(before[before.length-end]))end--;
    const inherited=sliceRuns(runs,Math.max(0,start-1),Math.max(1,start))[0]?.style||runs[0]?.style||fallback;
    return [...sliceRuns(runs,0,start),{text:after.slice(start,after.length-end),style:{...inherited}},...sliceRuns(runs,before.length-end,before.length)].filter(r=>r.text);
  }
  function runsRTF(runs,fallback={font:'Arial',size:90,color:'#ffffff',align:'center'}){
    const values=runs.length?runs:[{text:'',style:fallback}],fonts=[...new Set(values.map(r=>r.style.font))],colors=[...new Set(values.flatMap(r=>[r.style.color,r.style.strokeColor||'#000000']))];
    const rgb=value=>{if(/^#[a-f\d]{6}$/i.test(value))return [1,3,5].map(i=>parseInt(value.slice(i,i+2),16));return value.match(/\d+/g)?.slice(0,3).map(Number)||[255,255,255];};
    const strike=values.some(r=>r.style.strike),head='{\\rtf1\\ansi\\ansicpg1252\\uc1{\\fonttbl'+fonts.map((f,i)=>`{\\f${i}\\fnil ${escapeRTF(f)};}`).join('')+'}{\\colortbl;'+colors.map(c=>{const [r,g,b]=rgb(c);return `\\red${r}\\green${g}\\blue${b};`;}).join('')+'}';
    return btoa(head+values.map(({text,style:s})=>`\\pard\\${({left:'ql',center:'qc',right:'qr',justify:'qj'})[s.align]||'ql'}\\slleading${Math.round((s.leading||0)*20)}${s.paragraphControls||''}\\expndtw${Math.round((s.tracking||0)*20)}${s.kerning==null?'':'\\kerning'+s.kerning}\\strokewidth${Math.round((s.strokeWidth||0)*20)}\\strokec${colors.indexOf(s.strokeColor||'#000000')+1}\\f${fonts.indexOf(s.font)}\\fs${Math.round(s.size*2)}\\cf${colors.indexOf(s.color)+1}\\b${s.bold?1:0}\\i${s.italic?1:0}\\ul${s.underline?1:0}${strike?'\\strike'+(s.strike?1:0):''} ${escapeRTF(text)}`).join('')+'}');
  }
  function setRuns(element,runs,fallback){textNode(element).textContent=runsRTF(runs,fallback);}
  function formatRange(element,start,end,patch){const parsed=parseRTF(textNode(element).textContent);start=Math.max(0,start);end=Math.min(parsed.text.length,end);if(end<=start){start=0;end=parsed.text.length;}const clean=style=>{const {strike,...rest}=style;return strike?style:rest;},middle=sliceRuns(parsed.runs,start,end).map(r=>({text:r.text,style:clean({...r.style,...patch})}));setRuns(element,[...sliceRuns(parsed.runs,0,start),...middle,...sliceRuns(parsed.runs,end,parsed.text.length)],clean({...parsed.emptyStyle,...patch}));}
  function setRect(element,box){const node=ivar(element,'RVRect3D','position');if(!node)throw new Error('위치 정보가 없는 요소입니다.');const numbers=node.textContent.match(/-?\d+(?:\.\d+)?/g)?.map(Number)||[];numbers[0]=box.x;numbers[1]=box.y;numbers[3]=box.w;numbers[4]=box.h;node.textContent='{'+numbers.join(' ')+'}';}
  function refreshIDs(node) {
    const map=new Map();
    for(const e of [node,...all(node,'*')]) for(const key of ['UUID','uuid']) {
      if(e.hasAttribute(key)) { const old=attr(e,key), value=uuid();map.set(old,value);e.setAttribute(key,value); }
    }
    for(const e of [node,...all(node,'*')])for(const a of Array.from(e.attributes))if(map.has(a.value))e.setAttribute(a.name,map.get(a.value));
    return map;
  }
  function duplicate(slide, blank=false) {
    let copy;
    if(blank&&!textElements(slide).length){
      const root=slide.ownerDocument.documentElement,width=Number(attr(root,'width'))||1920,height=Number(attr(root,'height'))||1080;
      const rtf=textRTF('',{font:'NanumGothicOTF',size:110*height/1080,bold:true,color:'rgb(255,255,255)',align:'center'});
      const xml=slideXML({drawingBackgroundColor:true,elements:textElementXML({rect:{x:width/24,y:height/12,w:width*11/12,h:height*5/6},rtf})});
      copy=slide.ownerDocument.importNode(new DOMParser().parseFromString(xml,'application/xml').documentElement,true);
    }else{copy=slide.cloneNode(true);refreshIDs(copy);}
    // New slides must not repeat side-effect cues such as audio, timers or commands.
    const cues=ivar(copy,'array','cues');if(cues)cues.replaceChildren();
    for(const key of ['hotKey','notes','chordChartPath'])copy.setAttribute(key,'');
    copy.setAttribute('label',blank?'새 슬라이드':(attr(slide,'label')?attr(slide,'label')+' 복사':''));
    if(blank) {
      for(const element of textElements(copy))setText(element,'');
    }
    slide.parentNode.insertBefore(copy,slide.nextSibling);return copy;
  }
  function serialize(model) {
    return '<?xml version="1.0" encoding="UTF-8"?>\n'+new XMLSerializer().serializeToString(model.doc.documentElement);
  }
  // A text-independent visual fingerprint shared by the asset build and Studio.
  function templateFormatData(root,elements){
    const keys=['rotation','opacity','verticalAlignment','useAllCaps','drawingFill','fillColor','drawingShadow','drawingStroke','scaleBehavior','flippedHorizontally','flippedVertically','source'];
    return JSON.stringify([root.drawingBackgroundColor||'',root.backgroundColor||'',elements.map(e=>[e.type,keys.map(k=>e.attrs[k]||''),e.position.trim().replace(/\s+/g,' '),e.shadow||'',e.rtf===undefined?null:[...new Set((()=>{const p=parseRTF(e.rtf);return (p.runs.length?p.runs.map(r=>r.style):[p.emptyStyle]).map(s=>JSON.stringify(s));})())].sort()])]);
  }
  function templateFormat(slide){return templateFormatData(Object.fromEntries(Array.from(slide.attributes,a=>[a.name,a.value])),all(slide,'RVTextElement,RVImageElement,RVVideoElement').map(e=>({type:e.tagName,attrs:Object.fromEntries(Array.from(e.attributes,a=>[a.name,a.value])),position:ivar(e,'RVRect3D','position')?.textContent||'',shadow:ivar(e,'shadow','shadow')?.textContent||'',...(e.tagName==='RVTextElement'?{rtf:textNode(e)?.textContent||''}:{})})));}
  // 새 문서 뼈대: 교회 PP6(6.x, 빌드 100991749)가 저장한 문서의 모양 그대로 쓴다(10-05 교회 Mac에서 저장한 문서에서 옮김).
  // 최소 구조로 만든 문서는 PP6가 보관함을 열 때 '업데이트'를 요구하고 그 업데이트가 실패한다(10-05 확인).
  const xmlAttr=value=>String(value??'').replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/"/g,'&quot;');
  const SHADOW='<shadow rvXMLIvarName="shadow">0.000000|0 0 0 0.3333333333333333|{4, -4}</shadow>';
  const STROKE='<dictionary rvXMLIvarName="stroke"><NSColor rvXMLDictionaryKey="RVShapeElementStrokeColorKey">0 0 0 1</NSColor><NSNumber hint="float" rvXMLDictionaryKey="RVShapeElementStrokeWidthKey">1.000000</NSNumber></dictionary>';
  const position=r=>`<RVRect3D rvXMLIvarName="position">{${r.x||0} ${r.y||0} 0 ${r.w||0} ${r.h||0}}</RVRect3D>`;
  function textElementXML({rect,rtf,verticalAlignment=0,name='TextElement'}){return `<RVTextElement UUID="${uuid()}" additionalLineFillHeight="0.000000" adjustsHeightToFit="false" bezelRadius="0.000000" displayDelay="0.000000" displayName="${xmlAttr(name)}" drawLineBackground="false" drawingFill="false" drawingShadow="false" drawingStroke="false" fillColor="0 0 0 0" fromTemplate="false" lineBackgroundType="0" lineFillVerticalOffset="0.000000" locked="false" opacity="1.000000" persistent="false" revealType="0" rotation="0.000000" source="" textSourceRemoveLineReturnsOption="false" typeID="0" useAllCaps="false" verticalAlignment="${verticalAlignment}">${position(rect)}${SHADOW}${STROKE}<NSString rvXMLIvarName="RTFData">${rtf}</NSString></RVTextElement>`;}
  // scale: 0=맞추기 1=채우기 3=늘이기. 배경 그림은 rect 없이(화면 전체 {0 0 0 0 0}) rvXMLIvarName="element"로 쓴다.
  function imageElementXML({source,rect=null,scale='0',background=false}){return `<RVImageElement UUID="${uuid()}" bezelRadius="0.000000" displayDelay="0.000000" displayName="ImageElement" drawingFill="false" drawingShadow="false" drawingStroke="false" fillColor="0 0 0 0" flippedHorizontally="false" flippedVertically="false" format="${/\.jpe?g$/i.test(source)?'JPEG 이미지':'PNG 이미지'}" fromTemplate="false" imageOffset="{0, 0}" locked="false" manufactureName="" manufactureURL="" opacity="1.000000" persistent="false" rotation="0.000000"${background?' rvXMLIvarName="element"':''} scaleBehavior="${scale}" scaleSize="{1, 1}" source="${xmlAttr(source)}" typeID="0">${position(rect||{})}${SHADOW}${STROKE}</RVImageElement>`;}
  // behavior: 2=Foreground(장마다 둘 때, PP6 기본 저장값) 1=Background(다음 장으로 넘어가도 배경이 남음).
  function backgroundCueXML({source,name,scale='1',behavior='2'}){return `<RVMediaCue UUID="${uuid()}" actionType="0" alignment="4" behavior="${behavior}" dateAdded="" delayTime="0.000000" displayName="${xmlAttr(name)}" enabled="false" nextCueUUID="" rvXMLIvarName="backgroundMediaCue" tags="" timeStamp="0.000000">${imageElementXML({source,scale,background:true})}</RVMediaCue>`;}
  function slideXML({label='',elements='',background='',backgroundColor='0 0 0 1',drawingBackgroundColor=false}={}){return `<RVDisplaySlide UUID="${uuid()}" backgroundColor="${backgroundColor}" chordChartPath="" drawingBackgroundColor="${drawingBackgroundColor}" enabled="true" highlightColor="0 0 0 0" hotKey="" label="${xmlAttr(label)}" notes="" socialItemCount="0"><array rvXMLIvarName="cues"></array>${background}<array rvXMLIvarName="displayElements">${elements}</array></RVDisplaySlide>`;}
  function documentXML({width=1920,height=1080,category='',groups=[{name:'기본',slides:''}]}){return `<RVPresentationDocument CCLIArtistCredits="" CCLIAuthor="" CCLICopyrightYear="" CCLIDisplay="false" CCLIPublisher="" CCLISongNumber="" CCLISongTitle="" backgroundColor="" buildNumber="100991749" category="${xmlAttr(category)}" chordChartPath="" docType="0" drawingBackgroundColor="false" height="${height}" lastDateUsed="" notes="" os="2" resourcesDirectory="" selectedArrangementID="" usedCount="0" uuid="${uuid()}" versionNumber="600" width="${width}"><RVTimeline duration="0.000000" loop="false" playBackRate="0.000000" rvXMLIvarName="timeline" selectedMediaTrackIndex="0" timeOffset="0.000000"><array rvXMLIvarName="timeCues"></array><array rvXMLIvarName="mediaTracks"></array></RVTimeline><array rvXMLIvarName="groups">${groups.map(g=>`<RVSlideGrouping color="0.2637968361377716 0.2637968361377716 0.2637968361377716 1" name="${xmlAttr(g.name)}" uuid="${uuid()}"><array rvXMLIvarName="slides">${g.slides}</array></RVSlideGrouping>`).join('')}</array><array rvXMLIvarName="arrangements"></array></RVPresentationDocument>`;}
  // 찬양 문서 첫 장의 무대 화면 cue. 카테고리마다 교회 PP6의 무대 레이아웃 하나를 쓴다.
  const STAGE_LAYOUTS={'가사찬양':{name:'찬양',index:'0',uuid:'2406F411-24B4-4ABB-A28B-303EE51DA0C3'},'악보찬양':{name:'설교',index:'1',uuid:'D13161D7-C2AA-4E65-87AB-0A779C3B9CFE'}};
  // 같은 글이면 같은 UUID 모양 값을 낸다(FNV-1a 32비트 네 번).
  function stableUUID(text){let h='';for(let k=0;k<4;k++){let n=(0x811c9dc5^Math.imul(k+1,0x9e3779b9))>>>0;for(const c of text){n^=c.codePointAt(0);n=Math.imul(n,0x01000193)>>>0;}h+=n.toString(16).padStart(8,'0');}h=h.toUpperCase();return `${h.slice(0,8)}-${h.slice(8,12)}-4${h.slice(13,16)}-${'89AB'[parseInt(h[16],16)&3]}${h.slice(17,20)}-${h.slice(20,32)}`;}
  // 가사찬양·악보찬양 문서의 첫 장에 무대 cue가 없으면 그 카테고리의 무대 cue를 첫 장 cues 맨 앞에 넣는다.
  // 첫 장에 무대 cue가 이미 있으면 레이아웃이 달라도 그대로 둔다. 둘째 장부터의 cue는 보지 않는다. 형식은 PP6가 저장한 무대 cue와 같다.
  // cue UUID는 첫 장 UUID와 레이아웃으로 정해서, 같은 문서를 다시 보내도(응답 유실 뒤 재시도 등) 같은 내용이 된다.
  function addStageCue(xml){
    const doc=new DOMParser().parseFromString(xml,'application/xml'),root=doc.documentElement;if(root?.tagName!=='RVPresentationDocument'||doc.querySelector('parsererror'))return xml;
    const layout=STAGE_LAYOUTS[nfc(root.getAttribute('category')||'').trim()],slide=all(root,'RVDisplaySlide')[0];if(!layout||!slide)return xml;
    let cues=Array.from(slide.children).find(c=>c.tagName==='array'&&c.getAttribute('rvXMLIvarName')==='cues');
    if(cues&&Array.from(cues.children).some(c=>c.tagName==='RVStageDisplayCue'))return xml;
    if(!cues){cues=doc.createElement('array');cues.setAttribute('rvXMLIvarName','cues');slide.insertBefore(cues,slide.firstChild);}
    const cue=doc.createElement('RVStageDisplayCue');
    for(const [name,value] of [['UUID',stableUUID((slide.getAttribute('UUID')||slide.getAttribute('uuid')||root.getAttribute('uuid')||root.getAttribute('UUID')||'')+'/'+layout.uuid)],['actionType','0'],['delayTime','0.000000'],['displayName','Stage Display'],['enabled','false'],['layoutIndex',layout.index],['layoutName',layout.name],['layoutUUID',layout.uuid],['timeStamp','0.000000']])cue.setAttribute(name,value);
    cues.insertBefore(cue,cues.firstChild);
    return new XMLSerializer().serializeToString(doc);
  }
  // 저장 전에 PP6 필수 구조 중 빠진 것만 채운다(이미 있는 값은 바꾸지 않는다). 예전 Studio가 만든 최소 구조 문서를 고친다.
  // 문서·그룹 id는 PP6처럼 소문자 uuid로, 시간표(RVTimeline)·arrangements, 글상자·그림 요소의 기본 속성과 그림자·테두리를 넣는다.
  // 글상자의 source=""가 없으면 PP6가 문서를 열지 못한다(10-05 교회 PP6에서 이것 하나만 바꾼 파일로 확인). 그림의 source(파일 주소)는 채우지 않는다.
  function repairXML(xml){
    const doc=new DOMParser().parseFromString(xml,'application/xml'),root=doc.documentElement;if(root?.tagName!=='RVPresentationDocument'||doc.querySelector('parsererror'))return xml;
    const sample=text=>new DOMParser().parseFromString(text,'application/xml').documentElement;let changed=false;
    const fill=(el,model,skip=[])=>{for(const a of Array.from(model.attributes))if(!el.hasAttribute(a.name)&&!['UUID','uuid','rvXMLIvarName',...skip].includes(a.name)){el.setAttribute(a.name,a.value);changed=true;}};
    const lower=el=>{if(el.hasAttribute('UUID')&&!el.hasAttribute('uuid')){el.setAttribute('uuid',el.getAttribute('UUID'));el.removeAttribute('UUID');changed=true;}else if(!el.hasAttribute('uuid')&&!el.hasAttribute('UUID')){el.setAttribute('uuid',uuid());changed=true;}};
    const model=sample(documentXML({}));fill(root,model);lower(root);
    const direct=(tag,name)=>Array.from(root.children).find(c=>c.tagName===tag&&c.getAttribute('rvXMLIvarName')===name);
    if(!direct('RVTimeline','timeline')){Array.from(root.children).filter(c=>c.getAttribute('rvXMLIvarName')==='timeline').forEach(c=>c.remove());root.insertBefore(doc.importNode(model.querySelector('RVTimeline'),true),root.firstChild);changed=true;}
    if(!direct('array','arrangements')){root.append(doc.createElement('array'));root.lastChild.setAttribute('rvXMLIvarName','arrangements');changed=true;}
    for(const g of all(root,'RVSlideGrouping')){lower(g);if(!g.hasAttribute('color')){g.setAttribute('color','0.2637968361377716 0.2637968361377716 0.2637968361377716 1');changed=true;}}
    const slideModel=sample(slideXML({}));for(const s of all(root,'RVDisplaySlide'))fill(s,slideModel);
    const parts=el=>{const pos=Array.from(el.children).find(c=>c.tagName==='RVRect3D'&&c.getAttribute('rvXMLIvarName')==='position');let after=pos;for(const [tag,name,xmlText] of [['shadow','shadow',SHADOW],['dictionary','stroke',STROKE]]){let found=Array.from(el.children).find(c=>c.tagName===tag&&c.getAttribute('rvXMLIvarName')===name);if(!found){found=doc.importNode(sample(xmlText),true);el.insertBefore(found,after?after.nextSibling:el.firstChild);changed=true;}after=found;}if(!pos){el.insertBefore(doc.importNode(sample('<RVRect3D rvXMLIvarName="position">{0 0 0 0 0}</RVRect3D>'),true),el.firstChild);changed=true;}};
    const textModel=sample(textElementXML({rect:{},rtf:''})),imageModel=sample(imageElementXML({source:''}));
    for(const t of all(root,'RVTextElement')){fill(t,textModel);parts(t);}
    for(const i of all(root,'RVImageElement')){fill(i,imageModel,['source']);parts(i);}
    return changed?new XMLSerializer().serializeToString(doc):xml;
  }
  window.PP6={repairXML,addStageCue,documentXML,slideXML,textElementXML,imageElementXML,backgroundCueXML,all,ivar,attr,nfc,basename,uuid,rect,color,parseRTF,textRTF,runsRTF,sliceRuns,replaceRuns,setRuns,formatRange,setRect,textNode,parse,slides,textElements,mediaElements,setText,duplicate,refreshIDs,serialize,templateFormat,templateFormatData};
})();

