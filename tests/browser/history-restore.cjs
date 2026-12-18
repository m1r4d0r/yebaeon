// 저장 이력: 이 탭이 연 버전보다 서버가 앞서 있어도 서버 최신을 기준으로 복원하고, 복원한 버전으로 화면을 다시 연다.
const {chromium}=require('playwright'),{createServer}=require('node:http');
const {readFile,mkdir}=require('node:fs/promises'),{resolve,extname,sep}=require('node:path');
const assert=require('node:assert/strict');
(async()=>{
 const {build}=await import('esbuild'),{Miniflare,convertV4MiniflareOptions}=await import('miniflare');
 const bundled=await build({entryPoints:['cloudflare/worker.mjs'],bundle:true,write:false,format:'esm',platform:'browser',external:['cloudflare:*']});
 const mf=new Miniflare(convertV4MiniflareOptions({modules:true,script:bundled.outputFiles[0].text,compatibilityDate:'2026-09-28',bindings:{SITE_PASSWORD:'browser-only'},d1Databases:['DB'],r2Buckets:['FILES'],cf:false}));
 const root=resolve('web-editor');let origin;
 const server=createServer(async(req,res)=>{try{
  const url=new URL(req.url,origin);
  if(url.pathname.startsWith('/api/')){const parts=[];for await(const part of req)parts.push(part);const response=await mf.dispatchFetch(url,{method:req.method,headers:req.headers,...parts.length?{body:Buffer.concat(parts)}:{}});res.writeHead(response.status,Object.fromEntries(response.headers));res.end(Buffer.from(await response.arrayBuffer()));return;}
  if(url.pathname.startsWith('/resources/')){res.setHeader('Content-Type','application/json');res.end(JSON.stringify(url.pathname.endsWith('catalog.json')?{fonts:[],media:[]} : []));return;}
  const path=resolve(root,'.'+url.pathname.replace(/\/$/,'/index.html'));if(!path.startsWith(root+sep))throw Error('path');
  res.setHeader('Content-Type',({'.html':'text/html','.js':'application/javascript','.css':'text/css','.svg':'image/svg+xml'})[extname(path)]||'application/octet-stream');res.end(await readFile(path));
 }catch(e){res.writeHead(500);res.end(e.message);}});
 await new Promise(r=>server.listen(0,'127.0.0.1',r));origin='http://127.0.0.1:'+server.address().port;
 const browser=await chromium.launch(process.env.CHROMIUM_EXECUTABLE_PATH?{executablePath:process.env.CHROMIUM_EXECUTABLE_PATH,args:['--no-sandbox']}:undefined);
 const page=await browser.newPage({viewport:{width:1440,height:960}}),errors=[];page.on('pageerror',e=>errors.push(e.message));page.on('dialog',d=>d.accept());
 try{
  await page.goto(origin);await page.locator('#entryName').fill('이력 시험');await page.locator('#entryPassword').fill('browser-only');await page.locator('#entrySubmit').click();await page.locator('#entryDialog').waitFor({state:'hidden'});
  // v1을 이 탭에 열어 두고, 다른 곳에서 저장한 것처럼 서버에만 v2를 쓴다.
  const id=await page.evaluate(async()=>{const api=YebaeonCloud.api,xml=t=>YebaeonLibraryActions.blankDocument('예배순서').replace('<RVPresentationDocument ',`<RVPresentationDocument data-test="${t}" `);
   const made=(await(await api('/documents?'+new URLSearchParams({path:'이력 복원 시험.pro6'}),{method:'POST',headers:{'Content-Type':'application/xml','X-YebaeOn-Client':'studio'},body:xml('first')})).json()).document;
   await YebaeonCloud.openDocument(made.id);
   await api('/documents/'+made.id,{method:'PUT',headers:{'Content-Type':'application/xml','If-Match':`"${made.version}"`},body:xml('second')});return made.id;});
  assert.equal(await page.evaluate(()=>YebaeonCloud.linked().version),1);
  const row=n=>page.locator('#historyList .history-row').filter({has:page.locator('.line-title',{hasText:new RegExp(`^버전 ${n}(현재)?$`)})});
  await page.evaluate(()=>document.getElementById('cloudHistory').click());await row(2).waitFor();
  assert.match(await row(2).locator('.line-title').textContent(),/현재/,'current is the server latest, not the version this tab opened');
  assert.match(await page.locator('#historyMessage').textContent(),/이 화면은 버전 1/);
  await row(1).getByRole('button',{name:'복원'}).click();await page.waitForFunction(()=>/버전 3으로 복원/.test(document.getElementById('historyMessage').textContent));
  assert.match(await page.locator('#historyMessage').textContent(),/화면도 이 버전으로 다시 열었습니다/);
  assert.match(await row(3).locator('.line-title').textContent(),/현재/);
  const shown=await page.evaluate(()=>({version:YebaeonCloud.linked().version,test:YebaeonEditor.document().xml.match(/data-test="(\w+)"/)?.[1],dirty:YebaeonEditor.state().dirty}));
  assert.deepEqual(shown,{version:3,test:'first',dirty:false},'the open screen follows the restored version');
  const server=await page.evaluate(async id=>(await(await YebaeonCloud.api(`/documents/${id}/content?version=3`)).text()).match(/data-test="(\w+)"/)?.[1],id);assert.equal(server,'first');
  // 화면에 저장하지 않은 변경이 있으면 복원해도 화면은 그대로 둔다.
  await page.evaluate(()=>YebaeonEditor.markDirty());await row(2).getByRole('button',{name:'복원'}).click();await page.waitForFunction(()=>/버전 4으로 복원/.test(document.getElementById('historyMessage').textContent));
  assert.match(await page.locator('#historyMessage').textContent(),/화면은 그대로 둡니다/);assert.equal(await page.evaluate(()=>YebaeonCloud.linked().version),3);
  await page.screenshot({path:'artifacts/history-restore.png'});assert.deepEqual(errors,[]);console.log('History restore passed: current follows the server, restore from a stale tab, screen reopens, unsaved screen kept');
 }finally{await browser.close();await new Promise(r=>server.close(r));await mf.dispose();}
})().catch(e=>{console.error(e);process.exitCode=1;});
