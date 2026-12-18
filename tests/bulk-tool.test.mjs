import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,writeFile,readFile,rm} from 'node:fs/promises';
import {existsSync} from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {pathToFileURL} from 'node:url';
import {build} from 'esbuild';
import {Miniflare,convertV4MiniflareOptions} from 'miniflare';
import {Client,check,upload,revert} from '../tools/bulk/bulk.mjs';
// PC 일괄 도구: 로컬 Worker 모사(Miniflare)를 HTTP로 띄워 도구가 실제 API를 부른다. 운영 서버에는 가지 않는다.
const doc=(name,note='')=>`<RVPresentationDocument category="악보찬양" notes="${note}" lastDateUsed="2026-10-01T00:00:00Z"><!-- ${name} --></RVPresentationDocument>`;
const png=Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==','base64');

test('bulk tool: check → upload in parts (409 kept aside) → batch create/append → revert',{timeout:180000},async t=>{
 const bundle=await build({entryPoints:['cloudflare/worker.mjs'],bundle:true,write:false,format:'esm',platform:'browser',external:['cloudflare:*']});
 const mf=new Miniflare(convertV4MiniflareOptions({modules:true,script:bundle.outputFiles[0].text,compatibilityDate:'2026-09-28',bindings:{SITE_PASSWORD:'bulk-test',ADMIN_PASSWORD:'bulk-admin-1'},d1Databases:['DB'],r2Buckets:['FILES'],cf:false,port:0}));
 t.after(()=>mf.dispose());
 const server=(await mf.ready).origin;
 const dir=await mkdtemp(path.join(os.tmpdir(),'yebaeon-bulk-'));t.after(()=>rm(dir,{recursive:true,force:true}));
 const settings={server,name:'집 PC 일괄',sitePassword:'bulk-test',adminPassword:'bulk-admin-1',retryDelay:10};
 // 다른 작업자: 문서를 만들고 나중에 하나를 먼저 고친다.
 const other=new Client({...settings,name:'다른 작업자'});await other.login({admin:false});
 const make=async name=>(await other.json('POST','/documents?path='+encodeURIComponent('악보찬양/'+name+'.pro6'),{ok:[201],body:doc(name),headers:{'Content-Type':'application/xml'}})).document;
 const A=await make('가 곡'),B=await make('나 곡'),C=await make('다 곡');
 await other.json('POST','/documents?path='+encodeURIComponent('가사찬양/라 곡.pro6'),{ok:[201],body:doc('라').replace('악보찬양','가사찬양'),headers:{'Content-Type':'application/xml'}});
 // 작업: 예시 모듈(notes에 ✓)을 쓰되, 가 곡에는 새 그림을 붙이고 다 곡은 건너뛴다.
 await writeFile(path.join(dir,'변환.mjs'),`import mark from ${JSON.stringify(pathToFileURL(path.resolve('tools/bulk/examples/표시-넣기.mjs')).href)};
export default async function(input){if(input.doc.path.includes('다 곡'))return {판정:'건너뜀',까닭:'시험으로 건너뜀'};const out=await mark(input);
 if(input.doc.path.includes('가 곡'))out.그림=[{경로:'/Users/Shared/Renewed Vision Media/YebaeOn/시험/가.png',바이트:Buffer.from(${JSON.stringify(png.toString('base64'))},'base64')}];return out;}`);
 await writeFile(path.join(dir,'작업.json'),JSON.stringify({이름:'시험 묶음',대상:{카테고리:'악보찬양'},변환:'./변환.mjs'}));
 const quiet={say:()=>{}},tool=new Client(settings),client=()=>tool;

 // 확인: 서버에는 쓰지 않는다. 원본 보관, 판정·결과 파일.
 const head=async()=>(await other.json('GET','/sync/changes?since=0&limit=0')).head;
 const before=await head();
 const checked=await check(dir,client(),quiet);
 assert.equal(await head(),before,'check writes nothing to the server');
 assert.equal(checked.targets,3);assert.deepEqual(checked.plan.map(p=>p.path),['악보찬양/가 곡.pro6','악보찬양/나 곡.pro6']);
 const summary=await readFile(path.join(dir,'요약.txt'),'utf8');
 assert.match(summary,/판정: 바꿈 2 · 그대로 0 · 건너뜀 1 · 이미 올림 0/);assert.match(summary,/새 그림: 1개/);assert.match(summary,/예상 D1 쓰기: 약 [0-9,]+행/);assert.match(summary,/하루 \d+개씩/);
 assert.match(await readFile(path.join(dir,'건너뜀.tsv'),'utf8'),/다 곡\.pro6\t시험으로 건너뜀/);
 assert.equal(await readFile(path.join(dir,'원본',A.id+'.pro6'),'utf8'),doc('가 곡'));
 assert.match(await readFile(path.join(dir,'결과',A.id+'.pro6'),'utf8'),/notes="✓"/);

 // 올리기 1개: 가 곡과 새 그림. 묶음을 만든다.
 let r=await upload(dir,client(),{limit:1,...quiet});
 assert.deepEqual([r.uploaded,r.conflicts,r.left],[1,0,1]);
 const batchId=r.batch.id;assert.equal(r.batch.version,1);
 const admin=tool;
 let l=await admin.json('GET','/sync/batches/'+batchId);
 assert.deepEqual(l.docs.map(d=>[d.path,d.version]),[['악보찬양/가 곡.pro6',2]]);assert.deepEqual(l.images.map(i=>i.path),['/Users/Shared/Renewed Vision Media/YebaeOn/시험/가.png']);

 // 그 사이 다른 작업자가 나 곡을 고친다 → 409는 건너뛰고 충돌.tsv에 적는다. 묶음은 그대로.
 await other.json('PUT','/documents/'+B.id,{body:doc('나 곡','다른 사람'),headers:{'Content-Type':'application/xml','If-Match':'"1"'}});
 r=await upload(dir,client(),quiet);
 assert.deepEqual([r.uploaded,r.conflicts,r.left],[0,1,0]);assert.equal(r.batch.version,1);
 assert.match(await readFile(path.join(dir,'충돌.tsv'),'utf8'),/나 곡\.pro6/);
 r=await upload(dir,client(),quiet);assert.deepEqual([r.uploaded,r.conflicts,r.left],[0,0,0],'a conflicted document is not retried with the same base');

 // 다시 확인하면 나 곡의 새 기준으로 다시 판정하고, 가 곡은 이미 올림. 올리면 묶음에 덧붙인다.
 const again=await check(dir,client(),quiet);
 assert.deepEqual(again.plan.map(p=>[p.path,p.baseVersion]),[['악보찬양/나 곡.pro6',2]]);
 assert.match(await readFile(path.join(dir,'요약.txt'),'utf8'),/이미 올림 1/);
 r=await upload(dir,client(),quiet);
 assert.deepEqual([r.uploaded,r.conflicts,r.left],[1,0,0]);assert.equal(r.batch.version,2);
 l=await admin.json('GET','/sync/batches/'+batchId);
 assert.deepEqual(l.docs.map(d=>[d.path,d.version]),[['악보찬양/가 곡.pro6',2],['악보찬양/나 곡.pro6',3]]);
 const batches=(await admin.json('GET','/sync/batches')).batches;assert.equal(batches.length,1);assert.equal(batches[0].docs,2);

 // 되돌리기 전체: 원본으로 새 버전을 올리고 되돌림 묶음을 만든다.
 const back=await revert(dir,client(),'전체',quiet);
 assert.equal(back.reverted,2);assert.equal(back.conflicts,0);
 const content=async d=>(await (await other.request('GET',`/documents/${d.id}/content`)).text());
 assert.equal(await content(A),doc('가 곡'));assert.equal(await content(B),doc('나 곡','다른 사람'),'revert restores the version this job started from');
 const all=(await admin.json('GET','/sync/batches')).batches;
 assert.deepEqual(all.map(b=>[b.name,b.reverts,b.docs]),[['시험 묶음 되돌림',batchId,2],['시험 묶음',null,2]]);
 assert.equal((await revert(dir,client(),'전체',quiet)).reverted,0,'already reverted documents are left alone');
 await assert.rejects(revert(dir,client(),'zzzzzzzz',quiet),/찾지 못했습니다/);
 assert.equal(existsSync(path.join(dir,'되돌림기록.jsonl')),true);
});
