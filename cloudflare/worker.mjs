import { deviceSession, sync2Route } from './sync2.mjs';
import { remoteSupportRoute } from './remote-support.mjs';
import { batchesRoute } from './sync-batches.mjs';
import { appUpdateRoute } from './app-update.mjs';
import { adminConfigured, adminRoute, emptyTrashRoute, requireAdmin } from './admin.mjs';
import { OAuthProvider } from '@cloudflare/workers-oauth-provider';
import { d1KV } from './oauth-kv.mjs';
import { SCOPES, connectHandler, connectionsRoute } from './mcp-connect.mjs';
import { mcpHandler } from './mcp.mjs';
import { orphansRoute } from './orphans.mjs';
import { categoriesRoute } from './categories.mjs';
import { editingRoute } from './editing.mjs';
import { mediaPathsRoute } from './ledger.mjs';
import { refreshCategories } from './document-category.mjs';
import {dropboxRoute} from './dropbox.mjs';
import { measuredDB } from './db-cost.mjs';
import {inventoryRoute} from './inventory.mjs';
import {syncObservationsRoute} from './sync-observations.mjs';
import { bootstrapPlaylist } from './playlist-bootstrap.mjs';
import { activityRoute } from './activity.mjs';
import { recordSync, statusRoute } from './status.mjs';
import { ensureSchema } from './schema.mjs';
import { configured, requireSession, sessionRoute } from './auth.mjs';
import { playlistsRoute } from './playlists.mjs';
import { documentsRoute } from './documents.mjs';
import { indexSearch } from './document-search.mjs';
import { mediaReferencesRoute, mediaRoute } from './media-assets.mjs';
import { favoritesRoute } from './favorites.mjs';
import { songbookRoute } from './songbook.mjs';
import { templatesRoute } from './templates.mjs';
import { discordInteractionsRoute, questionsRoute } from './questions.mjs';
import { HttpError, headers, json, method, sameOrigin } from './http.mjs';
// Claude 연결(MCP)이 쓸 수 있는 경로. 휴지통 비우기·고아 그림·카테고리 정책 같은 나머지는 막는다.
const MCP_PATHS = /^\/api\/(status|documents(\/[^/]+(\/(content|state))?)?|playlists(\/[0-9a-f-]{36}\/plan)?|sync\/devices(\/[0-9a-f]{32}\/(review|commands))?|sync\/revisions(\/[0-9a-f-]{36}(\/(content|resolve))?)?)$/;
// 기존 API. 사람은 쿠키 세션, 교회 Mac은 장치 열쇠, Claude 연결은 mcp.mjs가 만든 사용자(mcpUser)로 들어온다.
async function api(request, env, mcpUser = null) {
    let pathname, costDB;
    try { pathname = decodeURIComponent(new URL(request.url).pathname); } catch (_) { return json({ error: 'not_found', message: '없는 요청입니다.' }, 404); }
    const resource = pathname === '/resources' || pathname.startsWith('/resources/');
    try {
      if (mcpUser && !MCP_PATHS.test(pathname)) throw new HttpError(403, 'mcp_forbidden', 'Claude 연결로는 할 수 없는 작업입니다.');
      if (pathname === '/api/health') {
        method(request, ['GET', 'HEAD']);
        return request.method === 'HEAD' ? new Response(null, { headers }) : json({ ok: true, service: 'yebaeon', mode: 'document-library' });
      }
      const route = /^\/api\/documents(?:\/([^/]+)(?:\/(content|versions|usage|policy|state|rename))?)?$/.exec(pathname);
      const playlist = /^\/api\/playlists(?:\/([^/]+)(?:\/(content|versions|plan|nodes|archive|restore|structure|trash|untrash|rename))?)?$/.exec(pathname);
      const media = /^\/api\/media(?:\/([a-f0-9]{64})(?:\/(content|protection|thumbnail))?)?$/.exec(pathname);
      const dropbox = /^\/api\/dropbox\/(config|list|file)$/.exec(pathname);
      const mediaReferences = pathname === '/api/media/references', mediaPaths = pathname === '/api/media/paths';
      const admin = /^\/api\/admin(\/trash|\/orphans|\/connections)?$/.exec(pathname), categories = /^\/api\/categories(?:\/([^/]{1,40}))?$/.exec(pathname), editing = pathname === '/api/editing';
      const questions = /^\/api\/questions(?:\/([^/]+))?$/.exec(pathname);
      const songbook = /^\/api\/songbook(?:\/(pairs|candidates|lyrics-only|groups))?$/.exec(pathname);
      const userTemplates = /^\/api\/templates(?:\/([0-9a-f-]{36}))?$/.exec(pathname);
      const appUpdate = /^\/api\/sync\/app(\/download)?$/.exec(pathname);
      const remote = /^\/api\/sync\/devices\/([0-9a-f]{32})\/(status|support|commands|review)(?:\/([^/]+))?$/.exec(pathname);
      const batches = /^\/api\/sync\/batches(?:\/([0-9a-f-]{36}|targets)(?:\/(append))?)?$/.exec(pathname);
      const sync2 = /^\/api\/sync\/(devices|changes|manifest|usage|revisions|ledger)(?:\/([0-9a-f-]{32,36}|purge)(?:\/(applied|content|resolve))?)?$/.exec(pathname);
      if (pathname !== '/api/session' && pathname !== '/api/status' && pathname !== '/api/activity' && pathname !== '/api/playlist-bootstrap' && pathname !== '/api/search-index' && pathname !== '/api/sync-observations' && pathname !== '/api/inventory' && !resource && !route && !playlist && !media && !mediaReferences && !mediaPaths && !admin && !categories && !editing && !userTemplates && pathname !== '/api/favorites' && !songbook && !dropbox && !sync2 && !batches && !remote && !appUpdate && !questions && pathname !== '/api/discord/interactions') throw new HttpError(404, 'not_found', '없는 요청입니다.');
      // Discord가 보내는 상호작용은 세션이 아니라 Discord 서명으로 확인한다.
      if (pathname === '/api/discord/interactions') { await ensureSchema(env.DB); return await discordInteractionsRoute(request, env); }
      if (!configured(env)) {
        if (pathname === '/api/session' && request.method === 'GET') return json({ authenticated: false, ready: false });
        throw new HttpError(503, 'setup_required', '서버의 공용 비밀번호 설정이 아직 완료되지 않았습니다.');
      }
      await ensureSchema(env.DB.rawDB || env.DB);
      costDB=measuredDB(env.DB.rawDB || env.DB,route ? `documents/${route[2]|| (route[1] ? "item" : "list")}` : playlist ? `playlists/${playlist[2]|| (playlist[1] ? "item" : "list")}` : media ? `media/${media[2]|| (media[1] ? "item" : "list")}` : resource ? "resource" : questions ? `questions/${questions[1] ? "item" : "list"}` : songbook ? `songbook/${songbook[1]||request.method}` : pathname);
      env={...env,DB:costDB};
      if (pathname === '/api/session') {
        const response = await sessionRoute(request, env);
        if (response.ok && request.method === 'GET' && (request.headers.get('User-Agent') || '').startsWith('YebaeOn-Sync/')) {
          const user = await requireSession(request, env).catch(() => null);
          if (user) await recordSync(request, env, user, 'connect').catch(() => {});
        }
        return response;
      }
      // 상주 Sync는 장치 열쇠(Bearer)로, 사람은 쿠키 세션으로 들어온다.
      const user = mcpUser || await deviceSession(request, env) || await requireSession(request, env);
      if (appUpdate) return await appUpdateRoute(request, env, !!appUpdate[1]);
      if (remote) return await remoteSupportRoute(request, env, user, remote[1], remote[2], remote[3]);
      if (batches) return await batchesRoute(request, env, user, batches[1], batches[2]);
      if (sync2) return await sync2Route(request, env, user, sync2[1], sync2[2], sync2[3]);
      if (admin) return admin[1] === '/connections' ? await connectionsRoute(request, env, user, oauthFor(new URL(request.url).origin).options) : admin[1] === '/orphans' ? await orphansRoute(request, env, user) : admin[1] ? await emptyTrashRoute(request, env, user) : await adminRoute(request, env, user);
      if (categories) return await categoriesRoute(request, env, user, categories[1]);
      if (editing) return await editingRoute(request, env, user);
      if (questions) return await questionsRoute(request, env, user, questions[1]);
      if (pathname === '/api/favorites') return await favoritesRoute(request, env, user);
      if (songbook) return await songbookRoute(request, env, user, songbook[1]);
      if (userTemplates) return await templatesRoute(request, env, user, userTemplates[1]);
      if (mediaPaths) return await mediaPathsRoute(request, env, user);
      if (route || playlist) await refreshCategories(env.DB);
      if(dropbox)return await dropboxRoute(request,env,dropbox[1]);
      if(pathname==='/api/inventory')return await inventoryRoute(request,env,user);
      if(pathname==='/api/sync-observations')return await syncObservationsRoute(request,env,user);
      if(pathname==='/api/search-index'){method(request,['POST']);sameOrigin(request);await requireAdmin(request,env,user);return json(await indexSearch(env,8,new URL(request.url).searchParams.get('after')||''));}
      if (pathname === '/api/playlist-bootstrap') return await bootstrapPlaylist(request, env, user);
      if (resource) {
        method(request, ['GET', 'HEAD']);
        const response = await env.ASSETS.fetch(request);
        const secured = new Response(response.body, response);
        // 내용 해시 이름의 폰트는 바뀌지 않으므로 브라우저에 오래 둔다. 나머지(목록·성경·템플릿·이름 고정 폰트)는 쓸 때마다 ETag로 바뀌었는지 묻는다.
        secured.headers.set('Cache-Control', response.ok && /^\/resources\/[0-9a-f]{16}\.woff2$/.test(pathname) ? 'private, max-age=31536000, immutable' : 'private, no-cache');
        return secured;
      }
      if (pathname === '/api/activity') return await activityRoute(request, env, user);
      if (pathname === '/api/status') return await statusRoute(request, env);
      if (mediaReferences) return await mediaReferencesRoute(request,env,user);
      if (media) return await mediaRoute(request,env,user,media[1],media[2]);
      if (route && !route[1] && request.method === 'GET' && !new URL(request.url).searchParams.has('after')) await recordSync(request, env, user, 'compare').catch(() => {});
      if (playlist) return await playlistsRoute(request, env, user, playlist[1], playlist[2]);
      return await documentsRoute(request, env, user, route[1], route[2]);
    } catch (error) {
      if (error instanceof HttpError) return json({ error: error.code, message: error.message }, error.status, error.headers);
      console.error('YebaeOn API operation failed:', error?.name || 'Error');
      return json({ error: 'server_error', message: '서버 작업을 완료하지 못했습니다. 내 편집 내용을 보관하고 다시 시도해 주세요.' }, 503);
    } finally { costDB?.report(); }
}

