#!/usr/bin/env node
// 예배온 일괄 도구 틀. 집 PC에서 node로 돌린다(의존성 없음, Node 22 이상).
//   node tools/bulk/bulk.mjs <작업폴더> 확인
//   node tools/bulk/bulk.mjs <작업폴더> 올리기 [개수]
//   node tools/bulk/bulk.mjs <작업폴더> 되돌리기 <id 앞 8자리,…|전체>
// 작업마다 다른 것은 작업폴더의 작업.json과 변환 모듈 하나뿐이다. 사용법은 README.md.
import { readFile, writeFile, mkdir, appendFile } from 'node:fs/promises';
import { existsSync } from 'node:fs';
import { createHash } from 'node:crypto';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

// 서버 한 요청 상한(cloudflare/sync-batches.mjs LIMITS)과 같다.
export const LIMITS = { docs: 200, images: 1000 };
// D1 쓰기 행 추산. 로컬 Worker 모사로 잰 값(2026-11-27): 악보 문서(그림 8장) 저장 한 번 47행, 새 그림 하나 약 9행(바이트 3 + 경로표 6),
// 묶음 만들기·덧붙이기 요청 한 번 약 6행. 지난 기록(10-18 악보찬양 709개 다시 올리기 약 3.5만 행, 문서당 약 49행)과 맞는다.
export const WRITES = { doc: 47, image: 9, batchRequest: 6 };
// D1 무료 요금제 하루 쓰기 10만 행(넘으면 한국 오전 9시까지 사이트가 멈춘다). 평소 작업 몫 2만 행을 남긴다.
export const DAILY = { limit: 100000, reserve: 20000 };

const sha256 = data => createHash('sha256').update(data).digest('hex');
const short = id => id.slice(0, 8);
const sleep = ms => new Promise(r => setTimeout(r, ms));
const tsv = v => String(v ?? '').replace(/[\t\r\n]+/g, ' ');
const now = () => new Date().toISOString();

// ── 서버 ──────────────────────────────────────────────────
// 입장(공용 비밀번호) 쿠키와 관리자 쿠키를 들고 다닌다. 변경 요청에는 사이트와 같은 Origin을 단다.
export class Client {
  constructor({ server, name, sitePassword, adminPassword, retryDelay = 1000, log = () => {} }) {
    if (!server || !name || !sitePassword || !adminPassword) throw new Error('설정에 서버·작업자이름·공용비밀번호·관리자비밀번호가 모두 있어야 합니다.');
    this.origin = new URL(server).origin; this.name = name; this.sitePassword = sitePassword; this.adminPassword = adminPassword; this.retryDelay = retryDelay; this.log = log; this.cookies = new Map();
  }
  async request(method, url, { body, headers = {}, ok = [200], retry = 3 } = {}) {
    for (let attempt = 0; ; attempt++) {
      let response;
      try {
        response = await fetch(this.origin + '/api' + url, { method, body, headers: { 'User-Agent': 'YebaeOn-Bulk/1', Origin: this.origin, Cookie: [...this.cookies].map(([k, v]) => k + '=' + v).join('; '), ...(typeof body === 'string' && !headers['Content-Type'] ? { 'Content-Type': 'application/json' } : {}), ...headers } });
      } catch (error) { if (attempt < retry) { await sleep(this.retryDelay * 2 ** attempt); continue; } throw new Error(`서버에 닿지 않습니다: ${error.message}`); }
      for (const line of response.headers.getSetCookie?.() || []) { const [pair] = line.split(';'), at = pair.indexOf('='); if (at > 0) this.cookies.set(pair.slice(0, at).trim(), pair.slice(at + 1)); }
      if ((response.status >= 500 || response.status === 429) && attempt < retry) { await response.arrayBuffer().catch(() => {}); await sleep(this.retryDelay * 2 ** attempt); continue; }
      if (!ok.includes(response.status)) { let detail = ''; try { const data = await response.json(); detail = data.message || data.error || ''; } catch (_) {} const error = new Error(`${method} ${url.split('?')[0]} → ${response.status} ${detail}`.trim()); error.status = response.status; throw error; }
      return response;
    }
  }
  async json(method, url, options = {}) { const response = await this.request(method, url, options); return response.status === 304 ? null : response.json(); }
  // 한 실행에 한 번만 입장한다(관리자 확인은 IP마다 10분에 8번으로 막혀 있다).
  async login({ admin = true } = {}) {
    if (!this.session) { await this.request('POST', '/session', { body: JSON.stringify({ name: this.name, password: this.sitePassword, remember: false }) }); this.session = true; }
    if (admin && !this.admin) { await this.request('POST', '/admin', { body: JSON.stringify({ password: this.adminPassword }) }); this.admin = true; }
  }
}

