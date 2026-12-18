// Claude 연결(OAuth)이 쓰는 저장소. workers-oauth-provider는 KV 꼴(get·put·delete·list)을 요구하는데,
// 새 KV 이름공간을 만들지 않고 D1 표 하나에 담는다. 토큰·코드·비밀은 라이브러리가 해시·암호화해서 넘긴다.
// 만료된 줄은 읽을 때 없는 것으로 보고, 같은 연결의 새 토큰을 쓸 때 그 연결의 만료 토큰을 지운다.
export const OAUTH_KV_TABLE = `CREATE TABLE IF NOT EXISTS yebaeon_oauth_kv (key TEXT PRIMARY KEY, value TEXT NOT NULL, expires_at INTEGER, metadata TEXT)`;
const now = () => Math.floor(Date.now() / 1000);
const alive = 'AND (expires_at IS NULL OR expires_at>?)';
function expiry(options) {
  if (Number.isFinite(options?.expiration)) return Math.floor(options.expiration);
  if (Number.isFinite(options?.expirationTtl)) return now() + Math.max(60, Math.floor(options.expirationTtl));
  return null;
}
// 접두사 다음 문자열(범위 끝). 'abc' → 'abd'.
const after = prefix => prefix ? prefix.slice(0, -1) + String.fromCharCode(prefix.charCodeAt(prefix.length - 1) + 1) : null;

export function d1KV(db) {
  return {
    async get(key, options) {
      const row = await db.prepare(`SELECT value FROM yebaeon_oauth_kv WHERE key=? ${alive}`).bind(key, now()).first();
      if (!row) return null;
      const type = typeof options === 'string' ? options : options?.type;
      return type === 'json' ? JSON.parse(row.value) : row.value;
    },
    async put(key, value, options) {
      const text = typeof value === 'string' ? value : new TextDecoder().decode(value);
      const metadata = options?.metadata === undefined ? null : JSON.stringify(options.metadata);
      const statements = [db.prepare('INSERT OR REPLACE INTO yebaeon_oauth_kv(key,value,expires_at,metadata) VALUES (?,?,?,?)').bind(key, text, expiry(options), metadata)];
      const grant = /^(token:.+:)[^:]+$/.exec(key)?.[1];
      if (grant) statements.push(db.prepare('DELETE FROM yebaeon_oauth_kv WHERE key>=? AND key<? AND expires_at IS NOT NULL AND expires_at<=?').bind(grant, after(grant), now()));
      await db.batch(statements);
    },
    async delete(key) { await db.prepare('DELETE FROM yebaeon_oauth_kv WHERE key=?').bind(key).run(); },
    async list(options = {}) {
      const prefix = options.prefix || '', limit = Math.min(1000, Math.max(1, Number(options.limit) || 1000)), cursor = options.cursor || '';
      const end = after(prefix);
      const rows = (await db.prepare(`SELECT key,expires_at,metadata FROM yebaeon_oauth_kv WHERE key>=? ${end ? 'AND key<?' : ''} AND key>? ${alive} ORDER BY key LIMIT ?`)
        .bind(prefix, ...(end ? [end] : []), cursor, now(), limit + 1).all()).results;
      const keys = rows.slice(0, limit).map(r => ({ name: r.key, ...(r.expires_at ? { expiration: r.expires_at } : {}), ...(r.metadata ? { metadata: JSON.parse(r.metadata) } : {}) }));
      const complete = rows.length <= limit;
      return { keys, list_complete: complete, ...(complete ? {} : { cursor: keys.at(-1).name }) };
    }
  };
}
