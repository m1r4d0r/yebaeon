import test from 'node:test';
import assert from 'node:assert/strict';
import {build} from 'esbuild';
import {Miniflare,convertV4MiniflareOptions} from 'miniflare';
import {createHash,randomBytes} from 'node:crypto';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';
// Claude 연결(MCP): 등록 → 허락 창 → 열쇠 → 도구. 로컬 Worker 모사만 쓴다. 운영 D1에는 가지 않는다.
const origin='https://example.test',redirect='https://claude.example/callback';
const pp6={window:{},atob,btoa,TextDecoder,TextEncoder,Uint8Array};vm.createContext(pp6);vm.runInContext(readFileSync('web-editor/pp6.js','utf8'),pp6);
const box=text=>`<RVTextElement displayName="본문"><NSString rvXMLIvarName="RTFData">${pp6.window.PP6.textRTF(text,{font:'NanumGothic',size:60,color:'#ffffff',align:'center',bold:true})}</NSString></RVTextElement>`;
const docXML=(...slides)=>`<?xml version="1.0"?><RVPresentationDocument width="1920" height="1080"><array rvXMLIvarName="groups"><RVSlideGrouping name="1절"><array rvXMLIvarName="slides">${slides.map((s,i)=>`<RVDisplaySlide label="${i}"><array rvXMLIvarName="displayElements">${box(s)}</array></RVDisplaySlide>`).join('')}</array></RVSlideGrouping></array></RVPresentationDocument>`;
const b64url=b=>Buffer.from(b).toString('base64url');

async function fixture(t){
 const bundle=await build({entryPoints:['cloudflare/worker.mjs'],bundle:true,write:false,format:'esm',platform:'browser',external:['cloudflare:*']});
 const mf=new Miniflare(convertV4MiniflareOptions({modules:true,script:bundle.outputFiles[0].text,compatibilityDate:'2026-09-28',bindings:{SITE_PASSWORD:'mcp-test',ADMIN_PASSWORD:'admin-secret-1'},d1Databases:['DB'],r2Buckets:['FILES'],cf:false}));t.after(()=>mf.dispose());
 const read=async(r,status=200)=>{const text=await r.text();assert.equal(r.status,status,`${r.status} ${text}`);return text?JSON.parse(text):null;};
 const login=await mf.dispatchFetch(origin+'/api/session',{method:'POST',body:JSON.stringify({name:'관리자',password:'mcp-test'}),headers:{'Content-Type':'application/json',Origin:origin}});await read(login);
 let cookie=login.headers.get('Set-Cookie').split(';')[0];
 const call=(path,method='GET',body,headers={})=>mf.dispatchFetch(origin+'/api'+path,{method,body,headers:{'Content-Type':'application/json',Cookie:cookie,Origin:origin,...headers}});
 const r=await call('/admin','POST',JSON.stringify({password:'admin-secret-1'}));await read(r);cookie+='; '+r.headers.get('Set-Cookie').split(';')[0];
 return {mf,read,call,db:await mf.getD1Database('DB')};
}

// Claude 앱이 하는 연결: 등록, 허락 창, 코드 교환.
async function connect(mf,{scopes=['library','remote'],password='admin-secret-1',author='Claude(지은)'}={}){
 const reg=await mf.dispatchFetch(origin+'/oauth/register',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({client_name:'Claude',redirect_uris:[redirect],token_endpoint_auth_method:'none',grant_types:['authorization_code','refresh_token'],response_types:['code']})});
 assert.equal(reg.status,201,await reg.clone().text());const client=await reg.json();
 const verifier=b64url(randomBytes(32)),challenge=b64url(createHash('sha256').update(verifier).digest());
 const q=new URLSearchParams({response_type:'code',client_id:client.client_id,redirect_uri:redirect,scope:'read library remote remote_files',state:'s1',code_challenge:challenge,code_challenge_method:'S256',resource:origin+'/mcp'});
 const url=origin+'/connect?'+q;
 const openPage=async()=>{const p=await mf.dispatchFetch(url);const html=await p.text();assert.equal(p.status,200,html);return {html,cookie:(p.headers.getSetCookie?.()||[p.headers.get('Set-Cookie')]).map(c=>c.split(';')[0]).join('; '),handle:/name="handle" value="([^"]+)"/.exec(html)[1],csp:p.headers.get('Content-Security-Policy')};};
 const submit=(page,fields)=>{const body=new URLSearchParams({handle:page.handle,...fields});for(const s of scopes)body.append('scope',s);return mf.dispatchFetch(url,{method:'POST',redirect:'manual',body,headers:{'Content-Type':'application/x-www-form-urlencoded',Cookie:page.cookie,Origin:origin}});};
 let page=await openPage();
 if(password!=='admin-secret-1'){const wrong=await submit(page,{password,author,decision:'approve'});return {wrong,html:await wrong.text()};}
 const done=await submit(page,{password,author,decision:'approve'});
 assert.equal(done.status,302,await done.clone().text());const back=new URL(done.headers.get('Location'));
 assert.equal(back.origin+back.pathname,redirect);assert.equal(back.searchParams.get('state'),'s1');
 const tok=await mf.dispatchFetch(origin+'/oauth/token',{method:'POST',headers:{'Content-Type':'application/x-www-form-urlencoded'},body:new URLSearchParams({grant_type:'authorization_code',code:back.searchParams.get('code'),redirect_uri:redirect,client_id:client.client_id,code_verifier:verifier,resource:origin+'/mcp'})});
 assert.equal(tok.status,200,await tok.clone().text());const token=await tok.json();
 let id=0;
 const rpc=async(method,params)=>{const r=await mf.dispatchFetch(origin+'/mcp',{method:'POST',headers:{'Content-Type':'application/json',Accept:'application/json, text/event-stream',Authorization:'Bearer '+token.access_token},body:JSON.stringify({jsonrpc:'2.0',id:++id,method,params})});const text=await r.text();assert.equal(r.status,200,text);return JSON.parse(text);};
 const tool=async(name,args={})=>{const r=(await rpc('tools/call',{name,arguments:args})).result;return {text:r.content[0].text,error:!!r.isError};};
 return {client,token,rpc,tool,page};
}

