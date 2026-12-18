import test from 'node:test';
import assert from 'node:assert/strict';
import {randomUUID,createHash} from 'node:crypto';
import {build} from 'esbuild';
import {Miniflare,convertV4MiniflareOptions} from 'miniflare';
import {measuredDB} from '../cloudflare/db-cost.mjs';
import {batchesRoute,listText,appendList,LIMITS} from '../cloudflare/sync-batches.mjs';
import {requireSession} from '../cloudflare/auth.mjs';
// 일괄 작업 묶음. 로컬 Worker 모사(Miniflare)와 합성 자료만 쓴다. 운영 D1·R2에는 가지 않는다.
const origin='https://example.test',ROOT='/Users/Shared/Renewed Vision Media/';
const doc=text=>`<RVPresentationDocument lastDateUsed="2026-10-01T00:00:00Z"><RVTextElement><NSString rvXMLIvarName="RTFData">${Buffer.from('{\\rtf1 '+text+'}').toString('base64')}</NSString></RVTextElement></RVPresentationDocument>`;
const sha=s=>createHash('sha256').update(s).digest('hex');
async function fixture(t){
 const bundle=await build({entryPoints:['cloudflare/worker.mjs'],bundle:true,write:false,format:'esm',platform:'browser',external:['cloudflare:*']});
 const bindings={SITE_PASSWORD:'batch-test',ADMIN_PASSWORD:'batch-admin-1'};
 const mf=new Miniflare(convertV4MiniflareOptions({modules:true,script:bundle.outputFiles[0].text,compatibilityDate:'2026-09-28',bindings,d1Databases:['DB'],r2Buckets:['FILES'],cf:false}));t.after(()=>mf.dispose());
 let cookie='';
 const call=(path,method='GET',body,headers={})=>mf.dispatchFetch(origin+'/api'+path,{method,body:typeof body==='string'||body===undefined?body:JSON.stringify(body),headers:{'Content-Type':'application/json',Cookie:cookie,Origin:origin,...headers}});
 const read=async(r,status=200)=>{const text=await r.text();assert.equal(r.status,status,`${r.status} ${text}`);return text?JSON.parse(text):null;};
 const login=await call('/session','POST',{name:'집 PC',password:'batch-test'});await read(login);cookie=login.headers.get('Set-Cookie').split(';')[0];
 const admin=async()=>{const r=await call('/admin','POST',{password:'batch-admin-1'});await read(r);cookie+='; '+r.headers.get('Set-Cookie').split(';')[0];};
 const db=await mf.getD1Database('DB'),bucket=await mf.getR2Bucket('FILES');
 // 경로표에 그림 한 줄(바이트가 서버에 있다는 뜻). 묶음 검사는 경로표만 본다.
 const image=async(name,state='active')=>{const path=ROOT+name,s=sha(name);await db.prepare("INSERT INTO yebaeon_media_paths(path,sha256,size,state,updated_at,updated_by) VALUES (?,?,?,?,'2026-11-27T00:00:00Z','시험')").bind(path,s,1000+name.length,state).run();return {path,sha256:s};};
 return {mf,call,read,admin,db,bucket,image,cookie:()=>cookie,bindings};
}

