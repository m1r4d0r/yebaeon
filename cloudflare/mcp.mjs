import { HttpError, headers, json } from './http.mjs';
import { textBoxes, textOutline, editText } from './pp6-text.mjs';
import { documentPlaylistNames } from './playlists.mjs';

// Claude 연결(MCP) 서버. POST /mcp 한 군데에서 JSON-RPC를 받는다(상태 없음, 스트림 없음).
// 도구는 기존 API 경로를 그대로 부른다. 검사·기록·버전 확인·비용 측정이 Studio에서 할 때와 같다.
// 사용자는 연결할 때 적은 기록 이름으로 남고, 연결 창에서 허락한 범위(scope)의 도구만 보인다.
// 휴지통 비우기·카테고리 정책·고아 그림 정리는 도구로 만들지 않는다.
const VERSIONS = ['2025-11-25', '2025-06-18', '2025-03-26', '2024-11-05'];
const WRITE_LIMIT = 30;  // 연결(Claude 앱) 하나가 한 시간에 할 수 있는 쓰기 도구 호출
const MAX_BODY = 1024 * 1024;

class ToolError extends Error {}
const ok = text => ({ content: [{ type: 'text', text }] });
const fail = text => ({ content: [{ type: 'text', text }], isError: true });
const line = (...parts) => parts.filter(v => v !== null && v !== undefined && v !== '').join(' · ');
const when = iso => iso ? new Date(iso).toLocaleString('sv-SE', { timeZone: 'Asia/Seoul' }).slice(0, 16) : '';
const str = (max, extra = {}) => ({ type: 'string', maxLength: max, ...extra });
const UUID = { type: 'string', pattern: '^[0-9a-f-]{36}$' };
const DEVICE = { type: 'string', pattern: '^[0-9a-f]{32}$', description: '교회 Mac 장치 번호. 장치가 하나면 비워 둔다.' };

const ORGANIZER_SAFE = new Set(['trash', 'untrash', 'number', 'image', 'import']);
// 원격 명령 하나에 필요한 범위. 서버·Mac 파일을 덮거나 Mac 파일을 지우는 일은 remote_files.
function commandScope(action, args) {
  if (['check', 'fullCheck', 'message'].includes(action)) return 'remote';
  if (action === 'organizer' && ORGANIZER_SAFE.has(args?.do)) return 'remote';
  return 'remote_files';
}