// ── 작업폴더 ──────────────────────────────────────────────
export function files(dir) {
  const at = name => path.join(dir, name);
  return { job: at('작업.json'), originals: at('원본'), results: at('결과'), images: at('결과그림'), summary: at('요약.txt'), skipped: at('건너뜀.tsv'), plan: at('올릴목록.json'), uploaded: at('올린기록.jsonl'), conflicts: at('충돌.tsv'), batch: at('묶음.json'), reverted: at('되돌림기록.jsonl') };
}
const readJSON = async (file, fallback) => existsSync(file) ? JSON.parse(await readFile(file, 'utf8')) : fallback;
const readLines = async file => existsSync(file) ? (await readFile(file, 'utf8')).split('\n').filter(Boolean).map(l => JSON.parse(l)) : [];
async function loadJob(dir) {
  const f = files(dir), job = await readJSON(f.job, null);
  if (!job) throw new Error(`${f.job}이 없습니다. README.md의 작업.json 예시를 보고 만들어 주세요.`);
  if (typeof job.이름 !== 'string' || !job.이름.trim()) throw new Error('작업.json에 "이름"이 필요합니다.');
  if (!job.대상 || (!job.대상.카테고리 && !Array.isArray(job.대상.문서))) throw new Error('작업.json의 "대상"에 "카테고리" 또는 "문서"(id 목록)가 필요합니다.');
  return { ...job, f };
}
export async function loadSettings(file) {
  const value = await readJSON(file, null);
  if (!value) throw new Error(`설정 파일 ${file}이 없습니다. 설정.example.json을 복사해 비밀번호를 넣어 주세요(커밋하지 않음).`);
  return { server: value.서버, name: value.작업자이름, sitePassword: value.공용비밀번호, adminPassword: value.관리자비밀번호 };
}
async function pool(items, size, work) {
  let next = 0; const out = new Array(items.length);
  await Promise.all(Array.from({ length: Math.min(size, items.length) }, async () => { while (next < items.length) { const i = next++; out[i] = await work(items[i], i); } }));
  return out;
}