test('batches: create, reject, append with If-Match, device GET/304, log lines, applied reports, targets, reverts',{timeout:120000},async t=>{
 const {call,read,admin,db,bucket,image}=await fixture(t);
 const post=async(path,text)=>(await read(await call('/documents?path='+encodeURIComponent(path),'POST',doc(text)),201)).document;
 let d1=await post('악보찬양/주님.pro6','하나');d1=(await read(await call('/documents/'+d1.id,'PUT',doc('둘'),{'If-Match':`"${d1.version}"`}))).document;
 const d2=await post('악보찬양/버린 곡.pro6','셋');await read(await call(`/documents/${d2.id}/state`,'POST',{action:'trash'}));
 const d3=await post('악보찬양/다른 곡.pro6','넷');
 const img1=await image('ImportedImages/주님/Slide1.png'),img2=await image('Images/배경.jpg'),img3=await image('YebaeOn/버린.png','trashed');
 const body={name:'악보찬양 스테이지 cue',docs:[{id:d1.id,version:1},{id:d1.id,version:2},{id:d2.id,version:1},{id:d3.id,version:9},{id:randomUUID(),version:1},{id:'x',version:1}],
  images:[img1,{path:'/Users/me/Desktop/a.png',sha256:img1.sha256},{path:ROOT+'Images/없음.png',sha256:sha('없음')},{path:img2.path,sha256:sha('다름')},img3]};

 // 관리자 아님 403
 assert.equal((await call('/sync/batches','POST',body)).status,403);
 assert.equal((await call('/sync/batches')).status,403);
 await admin();
 const created=await read(await call('/sync/batches','POST',body),201);
 const batch=created.batch;
 assert.deepEqual(created.accepted,{docs:1,images:1});
 assert.deepEqual(created.rejected.map(r=>[r.kind,r.reason]).sort(),[['doc','invalid'],['doc','no_version'],['doc','not_active'],['doc','not_found'],['image','not_active'],['image','not_registered'],['image','outside'],['image','sha_mismatch']].sort());
 assert.equal(batch.version,1);assert.equal(batch.docs,1);assert.equal(batch.images,1);assert.equal(batch.overwriteCollisions,true);assert.equal(batch.bytes,d1.size+1000+'ImportedImages/주님/Slide1.png'.length);
 // 받을 것이 없으면 만들지 않는다
 assert.equal((await call('/sync/batches','POST',{name:'빈 묶음',docs:[{id:d2.id,version:1}]})).status,400);
 assert.equal((await call('/sync/batches','POST',{name:'',docs:[{id:d1.id,version:2}]})).status,400);
 assert.equal((await call('/sync/batches','POST',{name:'너무 많음',docs:Array.from({length:LIMITS.docs+1},()=>({id:d1.id,version:2}))})).status,413);

 // 목록 파일: 정해진 모양, D1에는 항목 행이 없다
 let r=await call('/sync/batches/'+batch.id);assert.equal(r.status,200);assert.equal(r.headers.get('ETag'),'"1"');
 const list=await r.json();
 assert.deepEqual(list,{id:batch.id,name:'악보찬양 스테이지 cue',version:1,overwriteCollisions:true,reverts:null,docs:[{id:d1.id,path:'악보찬양/주님.pro6',version:2,sha256:d1.sha256,size:d1.size}],images:[{path:img1.path,sha256:img1.sha256,size:1000+'ImportedImages/주님/Slide1.png'.length}]});
 assert.ok(await bucket.head(`sync/batches/${batch.id}.json`));

 // 일지 batch 한 줄
 let log=(await read(await call('/sync/changes?since=0'))).changes.filter(c=>c.kind==='batch');
 assert.deepEqual(log.map(c=>[c.entity,c.action,c.version,c.name]),[[batch.id,'created',1,'악보찬양 스테이지 cue']]);

 // 장치 열쇠: 목록 GET과 304. 만들기·전체 목록·대상은 못 한다.
 const device=await read(await call('/sync/devices','POST',{name:'교회 Mac'}),201),other=await read(await call('/sync/devices','POST',{name:'예비 Mac'}),201);
 const bearer={Authorization:'Bearer '+device.token,Cookie:''};
 r=await call('/sync/batches/'+batch.id,'GET',undefined,bearer);assert.equal(r.status,200);assert.equal((await r.json()).version,1);
 r=await call('/sync/batches/'+batch.id,'GET',undefined,{...bearer,'If-None-Match':'"1"'});assert.equal(r.status,304);assert.equal(r.headers.get('ETag'),'"1"');
 assert.equal((await call('/sync/batches','POST',body,bearer)).status,403);
 assert.equal((await call('/sync/batches','GET',undefined,bearer)).status,403);
 assert.equal((await call('/sync/batches/targets?category=악보찬양','GET',undefined,bearer)).status,403);
 assert.equal((await call('/sync/batches/'+randomUUID(),'GET',undefined,bearer)).status,404);

 // 덧붙이기: If-Match 없음 428, 다르면 409. 같은 문서는 version이 더 큰 쪽으로, 작은 버전은 그대로.
 d1=(await read(await call('/documents/'+d1.id,'PUT',doc('다섯'),{'If-Match':`"${d1.version}"`}))).document;
 const more={docs:[{id:d1.id,version:1},{id:d1.id,version:3},{id:d3.id,version:1}],images:[img2]};
 assert.equal((await call(`/sync/batches/${batch.id}/append`,'POST',more)).status,428);
 const stale=await call(`/sync/batches/${batch.id}/append`,'POST',more,{'If-Match':'"0"'});assert.equal(stale.status,409);assert.equal((await stale.json()).version,1);
 const appended=await read(await call(`/sync/batches/${batch.id}/append`,'POST',more,{'If-Match':'"1"'}));
 assert.equal(appended.batch.version,2);assert.equal(appended.batch.docs,2);assert.equal(appended.batch.images,2);assert.equal(appended.changed,3);
 const list2=await (await call('/sync/batches/'+batch.id)).json();
 assert.deepEqual(list2.docs.map(d=>[d.path,d.version]),[['악보찬양/주님.pro6',3],['악보찬양/다른 곡.pro6',1]]);
 assert.deepEqual(list2.images.map(i=>i.path),[img1.path,img2.path]);assert.equal(list2.version,2);
 assert.equal(appended.batch.bytes,list2.docs.reduce((n,d)=>n+d.size,0)+list2.images.reduce((n,i)=>n+i.size,0),'total bytes follow replaced versions');
 // 다시 같은 것: 바뀐 것 없음, 버전·일지 그대로
 const same=await read(await call(`/sync/batches/${batch.id}/append`,'POST',{docs:more.docs},{'If-Match':'"2"'}));assert.equal(same.unchanged,true);assert.equal(same.batch.version,2);
 r=await call('/sync/batches/'+batch.id,'GET',undefined,{...bearer,'If-None-Match':'"1"'});assert.equal(r.status,200,'a new list version is sent again');
 log=(await read(await call('/sync/changes?since=0'))).changes.filter(c=>c.kind==='batch');
 assert.deepEqual(log.map(c=>[c.action,c.version]),[['created',1],['appended',2]]);

 // 적용 보고: 묶음별 목록 버전·적용·건너뜀. 장치 줄에 같이 쓴다.
 const head=(await read(await call('/sync/changes?since=0&limit=0'))).head;
 const macs=async()=>(await read(await call('/sync/batches'))).batches.find(b=>b.id===batch.id).macs;
 assert.deepEqual((await macs()).map(m=>[m.device,m.state]),[['교회 Mac','waiting'],['예비 Mac','waiting']]);
 const report=batches=>call(`/sync/devices/${device.device.id}/applied`,'POST',{seq:head,pending:[],receivedReports:true,batches},bearer);
 await read(await report([{id:batch.id,version:1,applied:2,skipped:0}]));
 assert.deepEqual((await macs())[0],{device:'교회 Mac',state:'partial',version:1,applied:2,skipped:0,at:(await macs())[0].at});
 await read(await report([{id:batch.id,version:2,applied:4,skipped:1}]));assert.equal((await macs())[0].state,'partial','skipped items keep it partial');
 await read(await report([{id:batch.id,version:2,applied:4,skipped:0}]));assert.equal((await macs())[0].state,'applied');
 await read(await report([{id:batch.id,version:1,applied:1,skipped:0}]));assert.equal((await macs())[0].version,2,'an older late report does not go back');
 await read(await call(`/sync/devices/${device.device.id}/applied`,'POST',{seq:head,pending:[],receivedReports:true},bearer));assert.equal((await macs())[0].state,'applied','a report without batches keeps them');
 assert.equal((await report([{id:'x',version:1,applied:0,skipped:0}])).status,400);
 assert.equal((await macs())[1].state,'waiting');
 assert.equal(other.device.name,'예비 Mac');

 // 옛 빌드의 커서 기준 받기 줄은 batch 줄을 세지 않는다
 await db.prepare("UPDATE yebaeon_sync_devices SET applied_seq=0 WHERE id=?").bind(other.device.id).run();
 await read(await call(`/sync/devices/${other.device.id}/applied`,'POST',{seq:head,pending:[]},{Authorization:'Bearer '+other.token,Cookie:''}));
 const event=await db.prepare("SELECT summary FROM yebaeon_sync_events WHERE device_id=? ORDER BY seq DESC LIMIT 1").bind(other.device.id).first();
 assert.ok(!JSON.parse(event.summary).names.includes('악보찬양 스테이지 cue'));

 // 대상: 카테고리의 사용 중 문서만
 await db.prepare("UPDATE yebaeon_documents SET category='악보찬양'").run();
 const targets=await read(await call('/sync/batches/targets?category='+encodeURIComponent('악보찬양')));
 assert.deepEqual(targets.documents.map(d=>d.path),['악보찬양/다른 곡.pro6','악보찬양/주님.pro6']);assert.equal(targets.documents[1].version,3);

 // 되돌림 묶음
 assert.equal((await call('/sync/batches','POST',{name:'되돌림',reverts:randomUUID(),docs:[{id:d1.id,version:3}]})).status,400);
 const revert=await read(await call('/sync/batches','POST',{name:'되돌림',reverts:batch.id,overwriteCollisions:false,docs:[{id:d1.id,version:3}]}),201);
 assert.equal(revert.batch.reverts,batch.id);assert.equal(revert.batch.overwriteCollisions,false);
 assert.equal((await (await call('/sync/batches/'+revert.batch.id)).json()).overwriteCollisions,false);
 assert.deepEqual((await read(await call('/sync/batches'))).batches.map(b=>b.name),['되돌림','악보찬양 스테이지 cue']);
});