const TOOLS = [
  { name: 'yebaeon_status', scope: 'read', title: '예배온 현황', description: '서버·교회 Mac Sync 현황(장치, 마지막 동기화, 최근 변경 기록)을 읽는다.', input: {}, run: status },
  { name: 'yebaeon_mac_review', scope: 'read', title: '교회 Mac 점검 목록', description: '교회 Mac의 마지막 비교 결과로 만든 점검 목록(확인할 것·받을 것·보관본)을 글로 읽는다.', input: { deviceId: DEVICE }, run: review },
  { name: 'yebaeon_search_documents', scope: 'read', title: '문서 찾기', description: '서버 문서를 경로 일부로 찾는다. 100개씩 나오고 next로 이어 본다.', input: { query: str(120, { description: '경로·이름 일부. 비우면 전체.' }), state: { type: 'string', enum: ['active', 'archived', 'trashed'] }, sort: { type: 'string', enum: ['name', 'name-desc', 'updated', 'used'] }, after: str(2000, { description: '앞 결과의 next' }) }, run: searchDocuments },
  { name: 'yebaeon_read_document', scope: 'read', title: '문서 글 읽기', description: '문서 하나의 정보와 장별 글상자 글을 [번호]와 함께 읽는다. 글을 고칠 때 이 번호와 version을 쓴다.', input: { id: UUID, version: { type: 'integer', minimum: 1, description: '옛 버전을 볼 때만' } }, required: ['id'], run: readDocument },
  { name: 'yebaeon_list_playlists', scope: 'read', title: '예배 목록', description: '재생목록 파일과 그 안의 예배(순서) 이름·번호를 읽는다.', input: { after: str(600) }, run: listPlaylists },
  { name: 'yebaeon_playlist_plan', scope: 'read', title: '예배 순서', description: '예배 하나의 순서(문서·미디어)와 각 문서의 서버 상태를 읽는다.', input: { libraryId: UUID, node: str(160, { description: '예배 번호(yebaeon_list_playlists의 node)' }) }, required: ['libraryId', 'node'], run: playlistPlan },
  { name: 'yebaeon_remote_log', scope: 'read', title: '원격 지원 기록', description: '교회 Mac 지원 시간이 열려 있는지와 최근 원격 명령 30개의 결과를 읽는다.', input: { deviceId: DEVICE }, run: remoteLog },
  { name: 'yebaeon_list_revisions', scope: 'read', title: '보관본 목록', description: '교회 Mac에서 올라온 열린 보관본(충돌 문서)을 읽는다.', input: { entity: str(200, { description: '문서 id로 좁힐 때' }), technical: { type: 'boolean', description: '기술적 차이 보관본도 볼 때' } }, run: listRevisions },
  { name: 'yebaeon_read_revision', scope: 'read', title: '보관본 글 읽기', description: '보관본 하나의 글상자 글을 읽고, 문서 보관본이면 지금 서버 문서 글과 다른 글상자를 보여 준다.', input: { id: UUID }, required: ['id'], run: readRevision },
  { name: 'yebaeon_set_document_state', scope: 'library', write: true, title: '문서 보관·휴지통', description: '문서를 보관함·휴지통으로 옮기거나 꺼낸다. 예배 순서에 들어 있는 문서는 휴지통에 넣지 않는다. 영구 삭제는 하지 않는다.', input: { id: UUID, action: { type: 'string', enum: ['archive', 'unarchive', 'trash', 'untrash'] } }, required: ['id', 'action'], run: setDocumentState },
  { name: 'yebaeon_edit_document_text', scope: 'library', write: true, title: '문서 글 고치기', description: '문서 글상자의 글을 고쳐 새 버전으로 저장한다. boxes는 [번호] 글상자를 통째로 바꾸고, replace는 모든 글상자에서 찾아 바꾼다. 서식은 앞 글자 것을 잇는다. baseVersion이 서버 최신이 아니면 저장하지 않는다.', input: { id: UUID, baseVersion: { type: 'integer', minimum: 1 }, boxes: { type: 'array', maxItems: 200, items: { type: 'object', properties: { index: { type: 'integer', minimum: 0 }, text: str(20000) }, required: ['index', 'text'] } }, replace: { type: 'array', maxItems: 20, items: { type: 'object', properties: { find: str(500, { minLength: 1 }), replace: str(500) }, required: ['find', 'replace'] } } }, required: ['id', 'baseVersion'], run: editDocumentText },
  { name: 'yebaeon_resolve_revision', scope: 'library', write: true, title: '보관본 해결', description: '보관본을 채택(문서 보관본의 글을 서버 문서 새 버전으로 저장)하거나 버린다(보관본만 정리 표시). 채택은 baseVersion이 서버 최신일 때만 한다.', input: { id: UUID, resolution: { type: 'string', enum: ['adopted', 'dismissed'] }, baseVersion: { type: 'integer', minimum: 1, description: '채택할 때 서버 문서의 지금 버전' } }, required: ['id', 'resolution'], run: resolveRevision, destructive: true },
  { name: 'yebaeon_remote_command', scope: 'remote', write: true, title: '교회 Mac 원격 명령', description: '지원 시간이 열린 교회 Mac에 명령을 남긴다. check·fullCheck·message{text}·organizer{path,do}. 연결에 Mac 파일 덮기·지우기를 허락했으면 force{path,do}·undo·apply{nodes}와 organizer의 server·mac·trashMac·removeNumbered도 된다. Mac이 가져가 실행하고 결과는 yebaeon_remote_log로 본다.', input: { deviceId: DEVICE, action: { type: 'string', enum: ['check', 'fullCheck', 'message', 'organizer', 'force', 'undo', 'apply'] }, args: { type: 'object' } }, required: ['action'], run: remoteCommand, destructive: true }
];

function visible(tool, scopes) { return scopes.includes(tool.scope) || (tool.name === 'yebaeon_remote_command' && scopes.includes('remote_files')); }
function listing(scopes) {
  return TOOLS.filter(t => visible(t, scopes)).map(t => ({ name: t.name, title: t.title, description: t.description,
    inputSchema: { type: 'object', properties: t.input, ...(t.required ? { required: t.required } : {}), additionalProperties: false },
    annotations: { title: t.title, readOnlyHint: !t.write, destructiveHint: !!t.destructive, idempotentHint: !t.write, openWorldHint: false } }));
}