// ── 확인 ──────────────────────────────────────────────────
// 서버 최신본을 원본/<id>.pro6로 받고 변환 모듈을 돌려 판정·결과를 파일로 남긴다. 서버에는 쓰지 않는다.
export async function check(dir, client, { say = console.log } = {}) {
  const job = await loadJob(dir), f = job.f;
  const convert = (await import(pathToFileURL(path.resolve(dir, job.변환 || './변환.mjs')).href)).default;
  if (typeof convert !== 'function') throw new Error('변환 모듈은 함수 하나를 기본으로 내보내야 합니다(export default async function …).');
  await client.login();
  const targets = job.대상.카테고리
    ? (await client.json('GET', '/sync/batches/targets?category=' + encodeURIComponent(job.대상.카테고리))).documents
    : await pool(job.대상.문서, 4, async id => (await client.json('GET', '/documents/' + encodeURIComponent(id))).document);
  const done = new Set((await readLines(f.uploaded)).map(r => r.id));
  for (const d of [f.originals, f.results, f.images]) await mkdir(d, { recursive: true });
  let fetched = 0;
  const results = await pool(targets, 4, async doc => {
    if (done.has(doc.id)) return { doc, verdict: '이미 올림' };
    const original = path.join(f.originals, doc.id + '.pro6'), meta = path.join(f.originals, doc.id + '.json');
    const kept = await readJSON(meta, null);
    let xml;
    if (kept && kept.version === doc.version && kept.sha256 === doc.sha256 && existsSync(original)) xml = await readFile(original, 'utf8');
    else {
      const response = await client.request('GET', `/documents/${doc.id}/content?version=${doc.version}`);
      const bytes = Buffer.from(await response.arrayBuffer());
      if (sha256(bytes) !== doc.sha256) throw new Error(`${doc.path}: 받은 원본의 sha256이 서버 값과 다릅니다.`);
      await writeFile(original, bytes); await writeFile(meta, JSON.stringify({ id: doc.id, path: doc.path, version: doc.version, sha256: doc.sha256 }, null, 1)); xml = bytes.toString('utf8'); fetched++;
    }
    let out;
    try { out = await convert({ xml, doc: { id: doc.id, path: doc.path, version: doc.version, sha256: doc.sha256 } }); }
    catch (error) { return { doc, verdict: '건너뜀', reason: '변환 오류: ' + error.message }; }
    if (!out || out.판정 === '건너뜀') return { doc, verdict: '건너뜀', reason: out?.까닭 || '변환 모듈이 건너뜀' };
    if (out.판정 === '그대로' || out.xml === xml) return { doc, verdict: '그대로' };
    if (out.판정 !== '바꿈' || typeof out.xml !== 'string') return { doc, verdict: '건너뜀', reason: '변환 모듈의 판정을 알 수 없음' };
    const bytes = Buffer.from(out.xml, 'utf8'), images = [];
    for (const image of out.그림 || []) {
      const data = image.바이트 ? Buffer.from(image.바이트) : await readFile(path.resolve(dir, image.파일));
      const hash = sha256(data), file = path.join(f.images, hash + (path.extname(image.경로) || '.png'));
      await writeFile(file, data); images.push({ path: image.경로, sha256: hash, size: data.length, file: path.relative(dir, file) });
    }
    await writeFile(path.join(f.results, doc.id + '.pro6'), bytes);
    return { doc, verdict: '바꿈', plan: { id: doc.id, path: doc.path, baseVersion: doc.version, originalSha: doc.sha256, resultSha: sha256(bytes), resultSize: bytes.length, images } };
  });
  const plan = results.filter(r => r.plan).map(r => r.plan).sort((a, b) => a.path.localeCompare(b.path));
  const newImages = new Map(); for (const p of plan) for (const i of p.images) newImages.set(i.path + '\0' + i.sha256, i);
  const count = v => results.filter(r => r.verdict === v).length;
  const writes = plan.length * WRITES.doc + newImages.size * WRITES.image + Math.ceil(Math.max(plan.length / LIMITS.docs, newImages.size / LIMITS.images, 1)) * WRITES.batchRequest;
  const perDay = Math.max(1, Math.floor((DAILY.limit - DAILY.reserve) / (WRITES.doc + (plan.length ? newImages.size / plan.length : 0) * WRITES.image)));
  const days = Math.ceil(plan.length / perDay);
  const summary = [
    `작업: ${job.이름}`,
    `대상: ${job.대상.카테고리 ? '카테고리 ' + job.대상.카테고리 : '문서 목록'} · 문서 ${targets.length}개 (이번에 받은 원본 ${fetched}개)`,
    `판정: 바꿈 ${count('바꿈')} · 그대로 ${count('그대로')} · 건너뜀 ${count('건너뜀')} · 이미 올림 ${count('이미 올림')}`,
    `새 그림: ${newImages.size}개`,
    `예상 D1 쓰기: 약 ${writes.toLocaleString('ko-KR')}행 (문서 ${plan.length} × ${WRITES.doc} + 그림 ${newImages.size} × ${WRITES.image} + 묶음 등록)`,
    `D1 무료 요금제 하루 쓰기 10만 행(평소 작업 몫 ${DAILY.reserve.toLocaleString('ko-KR')}행 남김) 기준으로 하루 ${perDay}개씩 올리면 ${days}일 걸립니다.`,
    plan.length ? `다음 단계: node tools/bulk/bulk.mjs "${dir}" 올리기 ${Math.min(perDay, plan.length)}` : '올릴 문서가 없습니다.',
    `확인 시각: ${now()}`
  ].join('\n') + '\n';
  await writeFile(f.summary, summary);
  await writeFile(f.skipped, '문서\t경로\t까닭\n' + results.filter(r => r.verdict === '건너뜀').map(r => [short(r.doc.id), r.doc.path, r.reason].map(tsv).join('\t')).join('\n') + '\n');
  await writeFile(f.plan, JSON.stringify(plan, null, 1));
  say(summary.trimEnd());
  return { targets: targets.length, plan, results, writes, perDay };
}