test('batch list file: append rewrites only the head and the docs block',()=>{
 const id=randomUUID(),docs=Array.from({length:3},(_,i)=>({id:randomUUID(),path:`a/곡 "${i}",\n.pro6`,version:1,sha256:sha('d'+i),size:10}));
 const img={path:ROOT+'Images/a,"b".png',sha256:sha('i'),size:5};
 const first=listText({id,name:'이름 '.repeat(20),version:1,overwriteCollisions:true},[img],docs);assert.equal(first.delta,35);
 const parsed=JSON.parse(first.text);assert.equal(parsed.docs.length,3);assert.equal(parsed.images[0].path,img.path);
 const bytes=new TextEncoder().encode(first.text);
 const r=appendList(bytes,{id,name:'이름 '.repeat(20),version:2,overwriteCollisions:true},[{...img,sha256:sha('j'),size:7},{path:ROOT+'Images/c.png',sha256:sha('c'),size:4}],[{...docs[1],version:2,size:30},{...docs[0],version:1}]);
 assert.equal(r.delta,20+7+4);assert.equal(r.changed,3);assert.equal(r.addedImages,2);assert.equal(r.addedDocs,0);
 const again=JSON.parse(new TextDecoder().decode(r.bytes));
 assert.equal(again.version,2);assert.deepEqual(again.docs.map(d=>d.version),[1,2,1]);
 assert.deepEqual(again.images.map(i=>[i.path,i.size]),[[img.path,5],[img.path,7],[ROOT+'Images/c.png',4]],'images are appended; the later line for a path wins');
 assert.deepEqual(appendList(r.bytes,{id,name:'x',version:3},[],[{...docs[0],version:1}]),{changed:0});
 const empty=listText({id,name:'빈',version:1},[],[]);assert.deepEqual(JSON.parse(empty.text),{id,name:'빈',version:1,overwriteCollisions:false,reverts:null,images:[],docs:[]});
 const grown=JSON.parse(new TextDecoder().decode(appendList(new TextEncoder().encode(empty.text),{id,name:'빈',version:2},[img],[docs[2]]).bytes));
 assert.deepEqual([grown.images.length,grown.docs.length],[1,1]);
});