// 기존 API 경로를 부르는 내부 요청. 같은 Worker 안에서 바로 처리하므로 네트워크를 타지 않는다.
function caller(api, env, origin, user) {
  return async function call(path, { method = 'GET', query, body, headers: extra = {}, raw = false } = {}) {
    const url = new URL(path, origin);
    for (const [k, v] of Object.entries(query || {})) if (v !== undefined && v !== null && v !== '') url.searchParams.set(k, String(v));
    const init = { method, headers: { Origin: origin, ...extra } };
    if (body !== undefined) { init.body = typeof body === 'string' ? body : JSON.stringify(body); if (!init.headers['Content-Type']) init.headers['Content-Type'] = typeof body === 'string' ? 'application/xml' : 'application/json'; }
    const response = await api(new Request(url, init), env, user);
    if (raw && response.ok) return response;
    const text = await response.text();
    let data = null; try { data = text ? JSON.parse(text) : null; } catch (_) { data = null; }
    if (!response.ok) throw new ToolError(data?.message || `요청이 실패했습니다(${response.status}).`);
    return data;
  };
}
async function device(call, id) {
  if (id) return id;
  const devices = ((await call('/api/sync/devices')).devices || []).filter(d => !d.revokedAt);
  if (devices.length === 1) return devices[0].id;
  if (!devices.length) throw new ToolError('연결된 교회 Mac이 없습니다.');
  throw new ToolError('장치가 여럿입니다. deviceId를 골라 주세요: ' + devices.map(d => `${d.name} ${d.id}`).join(', '));
}