// ── 묶음 등록 ─────────────────────────────────────────────
// 올린 문서(새 버전)와 새 그림을 묶음에 넣는다. 처음은 만들기, 다음부터는 덧붙이기. 409(다른 곳에서 먼저 덧붙임)면 목록을 받아 빠진 것만 다시 보낸다.
async function register(client, f, job, docs, images, { reverts = null, name = job.이름, file = f.batch } = {}) {
  let state = await readJSON(file, null);
  const chunks = [];
  for (let k = 0; k * LIMITS.docs < docs.length || k * LIMITS.images < images.length; k++) chunks.push({ docs: docs.slice(k * LIMITS.docs, (k + 1) * LIMITS.docs), images: images.slice(k * LIMITS.images, (k + 1) * LIMITS.images) });
  const rejected = [];
  for (const chunk of chunks) {
    if (!state) {
      const created = await client.json('POST', '/sync/batches', { ok: [201], body: JSON.stringify({ name, overwriteCollisions: job.이름겹침도서버것으로 !== false, ...(reverts ? { reverts } : {}), ...chunk }) });
      state = { id: created.batch.id, version: created.batch.version, name }; rejected.push(...created.rejected);
    } else {
      let body = chunk;
      for (let attempt = 0; ; attempt++) {
        const response = await client.request('POST', `/sync/batches/${state.id}/append`, { ok: [200, 409], body: JSON.stringify(body), headers: { 'If-Match': `"${state.version}"` } });
        const data = await response.json();
        if (response.status === 200) { state.version = data.batch.version; rejected.push(...data.rejected); break; }
        if (attempt >= 2) throw new Error('묶음 덧붙이기가 계속 겹칩니다. 잠시 뒤 다시 실행해 주세요.');
        const list = await (await client.request('GET', '/sync/batches/' + state.id)).json();
        const haveDocs = new Map(list.docs.map(d => [d.id, d.version])), haveImages = new Set(list.images.map(i => i.path + '\0' + i.sha256));
        state.version = list.version;
        body = { docs: body.docs.filter(d => !(haveDocs.get(d.id) >= d.version)), images: body.images.filter(i => !haveImages.has(i.path + '\0' + i.sha256)) };
        if (!body.docs.length && !body.images.length) break;
      }
    }
    await writeFile(file, JSON.stringify(state, null, 1));
  }
  return { state, rejected };
}

// 충돌.tsv: 409로 멈춘 문서. 같은 기준 버전으로는 다시 올리지 않는다. '확인'을 다시 돌려 새 기준 버전이 생기면 다시 올린다.
const CONFLICT_HEAD = '시각\t문서\tid\t기준버전\t경로\t까닭\n';
async function conflict(f, id, base, docPath, reason) {
  if (!existsSync(f.conflicts)) await writeFile(f.conflicts, CONFLICT_HEAD);
  await appendFile(f.conflicts, [now(), short(id), id, base, docPath, reason].map(tsv).join('\t') + '\n');
}
async function conflictKeys(f) {
  if (!existsSync(f.conflicts)) return new Set();
  return new Set((await readFile(f.conflicts, 'utf8')).split('\n').slice(1).filter(Boolean).map(l => { const c = l.split('\t'); return c[2] + ':' + c[3]; }));
}

