// [악보 필요] → [악보 마스터에서 만들기] → 악보 마스터(가짜 창)가 보낸 PPTX가 PPT 가져오기(악보 용도·악보찬양·짝)로 열리는 흐름.
// 실제 Worker(Miniflare)·빌드된 Studio(dist). 악보 마스터 자리에는 다른 주소의 작은 페이지가 인사와 PPTX 보내기만 한다.
const {chromium}=require('playwright'),{createServer}=require('node:http');
const {readFile}=require('node:fs/promises'),{resolve,extname,sep}=require('node:path');
const assert=require('node:assert/strict');
(async()=>{
 const {zipSync,strToU8}=await import('fflate');
 const {build}=await import('esbuild'),{Miniflare,convertV4MiniflareOptions}=await import('miniflare');
 const bundled=await build({entryPoints:['cloudflare/worker.mjs'],bundle:true,write:false,format:'esm',platform:'browser',external:['cloudflare:*']});
 const mf=new Miniflare(convertV4MiniflareOptions({modules:true,script:bundled.outputFiles[0].text,compatibilityDate:'2026-09-28',bindings:{SITE_PASSWORD:'browser-only',ADMIN_PASSWORD:'admin-only-1'},d1Databases:['DB'],r2Buckets:['FILES'],cf:false}));
 const root=resolve('dist');let origin;
 const server=createServer(async(req,res)=>{try{const url=new URL(req.url,origin);
  if(url.pathname.startsWith('/api/')){const parts=[];for await(const part of req)parts.push(part);const response=await mf.dispatchFetch(url,{method:req.method,headers:req.headers,...parts.length?{body:Buffer.concat(parts)}:{}});res.writeHead(response.status,Object.fromEntries(response.headers));res.end(Buffer.from(await response.arrayBuffer()));return;}
  if(url.pathname.startsWith('/resources/')){res.setHeader('Content-Type','application/json');res.end(JSON.stringify(url.pathname.endsWith('catalog.json')?{fonts:[],media:[]}:[]));return;}
  const path=resolve(root,'.'+url.pathname.replace(/\/$/,'/index.html'));if(!path.startsWith(root+sep))throw Error('path');
  res.setHeader('Content-Type',({'.html':'text/html','.js':'application/javascript','.mjs':'application/javascript','.css':'text/css','.svg':'image/svg+xml','.wasm':'application/wasm'})[extname(path)]||'application/octet-stream');res.end(await readFile(path));
 }catch(e){res.writeHead(404);res.end(e.message);}});
 await new Promise(r=>server.listen(0,'127.0.0.1',r));origin='http://127.0.0.1:'+server.address().port;
 // 가짜 악보 마스터: 연 쪽(yo)에 인사하고, 받은 메시지를 모으고, 시험이 부르면 PPTX를 보낸다
 const fake=createServer((req,res)=>{res.setHeader('Content-Type','text/html; charset=utf-8');if(req.url.startsWith('/opener')){res.end('<!doctype html><meta charset=utf-8><script>window.got=[];addEventListener("message",e=>{window.got.push({origin:e.origin,type:e.data&&e.data.type});});window.openYeb=u=>{window.w=window.open(u,"yebaeon");};window.sendPptx=(b64,title,o)=>{const bin=Uint8Array.from(atob(b64),c=>c.charCodeAt(0));window.w.postMessage({type:"akbo-pptx",title,slides:2,bytes:bin.buffer},o,[bin.buffer]);};</script>');return;}res.end('<!doctype html><meta charset=utf-8><script>const yo=new URLSearchParams(location.search).get("yo");window.got=[];addEventListener("message",e=>{if(e.origin===yo)window.got.push(e.data);});opener.postMessage({type:"akbo-hello"},yo);window.sendPptx=(b64,title)=>{const bin=Uint8Array.from(atob(b64),c=>c.charCodeAt(0));opener.postMessage({type:"akbo-pptx",title,slides:2,bytes:bin.buffer},yo,[bin.buffer]);};</script>');});
 await new Promise(r=>fake.listen(0,'127.0.0.1',r));const fakeOrigin='http://127.0.0.1:'+fake.address().port;
 const browser=await chromium.launch(process.env.CHROMIUM_EXECUTABLE_PATH?{executablePath:process.env.CHROMIUM_EXECUTABLE_PATH,args:['--no-sandbox']}:undefined);
 const page=await browser.newPage({viewport:{width:1440,height:960}}),errors=[];page.on('pageerror',e=>errors.push(e.message));page.on('dialog',d=>d.accept());
 try{
  await page.goto(origin);await page.locator('#entryName').fill('악보 시험');await page.locator('#entryPassword').fill('browser-only');await page.locator('#entrySubmit').click();await page.locator('#entryDialog').waitFor({state:'hidden'});
  // 합성 자료: 가사 문서, 즐겨찾기한 미디어 그림 하나(첫 장 배경 후보)
  const lyrics=await page.evaluate(async()=>(await(await YebaeonCloud.api('/documents?'+new URLSearchParams({path:'합성 새 노래 제목.pro6'}),{method:'POST',headers:{'Content-Type':'application/xml','X-YebaeOn-Client':'studio'},body:YebaeonLibraryActions.blankDocument('가사찬양')})).json()).document);
  const png=await page.evaluate(()=>{const c=document.createElement('canvas');c.width=800;c.height=450;const x=c.getContext('2d');x.fillStyle='black';for(let y=100;y<200;y+=12)x.fillRect(30,y,730,3);return c.toDataURL().split(',')[1];});
  await page.evaluate(async()=>{const c=document.createElement('canvas');c.width=160;c.height=90;const x=c.getContext('2d');x.fillStyle='#2a3f8f';x.fillRect(0,0,160,90);const blob=await new Promise(r=>c.toBlob(r,'image/png'));
   const sha=[...new Uint8Array(await crypto.subtle.digest('SHA-256',await blob.arrayBuffer()))].map(b=>b.toString(16).padStart(2,'0')).join('');
   await YebaeonCloud.api('/media/'+sha+'/content',{method:'PUT',headers:{'Content-Type':'image/png','X-Yebaeon-SHA256':sha},body:blob});
   const path=(await(await YebaeonCloud.api('/media/paths',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({name:'봄 들판',ext:'png',items:[{sha256:sha}]})})).json()).paths[0].path;
   await YebaeonCloud.api('/favorites',{method:'PUT',headers:{'Content-Type':'application/json'},body:JSON.stringify({kind:'media',key:sha,label:path,on:true})});});
  await page.locator('#studioPlaylistPicker').click();await page.locator('#playlistNew').click();await page.locator('#newPlaylistName').fill('시험 예배');await page.locator('#newPlaylistSubmit').click();await page.locator('#newPlaylistDialog').waitFor({state:'hidden'});
  await page.waitForFunction(()=>!!YebaeonPlaylists.selectedPlaylist()?.editable,null,{timeout:20000});
  await page.evaluate(async d=>{YebaeonPlaylists.appendDocuments([d]);await YebaeonPlaylists.save();const s=YebaeonPlaylists.selectedPlaylist();const [lib,node]=s.key.split('/');await YebaeonPlaylists.openNode(lib,node);},lyrics);
  const ns='xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"';
  const files={'[Content_Types].xml':'<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="xml" ContentType="application/xml"/><Default Extension="png" ContentType="image/png"/></Types>','ppt/presentation.xml':`<p:presentation ${ns}><p:sldIdLst><p:sldId id="256" r:id="r1"/><p:sldId id="257" r:id="r2"/></p:sldIdLst><p:sldSz cx="9144000" cy="5143500"/></p:presentation>`,'ppt/_rels/presentation.xml.rels':'<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="r1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide1.xml"/><Relationship Id="r2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide2.xml"/></Relationships>'};
  for(const i of [1,2]){files[`ppt/slides/slide${i}.xml`]=`<p:sld ${ns}><p:cSld><p:spTree><p:nvGrpSpPr/><p:grpSpPr/><p:pic><p:nvPicPr><p:cNvPr id="2" name="score"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed="img"/><a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="9144000" cy="5143500"/></a:xfrm><a:prstGeom prst="rect"/></p:spPr></p:pic></p:spTree></p:cSld></p:sld>`;files[`ppt/slides/_rels/slide${i}.xml.rels`]='<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="img" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="../media/score.png"/></Relationships>';}
  const zipped={};for(const[k,v]of Object.entries(files))zipped[k]=strToU8(v);zipped['ppt/media/score.png']=Buffer.from(png,'base64');
  const pptx=Buffer.from(zipSync(zipped)).toString('base64');
  await page.evaluate(o=>{YebaeonAkboMaster.origin=o;},fakeOrigin);
  await page.locator('#playlistItems .order-tag.need').click();
  const [popup]=await Promise.all([page.context().waitForEvent('page'),page.locator('.songbook-need').getByRole('button',{name:'악보 마스터에서 만들기'}).click()]);
  await popup.waitForFunction(()=>window.got.some(m=>m.type==='yebaeon-hello'),null,{timeout:10000});
  const url=new URL(popup.url());assert.equal(url.searchParams.get('from'),'yebaeon');assert.equal(url.searchParams.get('yo'),origin);
  assert.equal(await popup.evaluate(()=>window.got.find(m=>m.type==='yebaeon-hello').title),'합성 새 노래 제목','곡 제목을 알려 준다');
  // 다른 창에서 온 같은 모양의 메시지는 받지 않는다
  await page.evaluate(b64=>{const bin=Uint8Array.from(atob(b64),c=>c.charCodeAt(0));window.postMessage({type:'akbo-pptx',title:'가짜',bytes:bin.buffer},'*',[bin.buffer]);},pptx);
  await page.waitForTimeout(500);assert.equal(await page.evaluate(()=>document.querySelector('#pptDialog').open),false,'연 창이 아닌 곳의 메시지는 무시');
  await popup.evaluate(b64=>window.sendPptx(b64,'합성 새 노래 제목'),pptx);
  await page.locator('#pptDialog[open]').waitFor();
  await page.waitForFunction(()=>!YebaeonPPTImport.state().busy&&YebaeonPPTImport.state().outputs.length===2,null,{timeout:60000});
  await popup.waitForFunction(()=>window.got.some(m=>m.type==='yebaeon-got'),null,{timeout:10000});
  assert.equal(await page.locator('#pptName').inputValue(),'합성 새 노래 제목 (악보)');
  assert.equal(await page.locator('#pptCategory').inputValue(),'악보찬양');
  assert.equal(await page.locator('#pptConversion input:checked').inputValue(),'auto','악보와 배경 분리');
  assert.match(await page.locator('#pptPair').textContent(),/짝 찬양.*합성 새 노래 제목.*풀기/,'[악보 필요]의 가사가 처음부터 짝');
  assert.equal(await page.locator('#pptAkbo').count(),1,'가져오기 창에도 악보 마스터 단추');
  assert.equal(await page.locator('#pptAppend').isChecked(),false,'짝 자리에 넣으므로 맨 아래에도 추가는 끈 채');
  const orderBefore=await page.evaluate(()=>YebaeonPlaylists.items().length);
  await page.locator('#pptSave').click();
  await page.waitForFunction(()=>!document.querySelector('#pptDialog').open,null,{timeout:60000});
  await page.waitForFunction(id=>YebaeonSongbook.state().groups.some(g=>g.includes(id))&&!YebaeonPlaylists.state().dirty&&!YebaeonPlaylists.state().busy,lyrics.id,{timeout:20000});
  const made=await page.evaluate(()=>YebaeonPlaylists.items()[0].document);
  assert.equal(await page.evaluate(()=>YebaeonPlaylists.items().length),orderBefore,'순서 맨 아래에 한 번 더 붙지 않는다');
  assert.equal(made.category,'악보찬양');assert.equal(made.name.replace(/\.pro6$/,''),'합성 새 노래 제목 (악보)');
  assert.deepEqual(await page.evaluate(id=>YebaeonSongbook.state().groups.find(g=>g.includes(id)),lyrics.id),[lyrics.id,made.id]);
  // 2) 악보 마스터의 예배온용 주소: 악보 마스터 쪽이 Studio를 ?from=akbo 로 열고, 준비됐다는 답을 받은 뒤 PPTX를 보낸다
  const [opener]=await Promise.all([page.context().waitForEvent('page'),page.evaluate(u=>{window.open(u,'_blank');},fakeOrigin+'/opener')]);await opener.waitForLoadState();
  const [tab]=await Promise.all([page.context().waitForEvent('page'),opener.evaluate(u=>window.openYeb(u),origin+'/?from=akbo&akbo='+encodeURIComponent(fakeOrigin))]);
  tab.on('pageerror',e=>errors.push(e.message));
  await opener.waitForFunction(()=>window.got.some(m=>m.type==='yebaeon-ready'),null,{timeout:20000});
  assert.equal(await opener.evaluate(()=>window.got.find(m=>m.type==='yebaeon-ready').origin),origin);
  assert.equal(new URL(tab.url()).search,'','받은 뒤 주소에서 from=akbo를 지운다');
  await opener.evaluate(([b64,o])=>window.sendPptx(b64,'곧장 만든 노래',o),[pptx,origin]);
  await tab.locator('#pptDialog[open]').waitFor({timeout:30000});
  await tab.waitForFunction(()=>!YebaeonPPTImport.state().busy&&YebaeonPPTImport.state().outputs.length===2,null,{timeout:60000});
  await opener.waitForFunction(()=>window.got.some(m=>m.type==='yebaeon-got'),null,{timeout:10000});
  assert.equal(await tab.locator('#pptName').inputValue(),'곧장 만든 노래 (악보)');
  assert.equal(await tab.locator('#pptCategory').inputValue(),'악보찬양');
  assert.equal(await tab.locator('#pptConversion input:checked').inputValue(),'auto');
  assert.equal(await tab.locator('#pptAppend').isChecked(),false,'악보 마스터가 연 탭도 맨 아래에도 추가는 끈 채');
  assert.equal(await tab.locator('#pptPair').isVisible(),true,'짝 찬양 줄에서 짝을 고를 수 있다');
  // 입장 전 탭: 받아 두었다가 입장하면 가져오기 창을 연다
  const guest=await browser.newContext({viewport:{width:1280,height:900}});const gp=await guest.newPage();await gp.goto(fakeOrigin+'/opener');
  const [gtab]=await Promise.all([guest.waitForEvent('page'),gp.evaluate(u=>window.openYeb(u),origin+'/?from=akbo&akbo='+encodeURIComponent(fakeOrigin))]);
  gtab.on('pageerror',e=>errors.push(e.message));
  await gp.waitForFunction(()=>window.got.some(m=>m.type==='yebaeon-ready'),null,{timeout:20000});
  await gtab.locator('#entryDialog[open]').waitFor({timeout:20000});
  await gp.evaluate(([b64,o])=>window.sendPptx(b64,'입장 전 노래',o),[pptx,origin]);
  await gtab.waitForTimeout(800);assert.equal(await gtab.evaluate(()=>document.querySelector('#pptDialog').open),false,'입장 전에는 열지 않는다');
  await gtab.locator('#entryName').fill('악보 시험');await gtab.locator('#entryPassword').fill('browser-only');await gtab.locator('#entrySubmit').click();
  await gtab.locator('#pptDialog[open]').waitFor({timeout:30000});
  await gtab.waitForFunction(()=>!YebaeonPPTImport.state().busy&&YebaeonPPTImport.state().outputs.length===2,null,{timeout:60000});
  assert.equal(await gtab.locator('#pptName').inputValue(),'입장 전 노래 (악보)');
  await gp.waitForFunction(()=>window.got.some(m=>m.type==='yebaeon-got'),null,{timeout:10000});
  await guest.close();
  assert.deepEqual(errors,[]);console.log('Akbo-master flow passed: need dialog opens akbomaster tab with from/yo, hello carries the song title, foreign messages ignored, received PPTX opens PPT import as score with pair, ack sent, document saved and paired; akbomaster-opened Studio tab sends ready, takes the PPTX into PPT import as score (held until entry when not signed in), acks');
 }finally{await browser.close();await new Promise(r=>server.close(r));await new Promise(r=>fake.close(r));await mf.dispose();}
})().catch(e=>{console.error(e);process.exitCode=1;});