async function status({ call }) {
  return ok(JSON.stringify(await call('/api/status'), null, 1));
}
async function review({ call }, a) {
  const id = await device(call, a.deviceId);
  return ok((await call(`/api/sync/devices/${id}/review`, { method: 'POST', body: {} })).text);
}
function docLine(d) { return line(d.path, `v${d.version}`, d.state !== 'active' ? d.state : '', d.category, `${d.updatedBy} ${when(d.updatedAt)}`, `id ${d.id}`); }
async function searchDocuments({ call }, a) {
  const r = await call('/api/documents', { query: { q: a.query, state: a.state, sort: a.sort, ...(a.sort === 'updated' || a.sort === 'used' ? { cursor: a.after } : { after: a.after }) } });
  const rows = r.documents.map(d => '- ' + docLine(d));
  return ok((rows.length ? rows.join('\n') : '맞는 문서가 없습니다.') + (r.next ? `\n\n다음 100개: after=${r.next}` : ''));
}
async function readDocument({ call }, a) {
  const d = (await call(`/api/documents/${a.id}`)).document;
  const xml = await (await call(`/api/documents/${a.id}/content`, { query: { version: a.version }, raw: true })).text();
  return ok(`${docLine(d)}${a.version ? `\n(옛 버전 v${a.version}을 보는 중)` : ''}\n\n${textOutline(textBoxes(xml)) || '글상자가 없습니다.'}`);
}
async function listPlaylists({ call }, a) {
  const r = await call('/api/playlists', { query: { after: a.after } });
  const out = r.libraries.map(l => `${l.path} (libraryId ${l.id}, v${l.version})\n` + l.playlists.map(p => `  - ${p.name} · 항목 ${p.itemCount ?? '?'}개 · node ${p.id}${p.updatedBy ? ` · ${p.updatedBy} ${when(p.updatedAt)}` : ''}`).join('\n'));
  return ok((out.join('\n') || '재생목록이 없습니다.') + (r.next ? `\n\n다음: after=${r.next}` : ''));
}
const ISSUES = { trashed: '휴지통에 있음', unsupported: 'Studio가 모르는 항목', missing: '서버에 원본 없음', unmapped: '경로를 못 맞춤' };
async function playlistPlan({ call }, a) {
  const r = await call(`/api/playlists/${a.libraryId}/plan`, { query: { node: a.node } });
  const items = (r.items || []).map((x, i) => `${i + 1}. ${line(x.name, x.kind !== 'document' ? x.kind : '', x.document ? `v${x.document.version} id ${x.document.id}` : x.path, x.issue ? ISSUES[x.issue] || x.issue : '', x.sharedWith?.length ? '다른 예배에도: ' + x.sharedWith.join(', ') : '')}`);
  return ok(`${r.playlist?.name || a.node}\n${items.join('\n') || '비어 있습니다.'}`);
}
async function remoteLog({ call }, a) {
  const id = await device(call, a.deviceId);
  const d = ((await call('/api/sync/devices')).devices || []).find(x => x.id === id);
  const r = await call(`/api/sync/devices/${id}/commands`);
  const open = d?.supportUntil && Date.parse(d.supportUntil) > Date.now();
  const rows = (r.commands || []).map(c => `- ${when(c.createdAt)} ${c.action} ${Object.keys(c.args || {}).length ? JSON.stringify(c.args) : ''} · ${c.author} · ${c.state}${c.result ? ' · ' + c.result : ''}`);
  return ok(`${d?.name || id}: 지원 시간 ${open ? when(d.supportUntil) + '까지 열림' : '닫힘'}\n${rows.join('\n') || '최근 명령이 없습니다.'}`);
}
async function listRevisions({ call }, a) {
  const r = await call('/api/sync/revisions', { query: { entity: a.entity, technical: a.technical ? 1 : undefined } });
  const rows = r.revisions.map(v => '- ' + line(v.path || v.entity, v.kind, v.reason, v.baseVersion ? `기준 v${v.baseVersion}` : '', `${v.author} ${when(v.createdAt)}`, `id ${v.id}`));
  return ok(`열린 보관본 ${rows.length}개 (정리 끝난 것 ${r.resolved}, 기술적 차이 ${r.technical})\n${rows.join('\n')}`);
}
async function revisionWithText(call, id) {
  const v = (await call(`/api/sync/revisions/${id}`)).revision;
  const xml = await (await call(`/api/sync/revisions/${id}/content`, { raw: true })).text();
  return { v, xml };
}
async function readRevision({ call }, a) {
  const { v, xml } = await revisionWithText(call, a.id);
  const head = line(v.path || v.entity, v.kind, v.reason, v.baseVersion ? `기준 v${v.baseVersion}` : '', `${v.author} ${when(v.createdAt)}`, v.resolvedAt ? `정리됨(${v.resolution})` : '열림');
  if (v.kind !== 'doc') return ok(`${head}\n\n문서가 아닌 보관본(예배 순서)입니다. 원본 XML ${xml.length}자.`);
  const mine = textBoxes(xml), d = (await call(`/api/documents/${v.entity}`)).document;
  const current = textBoxes(await (await call(`/api/documents/${v.entity}/content`, { raw: true })).text());
  const diff = [];
  for (let i = 0; i < Math.max(mine.length, current.length); i++) if (mine[i]?.text !== current[i]?.text) diff.push(`  [${i}] 서버: ${current[i]?.text ?? '(없음)'}\n      보관본: ${mine[i]?.text ?? '(없음)'}`);
  return ok(`${head}\n서버 문서: ${docLine(d)}\n\n다른 글상자 ${diff.length}개\n${diff.join('\n') || '  글은 같습니다(서식·그림만 다름).'}\n\n보관본 전체 글\n${textOutline(mine)}`);
}
async function setDocumentState({ call, env }, a) {
  if (a.action === 'trash') {
    const d = (await call(`/api/documents/${a.id}`)).document, names = await documentPlaylistNames(env, d.path);
    if (names.length) throw new ToolError(`예배 순서에 들어 있어 휴지통에 넣지 않았습니다: ${names.join(', ')}. 순서에서 먼저 빼 주세요.`);
  }
  const r = await call(`/api/documents/${a.id}/state`, { method: 'POST', body: { action: a.action } });
  return ok((r.unchanged ? '이미 그 상태입니다. ' : '바꿨습니다. ') + docLine(r.document));
}
async function editDocumentText({ call }, a) {
  if (!a.boxes?.length && !a.replace?.length) throw new ToolError('boxes나 replace 중 하나는 있어야 합니다.');
  const d = (await call(`/api/documents/${a.id}`)).document;
  if (d.version !== a.baseVersion) throw new ToolError(`서버 문서가 v${d.version}입니다(받은 기준 v${a.baseVersion}). 다시 읽고 고쳐 주세요.`);
  const xml = await (await call(`/api/documents/${a.id}/content`, { raw: true })).text();
  let edited; try { edited = editText(xml, a); } catch (error) { throw new ToolError(error.message); }
  if (!edited.changed.length) return ok('바뀐 글이 없어 저장하지 않았습니다.');
  const r = await call(`/api/documents/${a.id}`, { method: 'PUT', body: edited.xml, headers: { 'If-Match': `"${a.baseVersion}"` } });
  const shown = edited.changed.slice(0, 20).map(c => `  [${c.index}] ${c.slide}장: ${c.before} → ${c.after}`);
  return ok(`v${r.document.version}로 저장했습니다(${r.document.updatedBy}). 바뀐 글상자 ${edited.changed.length}개\n${shown.join('\n')}${edited.changed.length > 20 ? '\n  …' : ''}`);
}
async function resolveRevision({ call }, a) {
  const v = (await call(`/api/sync/revisions/${a.id}`)).revision;
  if (v.resolvedAt) throw new ToolError('이미 정리된 보관본입니다.');
  let saved = '';
  if (a.resolution === 'adopted') {
    if (v.kind !== 'doc') throw new ToolError('예배 순서 보관본은 Studio에서 비교해 채택해 주세요.');
    if (!a.baseVersion) throw new ToolError('채택하려면 서버 문서의 지금 버전(baseVersion)이 필요합니다.');
    const { xml } = await revisionWithText(call, a.id);
    const r = await call(`/api/documents/${v.entity}`, { method: 'PUT', body: xml, headers: { 'If-Match': `"${a.baseVersion}"` } });
    saved = r.unchanged ? '서버 문서와 내용이 같아 새 버전은 만들지 않았습니다. ' : `보관본을 서버 문서 v${r.document.version}로 저장했습니다. `;
  }
  await call(`/api/sync/revisions/${a.id}/resolve`, { method: 'POST', body: { resolution: a.resolution } });
  return ok(saved + (a.resolution === 'adopted' ? '보관본을 채택으로 정리했습니다.' : '보관본을 버림으로 정리했습니다. 서버 문서는 그대로입니다.'));
}
async function remoteCommand({ call, scopes }, a) {
  const need = commandScope(a.action, a.args);
  if (!scopes.includes(need)) throw new ToolError(need === 'remote_files' ? '이 연결은 Mac 파일 덮기·지우기를 허락받지 않았습니다. 예배온 연결 창에서 다시 연결할 때 그 칸을 골라야 합니다.' : '이 연결은 원격 지원을 허락받지 않았습니다.');
  const id = await device(call, a.deviceId);
  const r = await call(`/api/sync/devices/${id}/commands`, { method: 'POST', body: { action: a.action, ...(a.args ? { args: a.args } : {}) } });
  return ok(`명령을 남겼습니다: ${r.command.action} ${JSON.stringify(r.command.args)} (${when(r.command.expiresAt)}까지 Mac이 가져가야 합니다). 결과는 yebaeon_remote_log로 봅니다.`);
}

