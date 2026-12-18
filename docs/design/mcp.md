# Claude 연결(MCP)

Claude 앱이 예배온을 커넥터로 쓴다. 문서 글 고치기, 교회 Mac 보관본 정리, 점검 목록 읽기, 원격 지원 명령을 Claude 대화에서 한다.

## 연결

- 커넥터 주소: `https://<사이트>/mcp`. Claude 앱 설정 › 커넥터 › 사용자 지정 커넥터 추가에 넣는다.
- Claude가 `/oauth/register`로 등록(DCR)한 뒤 `/connect` 연결 창을 연다. 창에서 **관리자 비밀번호**, **기록 이름**(기본 `Claude`), 허락할 일을 고른다.
- 허락할 일(scope): `read` 읽기(늘 켬) · `library` 문서 고치기 · `remote` 교회 Mac 원격 지원 · `remote_files` Mac 파일 덮기·지우기(기본 꺼짐).
- 열쇠는 1시간, 갱신 열쇠는 30일(`@cloudflare/workers-oauth-provider` 1.5.0 기본값). 열쇠 정보는 D1 `yebaeon_oauth_kv` 한 표에 둔다(KV 이름공간을 새로 만들지 않음).
- 연결은 모두 관리자(`yebaeon-admin`) 것으로 묶는다. Studio 설정·관리 › 설정 › 'Claude 연결'에서 목록을 보고 [연결 끊기]를 누르면 그 연결의 열쇠가 바로 못 쓰게 된다.
- 연결 창은 Worker가 직접 그린다(`cloudflare/mcp-connect.mjs`, `web-editor/connect.css`). 허락 뒤 Claude 주소로 넘어가야 하므로 이 창의 CSP에는 `form-action`이 없다. `frame-ancestors 'none'`.

## 도구

모든 도구는 기존 API 경로를 같은 Worker 안에서 부른다(`cloudflare/mcp.mjs`의 `caller`). 버전 확인·기록·비용 측정이 Studio에서 할 때와 같다. 고친 기록은 연결할 때 적은 이름으로 남는다. 연결은 관리자 확인을 받은 사람으로 친다(열쇠가 살아 있는 동안).

| 도구 | 범위 | 하는 일 |
|---|---|---|
| `yebaeon_status` | read | 서버·Sync 현황 |
| `yebaeon_mac_review` | read | 교회 Mac 점검 목록(글) |
| `yebaeon_search_documents` | read | 문서 찾기(100개씩) |
| `yebaeon_read_document` | read | 문서 정보와 장별 글상자 `[번호]` 글, 옛 버전 |
| `yebaeon_list_playlists` · `yebaeon_playlist_plan` | read | 예배 목록, 예배 순서와 문서 상태 |
| `yebaeon_remote_log` | read | 지원 시간과 최근 원격 명령 |
| `yebaeon_list_revisions` · `yebaeon_read_revision` | read | 열린 보관본, 보관본 글과 서버 문서와 다른 글상자 |
| `yebaeon_set_document_state` | library | 보관함·휴지통 넣고 꺼내기. 예배 순서에 든 문서는 휴지통에 넣지 않고 순서 이름을 알려 준다 |
| `yebaeon_edit_document_text` | library | 글상자 통째 바꾸기(`boxes`)·찾아 바꾸기(`replace`). 서식은 앞 글자 것을 잇는다. `baseVersion`이 서버 최신일 때만 `If-Match`로 저장 |
| `yebaeon_resolve_revision` | library | 채택(문서 보관본 글을 서버 문서 새 버전으로 저장한 뒤 정리) · 버림 |
| `yebaeon_remote_command` | remote | 지원 시간 안에서 check·fullCheck·message·organizer(trash·untrash·number·image·import). `remote_files`가 있으면 force·undo·apply와 organizer server·mac·trashMac·removeNumbered도 |

- 닫아 둔 것(사용자 결정 12-18): 휴지통 비우기, 카테고리 정책, 고아 그림 정리. 도구가 없고, 연결 사용자로는 `worker.mjs`의 `MCP_PATHS` 밖 경로를 부를 수 없다(403).
- 쓰기 도구는 연결 하나당 한 시간에 30번(`yebaeon_login_limits`의 `mcp-write:<client>` 줄). 읽기는 세지 않는다.
- 글상자 읽기·고치기는 Studio의 `pp6.js`를 서버에서 그대로 불러 쓴다(`cloudflare/pp6-text.mjs`). RTF 본문 base64 부분만 바꾸고 나머지 XML은 그대로 둔다.

## 프로토콜

- `POST /mcp` JSON-RPC 2.0, 상태 없음(세션 id·SSE 없음). `initialize`·`ping`·`tools/list`·`tools/call`, 알림은 202. GET은 405.
- 프로토콜 버전은 요청한 것이 2025-11-25 · 2025-06-18 · 2025-03-26 · 2024-11-05 중이면 그대로, 아니면 2025-06-18.
- 보호 자원 정보 `/.well-known/oauth-protected-resource/mcp`, 인가 서버 정보 `/.well-known/oauth-authorization-server`는 라이브러리가 낸다. 자원 이름은 요청 주소의 `/mcp`(주소마다 설정을 따로 만든다).

## D1 비용(로컬 Miniflare 실측)

| 일 | 읽기 | 쓰기 |
|---|---|---|
| 연결 한 번(등록·창·허락·열쇠) | 약 12 | 약 13 |
| 도구 호출마다 열쇠 확인 | 1 | 0 |
| 쓰기 도구 횟수 세기 | 1 | 2 |
| 문서 찾기 | 2 | 0 |
| 문서 글 읽기 | 4 | 0 |
| 문서 글 고치기 | 약 19 | 약 16(저장 자체가 약 14) |
| 보관 상태 바꾸기 | 약 7 | 약 7 |
| 예배 순서 읽기 | 약 4 | 0 |

열쇠 갱신은 한 시간에 한 번, 몇 행이다.