// ── 올리기 ────────────────────────────────────────────────
// 올릴목록의 문서를 버전 조건(If-Match)으로 올린다. 새 그림은 먼저 바이트·경로표에 올린다. 409는 건너뛰고 충돌.tsv에 적는다.
// 개수를 주면 그만큼만 올리고, 다음 실행이 이어서 한다. 올린 것은 묶음에 넣는다.
export async function upload(dir, client, { limit = Infinity, say = console.log } = {}) {
  const job = await loadJob(dir), f = job.f, plan = await readJSON(f.plan, null);
  if (!plan) throw new Error('올릴목록.json이 없습니다. 먼저 "확인"을 실행해 주세요.');
  await client.login();
  const done = new Set((await readLines(f.uploaded)).map(r => r.id)), conflicted = await conflictKeys(f);
  const todo = plan.filter(p => !done.has(p.id) && !conflicted.has(p.id + ':' + p.baseVersion)).slice(0, limit);
  // 그림: 서버에 바이트가 없는 것만 올리고 경로표에 등록한다(200개씩).
  const images = new Map(); for (const p of todo) for (const i of p.images) images.set(i.path + '\0' + i.sha256, i);
  const all = [...images.values()], hashes = [...new Set(all.map(i => i.sha256))], have = new Set();
  for (let i = 0; i < hashes.length; i += 80) for (const a of (await client.json('GET', '/media?' + hashes.slice(i, i + 80).map(h => 'hash=' + h).join('&'))).assets) have.add(a.sha256);
  const missing = [...new Map(all.filter(i => !have.has(i.sha256)).map(i => [i.sha256, i])).values()];
  await pool(missing, 4, async i => client.request('PUT', `/media/${i.sha256}/content`, { ok: [200, 201], body: await readFile(path.join(dir, i.file)), headers: { 'Content-Type': 'application/octet-stream', 'X-Yebaeon-SHA256': i.sha256 } }));
  for (let i = 0; i < all.length; i += 200) {
    const result = await client.json('PUT', '/media/paths', { body: JSON.stringify({ items: all.slice(i, i + 200).map(({ path: p, sha256: s, size }) => ({ path: p, sha256: s, size })) }) });
    if (result.missing?.length || result.outside?.length) throw new Error(`그림 경로 등록 실패: 바이트 없음 ${result.missing?.length || 0} · 허용 폴더 밖 ${result.outside?.length || 0}`);
  }
  let uploaded = 0, conflicts = 0;
  await pool(todo, 4, async p => {
    const body = await readFile(path.join(f.results, p.id + '.pro6'));
    const response = await client.request('PUT', '/documents/' + p.id, { ok: [200, 409], body, headers: { 'Content-Type': 'application/xml; charset=utf-8', 'If-Match': `"${p.baseVersion}"` } });
    const data = await response.json();
    if (response.status === 409) { conflicts++; await conflict(f, p.id, p.baseVersion, p.path, data.message || '다른 곳에서 먼저 저장함'); return; }
    uploaded++; await appendFile(f.uploaded, JSON.stringify({ id: p.id, path: p.path, from: p.baseVersion, to: data.document.version, sha256: data.document.sha256, images: p.images.map(i => ({ path: i.path, sha256: i.sha256 })), at: now() }) + '\n');
  });
  // 묶음에 아직 넣지 않은 것(이번 것 + 지난번에 등록 전에 멈춘 것)을 넣는다.
  const records = await readLines(f.uploaded), state = await readJSON(f.batch, null);
  const listed = state ? await (await client.request('GET', '/sync/batches/' + state.id)).json() : { docs: [], images: [] };
  const inDocs = new Map(listed.docs.map(d => [d.id, d.version])), inImages = new Set(listed.images.map(i => i.path + '\0' + i.sha256));
  const docs = records.filter(r => !(inDocs.get(r.id) >= r.to)).map(r => ({ id: r.id, version: r.to }));
  const newImages = new Map(); for (const r of records) for (const i of r.images) if (!inImages.has(i.path + '\0' + i.sha256)) newImages.set(i.path + '\0' + i.sha256, { path: i.path, sha256: i.sha256 });
  const reg = docs.length || newImages.size ? await register(client, f, job, docs, [...newImages.values()]) : { state, rejected: [] };
  const recorded = new Set(records.map(r => r.id)), stopped = await conflictKeys(f), left = plan.filter(p => !recorded.has(p.id) && !stopped.has(p.id + ':' + p.baseVersion)).length;
  const message = `올림 ${uploaded}개 · 충돌(409) ${conflicts}개 · 남은 것 ${left}개` + (reg.state ? ` · 묶음 ${short(reg.state.id)} 목록 ${reg.state.version}판` : '') + (reg.rejected.length ? ` · 묶음 거절 ${reg.rejected.length}개` : '');
  say(message);
  return { uploaded, conflicts, left, batch: reg.state, rejected: reg.rejected };
}