// Claude 연결: 등록·허락 창(/connect)·열쇠 발급(/oauth/token)·MCP(/mcp). 열쇠 정보는 D1 표 하나(yebaeon_oauth_kv)에 둔다.
// 열쇠는 사이트 주소의 /mcp에만 맞으므로 주소마다 설정을 하나씩 만든다.
const providers = new Map();
function oauthFor(origin) {
  if (!providers.has(origin)) {
    if (providers.size >= 4) providers.clear();
    const options = {
      apiRoute: '/mcp', apiHandler: mcpHandler(api), defaultHandler: { fetch: connectHandler },
      authorizeEndpoint: '/connect', tokenEndpoint: '/oauth/token', clientRegistrationEndpoint: '/oauth/register',
      scopesSupported: SCOPES.map(s => s.name), resourceMetadata: { resource: origin + '/mcp', resource_name: '예배온' }
    };
    providers.set(origin, { options, provider: new OAuthProvider(options) });
  }
  return providers.get(origin);
}
const connector = pathname => pathname === '/mcp' || pathname === '/connect' || pathname.startsWith('/oauth/') || pathname.startsWith('/.well-known/oauth-');

export default {
  async fetch(request, env, ctx) {
    let pathname;
    try { pathname = decodeURIComponent(new URL(request.url).pathname); } catch (_) { return json({ error: 'not_found', message: '없는 요청입니다.' }, 404); }
    if (connector(pathname)) {
      if (!configured(env) || !adminConfigured(env)) return json({ error: 'setup_required', message: '서버의 관리 비밀번호 설정이 아직 완료되지 않았습니다.' }, 503);
      await ensureSchema(env.DB);
      const db = measuredDB(env.DB, pathname === '/mcp' ? 'mcp' : 'oauth');
      try { return await oauthFor(new URL(request.url).origin).provider.fetch(request, { ...env, DB: db, OAUTH_KV: d1KV(db) }, ctx); } finally { db.report(); }
    }
    const resource = pathname === '/resources' || pathname.startsWith('/resources/');
    if (!resource && pathname !== '/api' && !pathname.startsWith('/api/')) return env.ASSETS.fetch(request);
    return api(request, env);
  }
};


