import { HttpError, bodyJSON, headers, json, method, sameOrigin } from './http.mjs';
import { requireAdmin } from './admin.mjs';
import { mediaPathKey } from './ledger.mjs';

// 일괄 작업 묶음: 집 PC 도구가 한꺼번에 고친 문서·그림 목록을 교회 Mac Sync 2가 한 번에 받게 한다.
// - D1에는 묶음마다 한 줄(수·용량·목록 버전)만 둔다. 항목은 R2 목록 파일 sync/batches/<id>.json에 둔다.
// - 목록 파일은 항목 한 줄에 하나다. 덧붙이기는 파일 전체를 다시 해석하지 않는다. 머리와 문서 블록만 다시 쓰고 그림 블록은 바이트를 옮긴다.
// - 만들기·덧붙이기마다 변경 일지(sync_log)에 kind 'batch' 한 줄. 상주 Sync가 지금 커서로 본다.
// - 교회 Mac 적용 보고는 장치 줄(yebaeon_sync_devices.batch_reports)에 같은 UPDATE로 싣는다. 쓰기 행이 늘지 않는다.

export const SYNC_BATCHES_MIGRATION = 'sync-batches-v1';
export async function migrateSyncBatches(db) {
  if (await db.prepare(`SELECT name FROM yebaeon_schema_migrations WHERE name='${SYNC_BATCHES_MIGRATION}'`).first()) return;
  const device = new Set((await db.prepare('PRAGMA table_info(yebaeon_sync_devices)').all()).results.map(r => r.name));
  try {
    await db.batch([
      db.prepare(`CREATE TABLE IF NOT EXISTS yebaeon_sync_batches (id TEXT PRIMARY KEY, name TEXT NOT NULL, created_by TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL, list_key TEXT NOT NULL, list_version INTEGER NOT NULL, doc_count INTEGER NOT NULL, image_count INTEGER NOT NULL, total_bytes INTEGER NOT NULL, overwrite_collisions INTEGER NOT NULL DEFAULT 1, reverts TEXT, write_id TEXT NOT NULL)`),
      db.prepare('CREATE INDEX IF NOT EXISTS yebaeon_sync_batches_recent ON yebaeon_sync_batches(created_at)'),
      ...(device.has('batch_reports') ? [] : [db.prepare("ALTER TABLE yebaeon_sync_devices ADD COLUMN batch_reports TEXT NOT NULL DEFAULT '{}'")]),
      db.prepare(`INSERT INTO yebaeon_schema_migrations(name) VALUES ('${SYNC_BATCHES_MIGRATION}')`)
    ]);
  } catch (error) {
    if (!await db.prepare(`SELECT name FROM yebaeon_schema_migrations WHERE name='${SYNC_BATCHES_MIGRATION}'`).first()) throw error;
  }
}

// 한 요청 상한. 문서 709·그림 6,395개가 든 목록에 덧붙일 때 요청 읽기·목록 합치기가 Node에서 약 4ms(문서 200·그림 1,000개)라
// Worker CPU 10ms 안에 여유를 두고 정했다(docs/design/sync.md 일괄 작업 묶음).
export const LIMITS = { docs: 200, images: 1000, body: 512 * 1024 };
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const SHA = /^[0-9a-f]{64}$/;
const NAME = /^[^\x00-\x1f\x7f]{1,80}$/;
const listKey = id => `sync/batches/${id}.json`;