async function spendWrite(env, clientId) {
  const now = Math.floor(Date.now() / 1000), window = Math.floor(now / 3600) * 3600;
  const row = await env.DB.prepare(`INSERT INTO yebaeon_login_limits(key, attempts, window_start) VALUES (?, 1, ?)
    ON CONFLICT(key) DO UPDATE SET attempts = CASE WHEN window_start = excluded.window_start THEN attempts + 1 ELSE 1 END, window_start = excluded.window_start RETURNING attempts`).bind('mcp-write:' + clientId, window).first();
  if (row.attempts > WRITE_LIMIT) throw new ToolError(`한 시간에 고치기 ${WRITE_LIMIT}번까지입니다. ${new Date((window + 3600) * 1000).toLocaleTimeString('ko-KR', { timeZone: 'Asia/Seoul', hour: '2-digit', minute: '2-digit' })} 뒤에 다시 해 주세요.`);
}
function validArgs(tool, args) {
  if (args === undefined) return {};
  if (!args || typeof args !== 'object' || Array.isArray(args)) throw new ToolError('입력값을 확인해 주세요.');
  for (const key of Object.keys(args)) if (!(key in tool.input)) throw new ToolError(`모르는 입력값: ${key}`);
  for (const key of tool.required || []) if (args[key] === undefined || args[key] === '') throw new ToolError(`${key}가 필요합니다.`);
  for (const [key, schema] of Object.entries(tool.input)) {
    const v = args[key]; if (v === undefined) continue;
    const bad = (schema.type === 'string' && (typeof v !== 'string' || (schema.maxLength && v.length > schema.maxLength) || (schema.pattern && !new RegExp(schema.pattern).test(v)) || (schema.enum && !schema.enum.includes(v))))
      || (schema.type === 'integer' && (!Number.isSafeInteger(v) || v < (schema.minimum ?? -Infinity)))
      || (schema.type === 'boolean' && typeof v !== 'boolean')
      || (schema.type === 'object' && (!v || typeof v !== 'object' || Array.isArray(v)))
      || (schema.type === 'array' && (!Array.isArray(v) || v.length > schema.maxItems || v.some(item => !item || typeof item !== 'object' || Object.entries(schema.items.properties).some(([k, s]) => item[k] === undefined ? schema.items.required.includes(k) : (s.type === 'string' ? typeof item[k] !== 'string' || item[k].length > s.maxLength || item[k].length < (s.minLength || 0) : !Number.isSafeInteger(item[k]) || item[k] < s.minimum)))));
    if (bad) throw new ToolError(`${key} 값을 확인해 주세요.`);
  }
  return args;
}

