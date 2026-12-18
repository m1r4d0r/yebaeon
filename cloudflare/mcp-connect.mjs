import { AuthorizationError, getOAuthApi } from '@cloudflare/workers-oauth-provider';
import { d1KV } from './oauth-kv.mjs';
import { HttpError, bodyJSON, headers, json, method, sameOrigin } from './http.mjs';
import { checkAdminPassword, requireAdmin } from './admin.mjs';
import { authorName } from './auth.mjs';

// Claude 연결 창(/connect). 관리자 비밀번호를 확인하고, 기록 이름과 허락할 범위를 고른 뒤 Claude에 열쇠를 넘긴다.
// 연결은 모두 관리자 한 사람(CONNECT_USER)의 것으로 묶어 Studio 관리 창에서 한 번에 보고 끊는다.
export const CONNECT_USER = 'yebaeon-admin';
export const SCOPES = [
  { name: 'read', label: '읽기', text: '현황·점검 목록·문서 검색과 글·예배 순서·원격 지원 기록·보관본을 읽습니다.', fixed: true },
  { name: 'library', label: '문서 고치기', text: '문서 글을 고쳐 저장하고, 보관함·휴지통으로 옮기고, 교회 Mac 보관본을 채택하거나 버립니다.' },
  { name: 'remote', label: '교회 Mac 원격 지원', text: '지원 시간이 열려 있을 때 확인·전체 확인·안내 문구와 정리 창 단추(서버·Mac에 덮어쓰기와 Mac 파일 지우기 빼고)를 보냅니다.' },
  { name: 'remote_files', label: '교회 Mac 파일 덮기·지우기', text: '지원 시간 안에서 Mac 파일을 서버 것으로 덮거나 Mac 쪽 파일을 휴지통에 넣고, 강제 맞추기·되돌리기·적용을 보냅니다.', off: true }
];
const esc = value => String(value).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
// 이 창만의 보안 머리글. 허락 뒤 Claude 주소로 넘어가야 하므로 form-action은 두지 않는다.
const pageHeaders = { ...headers, 'Content-Type': 'text/html; charset=utf-8', 'X-Frame-Options': 'DENY', 'Content-Security-Policy': "default-src 'none'; style-src 'self'; img-src 'self'; base-uri 'none'; frame-ancestors 'none'" };

function page({ about, handle, error = '', author = 'Claude', chosen = null }) {
  const scopes = SCOPES.map(s => {
    const on = s.fixed || (chosen ? chosen.includes(s.name) : !s.off);
    return `<label class="scope"><input type="checkbox" name="scope" value="${s.name}"${on ? ' checked' : ''}${s.fixed ? ' disabled' : ''}><span><b>${esc(s.label)}</b> ${esc(s.text)}</span></label>`;
  }).join('');
  return `<!doctype html><html lang="ko"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>예배온 · Claude 연결</title><link rel="stylesheet" href="/connect.css"></head><body><main>
<h1>Claude 연결</h1>
<p class="who"><b>${esc(about.clientName)}</b>이(가) 예배온을 쓰려고 합니다. 허락하면 <b>${esc(about.redirectHost)}</b>로 열쇠가 갑니다.</p>
${about.redirectIsLoopback ? '<p class="warn">이 컴퓨터 안의 프로그램으로 가는 연결입니다. 직접 연 연결이 아니면 거절하세요.</p>' : ''}
${error ? `<p class="error" role="alert">${esc(error)}</p>` : ''}
<form method="post">
<input type="hidden" name="handle" value="${esc(handle)}">
<label class="field">관리자 비밀번호<input type="password" name="password" autocomplete="current-password" required autofocus></label>
<label class="field">기록 이름<input name="author" value="${esc(author)}" maxlength="40" required></label>
<fieldset><legend>허락할 일</legend>${scopes}</fieldset>
<div class="actions"><button name="decision" value="deny" formnovalidate>거절</button><button name="decision" value="approve" class="primary">허락</button></div>
</form></main></body></html>`;
}