// ── 목록 파일(줄 단위) ─────────────────────────────────────
// {"id":…,"name":…,"version":N,"overwriteCollisions":true,"reverts":…,
// "images":[
// {"path":…,"sha256":…,"size":N},
// …
// ],
// "docs":[
// {"id":…,"path":…,"version":N,"sha256":…,"size":N},
// …
// ]}
// 덧붙이기는 바이트로 한다. 맨 앞 머리(버전)와 맨 뒤 문서 블록만 다시 쓰고, 큰 그림 블록은 바이트를 그대로 옮긴 뒤 새 줄을 붙인다.
// 그림은 겹침을 보지 않는다(같은 경로가 두 번이면 뒤 줄이 이긴다). 문서는 블록을 읽어 version이 더 큰 쪽으로 바꾼다.
const IMAGES = '\n"images":[\n', DOCS = '\n],\n"docs":[\n', END = '\n]}\n', SEP = ',\n';
const encoder = new TextEncoder(), decoder = new TextDecoder('utf-8', { fatal: true });
const DOCS_BYTES = encoder.encode(DOCS), END_BYTES = encoder.encode(END);
const docLine = d => JSON.stringify({ id: d.id, path: d.path, version: d.version, sha256: d.sha256, size: d.size });
const imageLine = i => JSON.stringify({ path: i.path, sha256: i.sha256, size: i.size });
const head = meta => JSON.stringify({ id: meta.id, name: meta.name, version: meta.version, overwriteCollisions: !!meta.overwriteCollisions, reverts: meta.reverts || null }).slice(0, -1) + ',' + IMAGES;
// 문서 블록에 합친다. 같은 id는 version이 더 클 때만 그 줄을 갈아 끼운다.
export function mergeDocs(block, docs) {
  const at = new Map(), added = [], swaps = [];
  for (let pos = 0; pos < block.length;) { const next = block.indexOf(SEP, pos), end = next < 0 ? block.length : next; at.set(block.slice(pos + 7, pos + 43), [pos, end]); pos = end + SEP.length; }   // {"id":"<36자>"
  let delta = 0;
  for (const d of docs) {
    const hit = at.get(d.id);
    if (!hit) { at.set(d.id, null); added.push(docLine(d)); delta += d.size; continue; }
    if (hit === null) continue;
    const old = JSON.parse(block.slice(hit[0], hit[1]));
    if (d.version > old.version) { swaps.push([hit[0], hit[1], docLine(d)]); delta += d.size - (old.size || 0); }
  }
  if (swaps.length) { swaps.sort((a, b) => a[0] - b[0]); let out = '', from = 0; for (const [start, end, text] of swaps) { out += block.slice(from, start) + text; from = end; } block = out + block.slice(from); }
  if (added.length) block = (block ? block + SEP : '') + added.join(SEP);
  return { block, delta, added: added.length, changed: added.length + swaps.length };
}
export function listText(meta, images, docs) {
  const d = mergeDocs('', docs);
  return { text: head(meta) + images.map(imageLine).join(SEP) + DOCS + d.block + END, delta: d.delta + images.reduce((n, i) => n + i.size, 0) };
}
function lastIndexOf(bytes, pattern, from) {
  outer: for (let i = Math.min(from, bytes.length - pattern.length); i >= 0; i--) { for (let k = 0; k < pattern.length; k++) if (bytes[i + k] !== pattern[k]) continue outer; return i; }
  return -1;
}
export function appendList(bytes, meta, images, docs) {
  const end = bytes.length - END_BYTES.length, docsAt = lastIndexOf(bytes, DOCS_BYTES, end);
  // 머리는 앞 4KB 안에 있다(이름 80자). 4KB 끝에서 글자가 잘릴 수 있어 이 부분만 너그러운 디코더로 읽는다.
  const headText = new TextDecoder().decode(bytes.subarray(0, Math.min(bytes.length, 4096))), start = headText.indexOf(IMAGES);
  if (docsAt < 0 || start < 0 || lastIndexOf(bytes, END_BYTES, bytes.length) !== end) throw new HttpError(503, 'batch_list_unreadable', '묶음 목록 파일을 읽지 못했습니다.');
  const imagesFrom = encoder.encode(headText.slice(0, start + IMAGES.length)).length;
  const d = mergeDocs(decoder.decode(bytes.subarray(docsAt + DOCS_BYTES.length, end)), docs);
  const changed = d.changed + images.length;
  if (!changed) return { changed: 0 };
  const parts = [encoder.encode(head(meta)), bytes.subarray(imagesFrom, docsAt), encoder.encode((images.length ? (docsAt > imagesFrom ? SEP : '') + images.map(imageLine).join(SEP) : '') + DOCS + d.block + END)];
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0)); let at = 0;
  for (const p of parts) { out.set(p, at); at += p.length; }
  return { bytes: out, changed, delta: d.delta + images.reduce((n, i) => n + i.size, 0), addedDocs: d.added, addedImages: images.length };
}