async function callTool(context, params) {
  const tool = TOOLS.find(t => t.name === params?.name);
  if (!tool || !visible(tool, context.scopes)) return fail('이 연결에서 쓸 수 없는 도구입니다.');
  try {
    const args = validArgs(tool, params.arguments);
    if (tool.write) await spendWrite(context.env, context.clientId);
    return await tool.run(context, args);
  } catch (error) {
    if (error instanceof ToolError) return fail(error.message);
    console.error('YebaeOn MCP tool failed:', tool.name, error?.name || 'Error');
    return fail('서버 작업을 완료하지 못했습니다. 잠시 후 다시 시도해 주세요.');
  }
}
const rpcError = (id, code, message) => ({ jsonrpc: '2.0', id: id ?? null, error: { code, message } });
async function answer(context, message) {
  if (!message || message.jsonrpc !== '2.0' || typeof message.method !== 'string') return rpcError(message?.id, -32600, 'Invalid Request');
  const { id, method: name, params } = message;
  if (id === undefined) return null;  // 알림(notifications/*)은 답하지 않는다.
  const result = r => ({ jsonrpc: '2.0', id, result: r });
  if (name === 'initialize') return result({ protocolVersion: VERSIONS.includes(params?.protocolVersion) ? params.protocolVersion : '2025-06-18', capabilities: { tools: { listChanged: false } }, serverInfo: { name: 'yebaeon', title: '예배온', version: '1.0.0' },
    instructions: '예배온은 교회 ProPresenter 6 문서·예배 순서를 보관하고 교회 Mac과 맞추는 서버다. 문서 글을 고치기 전에 yebaeon_read_document로 [번호]와 version을 읽는다. 원격 명령은 교회 Mac에서 지원 시간을 연 동안만 된다.' });
  if (name === 'ping') return result({});
  if (name === 'tools/list') return result({ tools: listing(context.scopes) });
  if (name === 'tools/call') return result(await callTool(context, params));
  if (name === 'resources/list') return result({ resources: [] });
  if (name === 'prompts/list') return result({ prompts: [] });
  return rpcError(id, -32601, 'Method not found');
}

export function mcpHandler(api) {
  return {
    async fetch(request, env, ctx) {
      if (request.method !== 'POST') return json({ error: 'method_not_allowed', message: 'POST로 보내 주세요.' }, 405, { Allow: 'POST' });
      let body;
      try {
        const text = await request.text();
        if (text.length > MAX_BODY) throw new HttpError(413, 'too_large', '요청이 너무 큽니다.');
        body = JSON.parse(text);
      } catch (error) { return new Response(JSON.stringify(rpcError(null, -32700, 'Parse error')), { status: 400, headers: { ...headers, 'Content-Type': 'application/json' } }); }
      const scopes = ctx.auth?.scope || [], props = ctx.props || {};
      const user = { id: 'mcp:' + (ctx.auth?.clientId || 'client'), author: props.author || 'Claude', device: null, mcp: true, mcpAdminUntil: ctx.auth?.expiresAt || 0 };
      const context = { env, scopes, clientId: ctx.auth?.clientId || 'client', call: caller(api, env, new URL(request.url).origin, user) };
      const replies = (await Promise.all((Array.isArray(body) ? body : [body]).map(m => answer(context, m)))).filter(Boolean);
      if (!replies.length) return new Response(null, { status: 202, headers });
      return new Response(JSON.stringify(Array.isArray(body) ? replies : replies[0]), { headers: { ...headers, 'Content-Type': 'application/json' } });
    }
  };
}