test('connect: wrong admin password re-renders the page; approval gives a key scoped to the boxes ticked',{timeout:90000},async t=>{
 const {mf,read}=await fixture(t);
 assert.equal((await mf.dispatchFetch(origin+'/mcp',{method:'POST',body:'{}'})).status,401,'no key, no MCP');
 const meta=await read(await mf.dispatchFetch(origin+'/.well-known/oauth-protected-resource/mcp'));assert.equal(meta.resource,origin+'/mcp');
 const {wrong,html}=await connect(mf,{password:'nope'});
 assert.equal(wrong.status,400);assert.match(html,/비밀번호/);assert.match(html,/name="handle"/);
 const {page,rpc,token}=await connect(mf,{scopes:['library']});
 assert.match(page.html,/Claude/);assert.match(page.csp,/frame-ancestors 'none'/);assert.doesNotMatch(page.csp,/form-action/);
 assert.deepEqual(token.scope.split(' ').sort(),['library','read']);
 const init=await rpc('initialize',{protocolVersion:'2025-06-18',capabilities:{},clientInfo:{name:'t',version:'1'}});
 assert.equal(init.result.protocolVersion,'2025-06-18');assert.equal(init.result.serverInfo.name,'yebaeon');
 const names=(await rpc('tools/list')).result.tools.map(t=>t.name);
 assert.ok(names.includes('yebaeon_edit_document_text'));assert.ok(!names.includes('yebaeon_remote_command'),'remote not granted');
 const r=await mf.dispatchFetch(origin+'/mcp',{method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer '+token.access_token},body:JSON.stringify({jsonrpc:'2.0',method:'notifications/initialized'})});
 assert.equal(r.status,202);
});

test('documents: search, read, edit text with version check, trash guard, state change; writes are recorded under the connection name',{timeout:90000},async t=>{
 const {mf,read,call,db}=await fixture(t);
 const song=(await read(await call('/documents?path='+encodeURIComponent('찬양/주님의 사랑.pro6'),'POST',docXML('주님의 사랑\n넘치네','주님 찬양'),{'Content-Type':'application/xml'}),201)).document;
 const {tool}=await connect(mf);
 const found=await tool('yebaeon_search_documents',{query:'사랑'});assert.match(found.text,/찬양\/주님의 사랑\.pro6 · v1/);assert.match(found.text,new RegExp(song.id));
 const opened=await tool('yebaeon_read_document',{id:song.id});assert.match(opened.text,/\[0\] 주님의 사랑/);assert.match(opened.text,/\[1\] 주님 찬양/);
 // 다른 버전을 기준으로 고치면 저장하지 않는다.
 assert.match((await tool('yebaeon_edit_document_text',{id:song.id,baseVersion:9,boxes:[{index:1,text:'x'}]})).text,/v1입니다/);
 assert.ok((await tool('yebaeon_edit_document_text',{id:song.id,baseVersion:1,boxes:[{index:9,text:'x'}]})).error);
 const edited=await tool('yebaeon_edit_document_text',{id:song.id,baseVersion:1,boxes:[{index:1,text:'바뀐 글'}],replace:[{find:'주님',replace:'하나님'}]});
 assert.ok(!edited.error,edited.text);assert.match(edited.text,/v2로 저장했습니다\(Claude\(지은\)\)/);
 const after=(await read(await call('/documents/'+song.id))).document;assert.equal(after.version,2);assert.equal(after.updatedBy,'Claude(지은)');
 assert.match((await tool('yebaeon_read_document',{id:song.id})).text,/\[0\] 하나님의 사랑[\s\S]*\[1\] 바뀐 글/);
 assert.match((await tool('yebaeon_read_document',{id:song.id,version:1})).text,/\[0\] 주님의 사랑/);
 // 예배 순서에 든 문서는 휴지통에 넣지 않는다. 순서에 없으면 옮기고 꺼낸다.
 const listXML=`<RVPlaylistDocument><RVPlaylistNode UUID="ROOT"><array rvXMLIvarName="children"><RVPlaylistNode UUID="A" displayName="주일 1부"><array rvXMLIvarName="children"><RVDocumentCue UUID="c1" displayName="주님의 사랑" filePath="~/Documents/ProPresenter6/찬양/주님의 사랑.pro6" selectedArrangementID="" enabled="1"/></array></RVPlaylistNode></array></RVPlaylistNode><array rvXMLIvarName="deletions"/></RVPlaylistDocument>`;
 const library=(await read(await call('/playlists?path=예배.pro6pl','POST',listXML,{'Content-Type':'application/xml'}),201)).library;
 const lists=await tool('yebaeon_list_playlists');assert.match(lists.text,/주일 1부 · 항목 1개 · node A/);assert.match(lists.text,new RegExp(library.id));
 const plan=await tool('yebaeon_playlist_plan',{libraryId:library.id,node:'A'});assert.ok(!plan.error,plan.text);assert.match(plan.text,/1\. 주님의 사랑/);assert.match(plan.text,new RegExp(song.id));
 const guard=await tool('yebaeon_set_document_state',{id:song.id,action:'trash'});assert.ok(guard.error);assert.match(guard.text,/주일 1부/);
 assert.match((await tool('yebaeon_set_document_state',{id:song.id,action:'archive'})).text,/바꿨습니다/);
 assert.match((await tool('yebaeon_set_document_state',{id:song.id,action:'unarchive'})).text,/바꿨습니다/);
 // 잘못된 입력, 모르는 도구.
 assert.ok((await tool('yebaeon_read_document',{id:'nope'})).error);
 assert.ok((await tool('yebaeon_read_document',{id:song.id,extra:1})).error);
 assert.ok((await tool('yebaeon_empty_trash')).error);
 const limits=await db.prepare("SELECT attempts FROM yebaeon_login_limits WHERE key LIKE 'mcp-write:%'").first();assert.equal(limits.attempts,6);
});

test('closed: the connection cannot reach trash emptying, orphans, categories or admin routes through the internal API',{timeout:90000},async t=>{
 const {mf}=await fixture(t);
 const {tool,rpc}=await connect(mf,{scopes:['library','remote','remote_files']});
 const names=(await rpc('tools/list')).result.tools.map(t=>t.name);
 for(const n of names)assert.doesNotMatch(n,/trash_empty|orphan|categor|empty/);
 // 원격 명령은 Mac이 지원 시간을 열지 않으면 서버가 거절한다(장치 없음 포함).
 assert.match((await tool('yebaeon_remote_command',{action:'check'})).text,/교회 Mac이 없습니다/);
});

test('revisions: list, read with diff, adopt into a new document version, dismiss',{timeout:90000},async t=>{
 const {mf,read,call}=await fixture(t);
 const d=(await read(await call('/documents?path=기도.pro6','POST',docXML('서버 글','같은 글'),{'Content-Type':'application/xml'}),201)).document;
 const post=text=>call(`/sync/revisions?kind=doc&id=${d.id}&baseVersion=1&reason=both-changed`,'POST',docXML(text,'같은 글'),{'Content-Type':'application/xml'});
 const a=(await read(await post('Mac 글'),201)).revision,b=(await read(await post('또 다른 글'),201)).revision;
 const {tool}=await connect(mf,{scopes:['library']});
 const listed=await tool('yebaeon_list_revisions');assert.match(listed.text,/열린 보관본 2개/);assert.match(listed.text,new RegExp(a.id));
 const shown=await tool('yebaeon_read_revision',{id:a.id});assert.match(shown.text,/다른 글상자 1개/);assert.match(shown.text,/서버: 서버 글\n\s+보관본: Mac 글/);
 assert.ok((await tool('yebaeon_resolve_revision',{id:a.id,resolution:'adopted'})).error,'adopt needs baseVersion');
 assert.match((await tool('yebaeon_resolve_revision',{id:a.id,resolution:'adopted',baseVersion:1})).text,/v2로 저장/);
 assert.match((await tool('yebaeon_read_document',{id:d.id})).text,/\[0\] Mac 글/);
 assert.match((await tool('yebaeon_resolve_revision',{id:b.id,resolution:'dismissed'})).text,/버림/);
 assert.equal((await read(await call('/sync/revisions'))).revisions.length,0);
 assert.ok((await tool('yebaeon_resolve_revision',{id:b.id,resolution:'dismissed'})).error);
});

test('remote: commands need the remote scope, Mac file overwrite needs remote_files, the support window still rules',{timeout:90000},async t=>{
 const {mf,read,call}=await fixture(t);
 const issued=await read(await call('/sync/devices','POST',JSON.stringify({name:'교회 Mac'})),201);
 const device=(path,method='GET',body)=>mf.dispatchFetch(origin+'/api'+path,{method,body,headers:{'Content-Type':'application/json',Origin:origin,Authorization:'Bearer '+issued.token}});
 const basic=await connect(mf,{scopes:['remote']});
 assert.match((await basic.tool('yebaeon_remote_command',{action:'check'})).text,/지원|support/);
 await read(await device(`/sync/devices/${issued.device.id}/support`,'POST',JSON.stringify({minutes:30})));
 assert.match((await basic.tool('yebaeon_remote_command',{action:'check'})).text,/명령을 남겼습니다: check/);
 assert.match((await basic.tool('yebaeon_remote_command',{action:'organizer',args:{path:'찬양/a.pro6',do:'trash'}})).text,/명령을 남겼습니다/);
 const refused=await basic.tool('yebaeon_remote_command',{action:'organizer',args:{path:'찬양/a.pro6',do:'trashMac'}});assert.ok(refused.error);assert.match(refused.text,/덮기·지우기/);
 assert.ok((await basic.tool('yebaeon_remote_command',{action:'undo'})).error);
 const full=await connect(mf,{scopes:['remote','remote_files']});
 assert.match((await full.tool('yebaeon_remote_command',{action:'organizer',args:{path:'찬양/a.pro6',do:'trashMac'}})).text,/명령을 남겼습니다/);
 const log=await basic.tool('yebaeon_remote_log');assert.match(log.text,/까지 열림/);assert.match(log.text,/trashMac/);assert.match(log.text,/Claude\(지은\)/);
 const library=await connect(mf,{scopes:['library']});
 assert.ok(!(await library.rpc('tools/list')).result.tools.some(t=>t.name==='yebaeon_remote_command'));
});

test('limit and revoke: 30 writes an hour per connection; Studio admin lists and revokes connections',{timeout:120000},async t=>{
 const {mf,read,call,db}=await fixture(t);
 const d=(await read(await call('/documents?path=광고.pro6','POST',docXML('광고'),{'Content-Type':'application/xml'}),201)).document;
 const {tool,client}=await connect(mf);
 await db.prepare("INSERT INTO yebaeon_login_limits(key,attempts,window_start) VALUES (?,30,?)").bind('mcp-write:'+client.client_id,Math.floor(Date.now()/3600000)*3600).run();
 const over=await tool('yebaeon_set_document_state',{id:d.id,action:'archive'});assert.ok(over.error);assert.match(over.text,/30번까지/);
 assert.ok(!(await tool('yebaeon_search_documents',{})).error,'reads are not counted');
 const list=await read(await call('/admin/connections'));assert.equal(list.connections.length,1);
 assert.equal(list.connections[0].author,'Claude(지은)');assert.deepEqual(list.connections[0].scope.sort(),['library','read','remote']);
 const login=await mf.dispatchFetch(origin+'/api/session',{method:'POST',body:JSON.stringify({name:'방문',password:'mcp-test'}),headers:{'Content-Type':'application/json',Origin:origin}});
 assert.equal((await mf.dispatchFetch(origin+'/api/admin/connections',{headers:{Cookie:login.headers.get('Set-Cookie').split(';')[0]}})).status,403,'needs the admin check');
 await read(await call('/admin/connections','DELETE',JSON.stringify({id:list.connections[0].id})));
 assert.equal((await read(await call('/admin/connections'))).connections.length,0);
 const after=await mf.dispatchFetch(origin+'/mcp',{method:'POST',headers:{'Content-Type':'application/json',Authorization:'Bearer x'},body:'{}'});assert.equal(after.status,401);
});