// ── 입력 확인 ──────────────────────────────────────────────
// 형식이 틀린 항목·서버 확인에 걸린 항목은 거절 목록으로 돌려주고 나머지는 받는다.
function readItems(body) {
  const docs = body?.docs ?? [], images = body?.images ?? [];
  if (!Array.isArray(docs) || !Array.isArray(images)) throw new HttpError(400, 'invalid_batch', '문서·그림 항목은 목록으로 보내 주세요.');
  if (docs.length > LIMITS.docs || images.length > LIMITS.images) throw new HttpError(413, 'batch_too_large', `한 번에 문서 ${LIMITS.docs}개, 그림 ${LIMITS.images}개까지 보낼 수 있습니다.`);
  const rejected = [], docMap = new Map(), imageMap = new Map();
  for (const d of docs) {
    if (typeof d?.id !== 'string' || !UUID.test(d.id) || !Number.isSafeInteger(d.version) || d.version < 1) { rejected.push({ kind: 'doc', id: String(d?.id ?? '').slice(0, 60), version: d?.version ?? null, reason: 'invalid' }); continue; }
    if (!docMap.has(d.id) || docMap.get(d.id).version < d.version) docMap.set(d.id, { id: d.id, version: d.version });
  }
  for (const i of images) {
    const path = mediaPathKey(i?.path);
    if (!path || !SHA.test(i?.sha256 || '')) { rejected.push({ kind: 'image', path: String(i?.path ?? '').slice(0, 300), reason: path ? 'invalid' : 'outside' }); continue; }
    imageMap.set(path, { path, sha256: i.sha256 });
  }
  return { docs: [...docMap.values()], images: [...imageMap.values()], rejected };
}
// 한 번의 D1 왕복(두 문장): 문서는 id·버전 행, 그림은 경로표 행을 항목마다 한 줄씩 읽는다.
async function verify(db, items) {
  const statements = [];
  if (items.docs.length) statements.push(db.prepare(`SELECT CAST(j.key AS INTEGER) AS i, d.path, d.state, v.sha256, v.size FROM json_each(?) j
    LEFT JOIN yebaeon_documents d ON d.id=json_extract(j.value,'$.id') LEFT JOIN yebaeon_versions v ON v.document_id=d.id AND v.version=json_extract(j.value,'$.version')`).bind(JSON.stringify(items.docs)));
  if (items.images.length) statements.push(db.prepare(`SELECT CAST(j.key AS INTEGER) AS i, m.sha256, m.size, m.state FROM json_each(?) j
    LEFT JOIN yebaeon_media_paths m ON m.path=json_extract(j.value,'$.path')`).bind(JSON.stringify(items.images)));
  const results = statements.length ? await db.batch(statements) : [];
  const docs = [], images = [], rejected = [...items.rejected];
  let n = 0;
  if (items.docs.length) for (const r of results[n++].results) {
    const d = items.docs[r.i];
    const reason = !r.path ? 'not_found' : r.state !== 'active' ? 'not_active' : !r.sha256 ? 'no_version' : null;
    if (reason) rejected.push({ kind: 'doc', id: d.id, version: d.version, reason }); else docs.push({ ...d, path: r.path, sha256: r.sha256, size: r.size });
  }
  if (items.images.length) for (const r of results[n++].results) {
    const i = items.images[r.i];
    const reason = !r.sha256 ? 'not_registered' : r.sha256 !== i.sha256 ? 'sha_mismatch' : r.state !== 'active' ? 'not_active' : null;
    if (reason) rejected.push({ kind: 'image', path: i.path, reason }); else images.push({ ...i, size: r.size });
  }
  return { docs, images, rejected };
}