test('batch costs: create, append, GET 200/304, applied report (rows read/written per request)',{timeout:180000},async t=>{
 const {call,read,admin,mf,cookie,bindings}=await fixture(t);
 await admin();
 const raw=await mf.getD1Database('DB'),bucket=await mf.getR2Bucket('FILES');
 // 합성 자료: 문서 1,000개(현재 버전 행 포함), 그림 경로 4,000줄
 const now='2026-11-27T00:00:00Z',docs=Array.from({length:1000},(_,i)=>({id:randomUUID(),path:`악보찬양/곡 ${i}.pro6`,sha:sha('doc'+i)}));
 for(let i=0;i<docs.length;i+=100)await raw.batch(docs.slice(i,i+100).flatMap(d=>[raw.prepare("INSERT INTO yebaeon_documents(id,path,created_at,current_version,updated_at,updated_by,sha256,size,write_id,state,category) VALUES (?,?,?,1,?,'시험',?,30000,?,'active','악보찬양')").bind(d.id,d.path,now,now,d.sha,randomUUID()),raw.prepare("INSERT INTO yebaeon_versions(document_id,version,object_key,sha256,size,author,created_at) VALUES (?,1,?,?,30000,'시험',?)").bind(d.id,'documents/'+d.id+'/1',d.sha,now)]));
 const images=Array.from({length:4000},(_,i)=>({path:`${ROOT}ImportedImages/곡 ${i%1000}/Slide${Math.floor(i/1000)+1}.png`,sha256:sha('img'+i)}));
 for(let i=0;i<images.length;i+=500)await raw.prepare("INSERT INTO yebaeon_media_paths(path,sha256,size,state,updated_at,updated_by) SELECT json_extract(value,'$.path'),json_extract(value,'$.sha256'),200000,'active',?,'시험' FROM json_each(?)").bind(now,JSON.stringify(images.slice(i,i+500))).run();
 const device=await read(await call('/sync/devices','POST',{name:'교회 Mac'}),201);
 // 경로 함수를 measuredDB로 직접 불러 요청마다 rows_read·rows_written을 잰다.
 const measure=async(path,{method='GET',body,headers={},asDevice=false}={})=>{
  const db=measuredDB(raw,path),env={...bindings,DB:db,FILES:bucket};
  const request=new Request(origin+'/api'+path,{method,body:body===undefined?undefined:JSON.stringify(body),headers:{'Content-Type':'application/json',Origin:origin,...(asDevice?{Authorization:'Bearer '+device.token}:{Cookie:cookie()}),...headers}});
  const {deviceSession}=await import('../cloudflare/sync2.mjs');const user=await deviceSession(request,env)||await requireSession(request,env);
  const before=db.metrics().reduce((a,m)=>({r:a.r+m.rowsRead,w:a.w+m.rowsWritten}),{r:0,w:0});
  const m=/^\/sync\/batches(?:\/([^/?]+)(?:\/(append))?)?/.exec(path),response=m?await batchesRoute(request,env,user,m[1],m[2]):await (async()=>{const {sync2Route}=await import('../cloudflare/sync2.mjs');const p=path.split('/');return sync2Route(request,env,user,p[2],p[3],p[4]);})();
  const all=db.metrics().reduce((a,q)=>({r:a.r+q.rowsRead,w:a.w+q.rowsWritten,s:a.s+q.calls}),{r:0,w:0,s:0});
  return {status:response.status,rowsRead:all.r-before.r,rowsWritten:all.w-before.w,statements:all.s,body:response.status===304?null:await response.text()};
 };
 const costs={};
 const first=await measure('/sync/batches',{method:'POST',body:{name:'비용 시험',docs:docs.slice(0,LIMITS.docs).map(d=>({id:d.id,version:1})),images:images.slice(0,LIMITS.images)}});
 assert.equal(first.status,201,first.body);costs.create={rowsRead:first.rowsRead,rowsWritten:first.rowsWritten,statements:first.statements};
 const id=JSON.parse(first.body).batch.id;
 const second=await measure(`/sync/batches/${id}/append`,{method:'POST',body:{docs:docs.slice(LIMITS.docs,2*LIMITS.docs).map(d=>({id:d.id,version:1})),images:images.slice(LIMITS.images,2*LIMITS.images)},headers:{'If-Match':'"1"'}});
 assert.equal(second.status,200,second.body);assert.equal(JSON.parse(second.body).batch.version,2);costs.append={rowsRead:second.rowsRead,rowsWritten:second.rowsWritten,statements:second.statements};
 const get=await measure('/sync/batches/'+id,{asDevice:true});assert.equal(get.status,200);assert.equal(JSON.parse(get.body).images.length,2*LIMITS.images);costs.get200={rowsRead:get.rowsRead,rowsWritten:get.rowsWritten};
 const cached=await measure('/sync/batches/'+id,{asDevice:true,headers:{'If-None-Match':'"2"'}});assert.equal(cached.status,304);costs.get304={rowsRead:cached.rowsRead,rowsWritten:cached.rowsWritten};
 const applied=await measure(`/sync/devices/${device.device.id}/applied`,{method:'POST',asDevice:true,body:{seq:0,pending:[],receivedReports:true,batches:[{id,version:2,applied:5000,skipped:0}]}});
 assert.equal(applied.status,200,applied.body);costs.applied={rowsRead:applied.rowsRead,rowsWritten:applied.rowsWritten};
 const list=await measure('/sync/batches');assert.equal(JSON.parse(list.body).batches[0].macs[0].state,'applied');costs.list={rowsRead:list.rowsRead,rowsWritten:list.rowsWritten};
 const targets=await measure('/sync/batches/targets?category='+encodeURIComponent('악보찬양'));assert.equal(JSON.parse(targets.body).documents.length,1000);costs.targets={rowsRead:targets.rowsRead,rowsWritten:targets.rowsWritten};
 console.log('BATCH-COSTS',JSON.stringify(costs));
 // 상한: 만들기·덧붙이기는 항목 수에 비례(항목당 1~2행 읽기), 쓰기는 묶음 줄·일지 몇 줄뿐이다.
 assert.ok(costs.create.rowsWritten<=10&&costs.append.rowsWritten<=10,'no row per item is written');
 assert.ok(costs.get304.rowsRead<=2&&costs.get304.rowsWritten===0);
 assert.ok(costs.applied.rowsWritten<=2,'batch reports ride on the device row update');
});