// ── 되돌리기 ──────────────────────────────────────────────
// 올린 문서를 원본으로 다시 올리고(새 버전), 그 문서들로 '되돌림' 묶음을 만든다.
export async function revert(dir, client, which, { say = console.log } = {}) {
  const job = await loadJob(dir), f = job.f, records = await readLines(f.uploaded), state = await readJSON(f.batch, null);
  if (!which) throw new Error('되돌릴 문서(id 앞 8자리, 쉼표로 여럿) 또는 "전체"를 적어 주세요.');
  const prefixes = which === '전체' ? null : which.split(',').map(s => s.trim()).filter(Boolean);
  const reverted = new Set((await readLines(f.reverted)).map(r => r.id + ':' + r.from));
  const latest = new Map(); for (const r of records) latest.set(r.id, r);
  const targets = [...latest.values()].filter(r => (!prefixes || prefixes.some(p => r.id.startsWith(p))) && !reverted.has(r.id + ':' + r.to));
  if (prefixes && !targets.length) throw new Error('올린기록에서 그 문서를 찾지 못했습니다(이미 되돌렸을 수 있습니다).');
  await client.login();
  const docs = []; let conflicts = 0;
  for (const r of targets) {
    const current = (await client.json('GET', '/documents/' + r.id)).document;
    if (current.version !== r.to) { conflicts++; await conflict(f, r.id, current.version, r.path, `되돌리기 멈춤: 올린 뒤 다른 곳에서 고침(버전 ${r.to} → ${current.version})`); continue; }
    const body = await readFile(path.join(f.originals, r.id + '.pro6'));
    const response = await client.request('PUT', '/documents/' + r.id, { ok: [200, 409], body, headers: { 'Content-Type': 'application/xml; charset=utf-8', 'If-Match': `"${current.version}"` } });
    const data = await response.json();
    if (response.status === 409) { conflicts++; await conflict(f, r.id, current.version, r.path, '되돌리기 409: ' + (data.message || '')); continue; }
    docs.push({ id: r.id, version: data.document.version });
    await appendFile(f.reverted, JSON.stringify({ id: r.id, path: r.path, from: r.to, to: data.document.version, at: now() }) + '\n');
  }
  let batch = null;
  if (docs.length) {
    const file = path.join(dir, '되돌림묶음-' + new Date().toISOString().replace(/[:.]/g, '-') + '.json');
    batch = (await register(client, f, job, docs, [], { reverts: state?.id || null, name: job.이름 + ' 되돌림', file })).state;
  }
  say(`되돌림 ${docs.length}개 · 멈춤 ${conflicts}개` + (batch ? ` · 되돌림 묶음 ${short(batch.id)}` : ''));
  return { reverted: docs.length, conflicts, batch };
}

// ── 명령줄 ────────────────────────────────────────────────
async function main(argv) {
  const args = argv.slice(2), settingsAt = args.indexOf('--설정');
  const settingsFile = settingsAt >= 0 ? args.splice(settingsAt, 2)[1] : process.env.YEBAEON_BULK_SETTINGS || path.join(path.dirname(fileURLToPath(import.meta.url)), '설정.json');
  const [dir, command, value] = args;
  if (!dir || !command) { console.log('쓰는 법: node tools/bulk/bulk.mjs <작업폴더> 확인 | 올리기 [개수] | 되돌리기 <id 앞 8자리,…|전체>  [--설정 <설정.json>]'); process.exitCode = 1; return; }
  const client = new Client(await loadSettings(settingsFile));
  if (command === '확인' || command === 'check') await check(dir, client);
  else if (command === '올리기' || command === 'upload') { const n = value === undefined ? Infinity : Number(value); if (!(n > 0)) throw new Error('개수는 1 이상의 숫자로 적어 주세요.'); await upload(dir, client, { limit: n }); }
  else if (command === '되돌리기' || command === 'revert') await revert(dir, client, value);
  else throw new Error(`모르는 명령입니다: ${command}`);
}
if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) main(process.argv).catch(error => { console.error('멈춤: ' + error.message); process.exitCode = 1; });