const view = r => ({ id: r.id, name: r.name, createdBy: r.created_by, createdAt: r.created_at, updatedAt: r.updated_at, version: r.list_version, docs: r.doc_count, images: r.image_count, bytes: r.total_bytes, overwriteCollisions: !!r.overwrite_collisions, reverts: r.reverts || null });
// 일지 한 줄. 묶음 줄이 이 쓰기의 write_id일 때만 남는다(조건이 실패한 쓰기는 남지 않는다).
const batchLog = (db, { id, writeId, action, author, now }) => db.prepare(`INSERT INTO yebaeon_sync_log(kind,entity,action,version,size,name,author,device_id,at) SELECT 'batch',id,?,list_version,total_bytes,name,?,NULL,? FROM yebaeon_sync_batches WHERE id=? AND write_id=?`).bind(action, author, now, id, writeId);

// ── 만들기 ────────────────────────────────────────────────
async function createBatch(request, env, user) {
  sameOrigin(request); await requireAdmin(request, env, user);
  const body = await bodyJSON(request, LIMITS.body), db = env.DB;
  const name = typeof body?.name === 'string' ? body.name.normalize('NFC').trim() : '';
  if (!NAME.test(name)) throw new HttpError(400, 'invalid_name', '묶음 이름은 1~80자로 입력해 주세요.');
  if (body.overwriteCollisions !== undefined && typeof body.overwriteCollisions !== 'boolean') throw new HttpError(400, 'invalid_batch', '이름 겹침 선택을 확인해 주세요.');
  const reverts = body.reverts ?? null;
  if (reverts !== null && (typeof reverts !== 'string' || !UUID.test(reverts) || !await db.prepare('SELECT id FROM yebaeon_sync_batches WHERE id=?').bind(reverts).first())) throw new HttpError(400, 'invalid_reverts', '되돌릴 묶음을 찾지 못했습니다.');
  const items = await verify(db, readItems(body));
  if (!items.docs.length && !items.images.length) return json({ error: 'batch_empty', message: '받을 수 있는 항목이 없습니다.', rejected: items.rejected }, 400);
  const id = crypto.randomUUID(), writeId = crypto.randomUUID(), now = new Date().toISOString(), overwrite = body.overwriteCollisions !== false;
  const { text, delta } = listText({ id, name, version: 1, overwriteCollisions: overwrite, reverts }, items.images, items.docs), docCount = items.docs.length, imageCount = items.images.length;
  await env.FILES.put(listKey(id), text, { httpMetadata: { contentType: 'application/json; charset=utf-8' } });
  await db.batch([
    db.prepare('INSERT INTO yebaeon_sync_batches(id,name,created_by,created_at,updated_at,list_key,list_version,doc_count,image_count,total_bytes,overwrite_collisions,reverts,write_id) VALUES (?,?,?,?,?,?,1,?,?,?,?,?,?)').bind(id, name, user.author, now, now, listKey(id), docCount, imageCount, delta, overwrite ? 1 : 0, reverts, writeId),
    batchLog(db, { id, writeId, action: 'created', author: user.author, now })
  ]);
  return json({ batch: view({ id, name, created_by: user.author, created_at: now, updated_at: now, list_version: 1, doc_count: docCount, image_count: imageCount, total_bytes: delta, overwrite_collisions: overwrite ? 1 : 0, reverts }), accepted: { docs: items.docs.length, images: items.images.length }, rejected: items.rejected }, 201);
}