async function render(request, oauth, extra = {}) {
  const authRequest = await oauth.parseAuthRequest(request), about = await oauth.describeConsent(authRequest), begun = await oauth.beginConsent(authRequest);
  const out = new Headers(begun.headers); for (const [k, v] of Object.entries(pageHeaders)) out.set(k, v);
  return new Response(page({ about, handle: begun.handle, ...extra }), { status: extra.error ? 400 : 200, headers: out });
}
const redirect = (location, extra) => { const out = new Headers(extra); out.set('Location', location); out.set('Cache-Control', 'no-store'); return new Response(null, { status: 302, headers: out }); };

export async function connectHandler(request, env) {
  const url = new URL(request.url), oauth = env.OAUTH_PROVIDER;
  if (url.pathname !== '/connect') return json({ error: 'not_found', message: '없는 요청입니다.' }, 404);
  try {
    if (request.method === 'GET') return await render(request, oauth);
    if (request.method !== 'POST') return json({ error: 'method_not_allowed', message: '지원하지 않는 요청입니다.' }, 405, { Allow: 'GET, POST' });
    if (!request.headers.get('Content-Type')?.startsWith('application/x-www-form-urlencoded')) throw new HttpError(415, 'form_required', '연결 창에서 다시 시도해 주세요.');
    const form = await request.formData(), handle = String(form.get('handle') || '');
    if (form.get('decision') === 'deny') { const denied = await oauth.denyConsent(request, handle); return new Response(null, { status: 302, headers: denied.headers }); }
    const chosen = ['read', ...form.getAll('scope').map(String).filter(name => SCOPES.some(s => s.name === name && !s.fixed))];
    const typed = String(form.get('author') || '');
    let author;
    try { author = authorName(typed); await checkAdminPassword(request, env, String(form.get('password') || '')); }
    catch (error) { if (error instanceof HttpError) return await render(request, oauth, { error: error.message, author: typed.slice(0, 40), chosen }); throw error; }
    const approved = await oauth.approveConsent(request, handle, { scope: chosen });
    const done = await oauth.completeAuthorization({ request: approved.request, userId: CONNECT_USER, metadata: { author, connectedAt: new Date().toISOString() }, scope: chosen, props: { author } });
    return redirect(done.redirectTo, approved.headers);
  } catch (error) {
    if (error instanceof AuthorizationError) {
      if (error.redirectTo) return redirect(error.redirectTo);
      return new Response(`<!doctype html><html lang="ko"><head><meta charset="utf-8"><title>예배온 · Claude 연결</title><link rel="stylesheet" href="/connect.css"></head><body><main><h1>Claude 연결</h1><p class="error">연결 요청을 열 수 없습니다. Claude에서 연결을 다시 시작해 주세요.</p></main></body></html>`, { status: 400, headers: pageHeaders });
    }
    if (error instanceof HttpError) return json({ error: error.code, message: error.message }, error.status, error.headers);
    throw error;
  }
}

// Studio 관리 창의 Claude 연결 목록과 끊기. 끊으면 그 연결의 열쇠가 모두 바로 못 쓰게 된다.
export async function connectionsRoute(request, env, user, options) {
  method(request, ['GET', 'DELETE']);
  if (request.method === 'DELETE') sameOrigin(request);
  await requireAdmin(request, env, user);
  const oauth = getOAuthApi(options, { ...env, OAUTH_KV: d1KV(env.DB) });
  if (request.method === 'DELETE') {
    const id = (await bodyJSON(request))?.id;
    if (typeof id !== 'string' || !/^[\w-]{1,128}$/.test(id)) throw new HttpError(400, 'bad_connection', '끊을 연결을 골라 주세요.');
    await oauth.revokeGrant(id, CONNECT_USER);
    return json({ revoked: id });
  }
  const grants = [];
  let cursor;
  do { const page = await oauth.listUserGrants(CONNECT_USER, { cursor, limit: 50 }); grants.push(...page.items); cursor = page.cursor; } while (cursor && grants.length < 200);
  const connections = await Promise.all(grants.map(async g => {
    const client = await oauth.lookupClient(g.clientId).catch(() => null);
    return { id: g.id, client: client?.clientName || g.clientId, author: g.metadata?.author || '', scope: g.scope || [], createdAt: g.createdAt ? new Date(g.createdAt * 1000).toISOString() : null };
  }));
  return json({ connections: connections.sort((a, b) => String(b.createdAt).localeCompare(String(a.createdAt))) });
}