// ── 덧붙이기 ──────────────────────────────────────────────
async function appendBatch(request, env, user, id) {
  sameOrigin(request); await requireAdmin(request, env, user);
  const match = /^"(\d+)"$/.exec(request.headers.get('If-Match') || '');
  if (!match) throw new HttpError(428, 'version_required', '목록 버전(If-Match)이 필요합니다.');
  const db = env.DB, row = await db.prepare('SELECT * FROM yebaeon_sync_batches WHERE id=?').bind(id).first();
  if (!row) throw new HttpError(404, 'not_found', '묶음을 찾지 못했습니다.');
  if (Number(match[1]) !== row.list_version) return json({ error: 'version_conflict', message: '다른 곳에서 먼저 덧붙였습니다. 목록 버전을 다시 받아 주세요.', version: row.list_version }, 409);
  const items = await verify(db, readItems(await bodyJSON(request, LIMITS.body)));
  const accepted = { docs: items.docs.length, images: items.images.length };
  if (!items.docs.length && !items.images.length) return json({ batch: view(row), accepted, rejected: items.rejected, unchanged: true });
  const object = await env.FILES.get(row.list_key);
  if (!object) throw new HttpError(503, 'batch_list_unavailable', '묶음 목록 파일을 읽지 못했습니다.');
  const before = new Uint8Array(await object.arrayBuffer()), version = row.list_version + 1;
  const merged = appendList(before, { id, name: row.name, version, overwriteCollisions: row.overwrite_collisions, reverts: row.reverts }, items.images, items.docs), { delta, changed } = merged;
  if (!changed) return json({ batch: view(row), accepted, rejected: items.rejected, unchanged: true });
  const writeId = crypto.randomUUID(), now = new Date().toISOString(), docCount = row.doc_count + merged.addedDocs, imageCount = row.image_count + merged.addedImages, text = merged.bytes;
  // R2는 읽은 그 파일일 때만 바꾼다. D1 조건(list_version)이 실패하면 파일을 되돌린다.
  if (!await env.FILES.put(row.list_key, text, { httpMetadata: { contentType: 'application/json; charset=utf-8' }, onlyIf: { etagMatches: object.etag } })) return json({ error: 'version_conflict', message: '다른 곳에서 먼저 덧붙였습니다. 목록 버전을 다시 받아 주세요.', version: row.list_version }, 409);
  const [update] = await db.batch([
    db.prepare('UPDATE yebaeon_sync_batches SET list_version=?,updated_at=?,doc_count=?,image_count=?,total_bytes=total_bytes+?,write_id=? WHERE id=? AND list_version=?').bind(version, now, docCount, imageCount, delta, writeId, id, row.list_version),
    batchLog(db, { id, writeId, action: 'appended', author: user.author, now })
  ]);
  if (!update.meta.changes) {
    await env.FILES.put(row.list_key, before, { httpMetadata: { contentType: 'application/json; charset=utf-8' } }).catch(() => {});
    return json({ error: 'version_conflict', message: '다른 곳에서 먼저 덧붙였습니다. 목록 버전을 다시 받아 주세요.' }, 409);
  }
  return json({ batch: view({ ...row, list_version: version, updated_at: now, doc_count: docCount, image_count: imageCount, total_bytes: row.total_bytes + delta }), accepted, changed, rejected: items.rejected });
}

// ── 목록 파일 받기(장치 열쇠 또는 관리자) ──────────────────
async function readBatch(request, env, user, id) {
  if (!user.device) await requireAdmin(request, env, user);
  const row = await env.DB.prepare('SELECT list_key,list_version FROM yebaeon_sync_batches WHERE id=?').bind(id).first();
  if (!row) throw new HttpError(404, 'not_found', '묶음을 찾지 못했습니다.');
  const etag = `"${row.list_version}"`, cache = { ...headers, ETag: etag, 'Cache-Control': 'private, no-cache' };
  if (request.headers.get('If-None-Match') === etag) return new Response(null, { status: 304, headers: cache });
  const object = await env.FILES.get(row.list_key);
  if (!object) throw new HttpError(503, 'batch_list_unavailable', '묶음 목록 파일을 읽지 못했습니다.');
  return new Response(object.body, { headers: { ...cache, 'Content-Type': 'application/json; charset=utf-8' } });
}

// ── Studio 관리 창: 묶음 목록과 교회 Mac 적용 ─────────────
// 적용됨: 보고한 목록 버전이 지금 버전이고 건너뜀 0. 일부: 보고는 있으나 옛 버전이거나 건너뜀이 있다. 대기: 보고 없음.
export function macState(report, version) {
  if (!report) return 'waiting';
  return report.version >= version && !report.skipped ? 'applied' : 'partial';
}
async function listBatches(request, env, user) {
  await requireAdmin(request, env, user);
  const [batches, devices] = await env.DB.batch([
    env.DB.prepare('SELECT id,name,created_by,created_at,updated_at,list_version,doc_count,image_count,total_bytes,overwrite_collisions,reverts FROM yebaeon_sync_batches ORDER BY created_at DESC LIMIT 50'),
    env.DB.prepare('SELECT id,name,batch_reports FROM yebaeon_sync_devices WHERE revoked_at IS NULL ORDER BY created_at')
  ]);
  const reports = devices.results.map(d => { let r = {}; try { r = JSON.parse(d.batch_reports || '{}'); } catch (_) {} return { name: d.name, reports: r }; });
  return json({ batches: batches.results.map(r => ({ ...view(r), macs: reports.map(d => { const rep = d.reports[r.id]; return { device: d.name, state: macState(rep, r.list_version), ...(rep ? { version: rep.version, applied: rep.applied, skipped: rep.skipped, at: rep.at } : {}) }; }) })) });
}

// ── PC 도구: 카테고리의 사용 중 문서(id·경로·버전·sha) ────
// 한 문장. 카테고리 색인이 없어 문서 표를 한 번 훑는다(약 3천 행). 확인 단계에서 한 번만 부른다.
async function targets(request, env, user) {
  await requireAdmin(request, env, user);
  const category = (new URL(request.url).searchParams.get('category') || '').normalize('NFC');
  if (!category || category.length > 40) throw new HttpError(400, 'invalid_category', '카테고리를 확인해 주세요.');
  const rows = (await env.DB.prepare("SELECT id,path,current_version AS version,sha256,size FROM yebaeon_documents WHERE state='active' AND category=? ORDER BY path LIMIT 5001").bind(category).all()).results;
  if (rows.length > 5000) throw new HttpError(413, 'too_many_targets', '대상 문서가 5,000개를 넘습니다.');
  return json({ category, documents: rows });
}

export async function batchesRoute(request, env, user, id, sub) {
  if (user.device && !(id && id !== 'targets' && !sub && request.method === 'GET')) throw new HttpError(403, 'device_forbidden', '장치 열쇠로는 묶음 목록 파일만 받을 수 있습니다.');
  if (id === 'targets') { if (sub) throw new HttpError(404, 'not_found', '없는 요청입니다.'); method(request, ['GET']); return targets(request, env, user); }
  if (!id) { method(request, ['GET', 'POST']); return request.method === 'POST' ? createBatch(request, env, user) : listBatches(request, env, user); }
  if (sub === 'append') { method(request, ['POST']); return appendBatch(request, env, user, id); }
  if (sub) throw new HttpError(404, 'not_found', '없는 요청입니다.');
  method(request, ['GET']); return readBatch(request, env, user, id);
}

// ── 장치 적용 보고에 실린 묶음 ─────────────────────────────
// body.batches: [{id, version, applied, skipped}] 최대 50개. 장치 줄의 batch_reports(묶음 id → 보고)에 합친다. 오래된 것부터 100개를 넘으면 버린다.
export function mergeBatchReports(stored, incoming, now) {
  if (incoming === undefined) return null;
  const count = v => Number.isSafeInteger(v) && v >= 0;
  if (!Array.isArray(incoming) || incoming.length > 50 || incoming.some(b => typeof b?.id !== 'string' || !UUID.test(b.id) || !Number.isSafeInteger(b.version) || b.version < 1 || !count(b.applied) || !count(b.skipped))) throw new HttpError(400, 'invalid_report', '묶음 적용 보고를 확인해 주세요.');
  let map = {}; try { map = JSON.parse(stored || '{}') || {}; } catch (_) {}
  for (const b of incoming) { if (map[b.id] && map[b.id].version > b.version) continue; map[b.id] = { version: b.version, applied: b.applied, skipped: b.skipped, at: now }; }
  const kept = Object.entries(map).sort((a, b) => (b[1].at || '').localeCompare(a[1].at || '')).slice(0, 100);
  return JSON.stringify(Object.fromEntries(kept));
}
