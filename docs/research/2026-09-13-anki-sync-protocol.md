# AnkiWeb 동기화 프로토콜 및 컬렉션 스키마 조사

- 조사일: 2026-09-13
- 대상 버전: Anki **26.08.1** (buildhash `39e4b0b4`), 동기화 프로토콜 **v11**, 컬렉션 스키마 **18**
- 목적: `emacs-anki`가 Python `anki` 패키지 없이 순수 Emacs Lisp로 AnkiWeb 동기화를 구현할 수 있는지 판단할 근거 확보
- 근거 등급 표기: **[확인]** 실행/소스로 직접 확인 · **[추정]** 근거는 있으나 직접 확인하지 못함 · **[불명]** 확인 못함

## 조사 방법과 그 한계

`refs/anki-linux/app_packages/anki/` 에는 `.py` 소스가 없고 `.pyc`만 있으며, 동기화 로직은 Python이 아니라
Rust(`rslib`)에서 `_rsbridge.so`로 넘어간다. 따라서 근거는 세 경로로 수집했다.

1. **번들 바이너리 직접 실행** — `refs/anki-linux/python/bin/python3` + `sys.path`에 `app_packages` 주입.
   - `*_pb2.pyc` 안의 직렬화된 protobuf FileDescriptor를 로드해 `.proto` 정의 복원 **[확인]**
   - 실제 `collection.anki2` 생성 후 `sqlite_master` 덤프 **[확인]**
2. **`_rsbridge.so` 문자열 추출** — `strings`로 Rust 소스 경로와 문자열 리터럴(`https://sync.ankiweb.net/`,
   `sync/hostKey`, `applyGraves`, `sanityCheck2`, `msync/mediaChanges`, `anki-sync`, `decoding zstd body` 등)
   을 확인해, 아래 GitHub 소스가 실제로 이 빌드에 들어 있음을 교차 검증 **[확인]**
3. **`ankitects/anki` 태그 `26.08.1` 소스** — `wiki_fetch`로 수집(모든 URL은 wiki `captures/urls/`에 저장됨)

> **주의**: 아래 프로토콜 기술은 Anki가 배포하는 **레퍼런스 sync server(`rslib/src/sync/http_server/`)와
> 클라이언트(`rslib/src/sync/http_client/`)** 의 동작이다. AnkiWeb 프로덕션 서버는 비공개이며, 클라이언트 코드가
> 그 서버와 통신하도록 작성되어 있으므로 프로토콜은 동일하다고 보는 것이 합리적이지만, 서버 측 관용도
> (예: 구버전 sync version 수용 여부)는 **[추정]** 이다.

---

## 확인된 사실

### 1. 동기화 프로토콜 버전과 엔드포인트

**[확인] 프로토콜 버전 상수** — `rslib/src/sync/version.rs`

| 상수 | 값 | 의미 |
|---|---|---|
| `SYNC_VERSION_MIN` | 8 | 서버가 수용하는 최저 버전 (`SYNC_VERSION_08_SESSIONKEY`) |
| `SYNC_VERSION_09_V2_SCHEDULER` | 9 | 클라이언트가 v2 스케줄러 지원함을 표시 |
| `SYNC_VERSION_10_V2_TIMEZONE` | 10 | v2 타임존 처리 지원 표시. **multipart + gzip 경로의 마지막 버전** |
| `SYNC_VERSION_11_DIRECT_POST` | 11 | `SYNC_VERSION_MAX`. 2023-01 도입. multipart+gzip → **헤더 + zstd** 로 전환, 미디어 동기화용 별도 세션키 폐지, 스키마 18 업/다운로드 지원, `hostNum` 폐지하고 리다이렉트로 대체 |

동일 파일의 분기 로직 **[확인]**:
- `is_multipart()` == `v < 11`, `is_zstd()` == `v >= 11`
- `collection_schema()` → multipart이면 `SchemaVersion::V11`, 아니면 `SchemaVersion::V18`
  (풀 싱크로 주고받는 `.anki2` 파일의 스키마를 결정)

**[확인] 기본 엔드포인트** — `rslib/src/sync/http_client/mod.rs`
```
auth.endpoint.unwrap_or_else(|| Url::try_from("https://sync.ankiweb.net/").unwrap())
```
`_rsbridge.so` 문자열에도 `https://sync.ankiweb.net/` 가 그대로 존재한다 **[확인]**.

**[확인] 경로 규칙**
- 컬렉션: `base.join("sync/").join(method)` → `<base>/sync/<method>` (`collection/protocol.rs::AsSyncEndpoint`)
- 미디어: `base.join("msync/").join(method)` → `<base>/msync/<method>` (`media/protocol.rs`)
- 서버 라우터(`http_server/routes.rs`): 컬렉션·미디어 모두 `POST /{method}`.
  단 `/msync/begin`은 레거시 호환으로 `GET`(쿼리스트링 `k`, `v`)도 받는다. 헬스체크는 `/health` (GET).

**[확인] 메서드 이름** (camelCase, `SyncMethod` enum)
```
hostKey  meta  start  applyGraves  applyChanges  chunk  applyChunk
sanityCheck2  finish  abort  upload  download
```
`MediaSyncMethod`:
```
begin  mediaChanges  uploadChanges  downloadFiles  mediaSanity
```
두 목록 모두 `_rsbridge.so` 문자열 테이블에서 그대로 확인된다 **[확인]**.

**[확인] 버전 협상 방식** — 협상이 아니라 **클라이언트 선언**이다.
- 클라이언트는 매 요청의 `anki-sync` 헤더에 `v`를 싣고, `meta` 요청 본문에도 `v`를 넣는다.
- 서버는 `server_meta()`에서 `SYNC_VERSION_MIN..=SYNC_VERSION_MAX` 범위를 벗어나면 **HTTP 501**
  (`"unsupported version"`)을 반환한다 (`collection/meta.rs`).
- 서버가 클라이언트 버전이 낮아 기능을 못 쓴다고 판단하면 `meta` 응답의 `msg`에 문구를 담고
  `cont=false`로 중단시킨다 (예: `"Your client does not support the v2 scheduler"`).

**[확인] 엔드포인트 리다이렉트** — `hostNum` 대신 HTTP **308 Permanent Redirect** + `Location` 헤더를 쓴다.
`meta_with_redirect()`가 308을 받으면 `Location`을 새 엔드포인트로 저장하고 `meta`를 재시도한다
(`collection/meta.rs`, `http_client/io_monitor.rs::map_redirect_to_error`).

### 2. 인증

**[확인] hostKey 취득** — `rslib/src/sync/login.rs`

```
POST <base>/sync/hostKey
요청 본문(JSON):  {"u": "<username>", "p": "<password>"}
응답 본문(JSON):  {"key": "<hostKey>"}
```
`HostKeyRequest`는 `#[serde(rename = "u")]` / `#[serde(rename = "p")]`, `HostKeyResponse`는 필드명 `key`.

이 요청 시점에는 `HttpSyncClient.sync_key`가 빈 문자열이다("Set to the empty string for initial login").
즉 `anki-sync` 헤더의 `k`가 빈 문자열인 채로 전송된다 **[확인]**.

**[확인] 이후 요청에서의 전달 방식** — 전용 HTTP 헤더 `anki-sync` 에 JSON을 문자열로 담는다.
`rslib/src/sync/request/header_and_stream.rs`:
```rust
pub static SYNC_HEADER_NAME: HeaderName = HeaderName::from_static("anki-sync");

pub struct SyncHeader {
    #[serde(rename = "v")] pub sync_version: SyncVersion, // u8
    #[serde(rename = "k")] pub sync_key: String,          // hostKey
    #[serde(rename = "c")] pub client_ver: String,
    #[serde(rename = "s")] pub session_key: String,
}
```
`http_client/mod.rs`에서:
```rust
.header(&SYNC_HEADER_NAME, serde_json::to_string(&header).unwrap())
```
따라서 실제 헤더 값은 `{"v":11,"k":"<hostKey>","c":"...","s":"<skey>"}` 형태의 **JSON 문자열** 이다 **[확인]**.

- `s` (session key): `simple_session_id()` = `rand::random::<u32>()`를 base62(`a-zA-Z0-9`) 로 변환한 문자열.
  클라이언트 인스턴스당 1개를 만들어 세션 내내 재사용한다. 서버는 상태 있는 메서드
  (`start`/`applyGraves`/`applyChanges`/`chunk`/`applyChunk`/`sanityCheck2`/`finish`)에서 동시 접근 검사에 쓴다
  (`collection/start.rs::ServerSyncState`, `http_server/handlers.rs`) **[확인]**.
  `skey`가 비어 있으면 `"missing skey"` 400 **[확인]**.
- `c` (client version): `sync_client_version_short()` = `"{version},{buildhash},{platform}"`.
  `meta` 요청 본문의 `cv`는 `sync_client_version()` = `"anki,{version} ({buildhash}),{platform}"` 로 형식이 다르다
  (`rslib/src/version.rs`) **[확인]**.

### 3. 페이로드 인코딩

**결론: 와이어 포맷은 protobuf가 아니라 JSON이다.** **[확인]**

- `SyncRequest::json()` → `serde_json::from_slice`, `IntoSyncRequest` → `serde_json::to_vec`
  (`rslib/src/sync/request/mod.rs`)
- `SyncResponse::try_from_obj` → `serde_json::to_vec`, `SyncResponse::json()` → `serde_json::from_slice`
  (`rslib/src/sync/response.rs`)
- protobuf(`anki/sync.proto`)는 **Rust 백엔드 ↔ Python/TS 프론트엔드 사이의 IPC 전용**이며
  네트워크 와이어에는 등장하지 않는다. 복원한 서비스 정의를 보면 `SyncLogin`, `SyncCollection`,
  `FullUploadOrDownload` 같은 **백엔드 호출 API**만 있고 `hostKey`/`meta`/`chunk` 같은 프로토콜 단계가 없다 **[확인]**.

**[확인] 압축 (sync version 11 경로)**
- **요청**: 본문 전체를 zstd로 압축. `Content-Type: application/octet-stream`.
  `http_client/io_monitor.rs::zstd_request_with_timeout`:
  ```rust
  let request_body_stream = encode_zstd_body_stream(...);
  request.header(CONTENT_TYPE, "application/octet-stream")
         .body(Body::wrap_stream(request_body_stream))
  ```
  압축 구현은 `async_compression::tokio::bufread::ZstdEncoder` (기본 레벨) **[확인]**.
- **응답**: 서버가 zstd로 압축하고, **압축 전 크기**를 `anki-original-size` 헤더에 실어 보낸다
  (`response.rs::ORIGINAL_SIZE`, `make_response()`). 클라이언트는 이 헤더가 없으면
  `"missing original size"` 로 실패한다 **[확인]**.
- 서버 수신 측은 `decode_zstd_body_for_server()`로 풀며, 압축 해제 후 크기를
  `MAXIMUM_SYNC_PAYLOAD_BYTES_UNCOMPRESSED`(기본 100MB × 3 = 300MB)로 제한한다 **[확인]**.
- 업로드 한도: `MAX_SYNC_PAYLOAD_MEGS` 환경변수, 기본 100(MB) (`request/mod.rs`, 매뉴얼에서도 동일 언급) **[확인]**.

**[확인] 레거시 경로 (sync version ≤ 10) — 압축 생략 가능**

서버의 `SyncRequest::from_request`는 `anki-sync` 헤더가 **없으면** `multipart/form-data`로 폴백한다
(`request/mod.rs`). `request/multipart.rs`의 필드 해석:

| 필드 | 의미 |
|---|---|
| `c` | 압축 플래그. **`compressed = (c != "0")`** — 즉 `c=0`이면 `data`를 gzip 없이 평문으로 받는다 |
| `k` 또는 `sk` | hostKey |
| `s` | session key |
| `v` | 미디어 클라이언트 버전 |
| `data` | 본문 (비어 있으면 `{}` 로 간주 — AnkiDroid 다운로드 호환) |

이 경로로 들어온 요청은 `sync_version`이 무조건 `SyncVersion(10)`으로 고정된다. 그리고
`SyncResponse::make_response(sync_version)`은 `is_zstd()`(v≥11)가 아니면 **압축하지 않은 원본 바이트**를
반환한다 (`response.rs`). 따라서 **레거시 multipart 경로에서는 요청·응답 양쪽 모두 무압축 JSON이 가능하다** **[확인]**.

같은 이유로 `download` 핸들러는 `req.sync_version.collection_schema()`를 쓰므로,
레거시 경로에서는 **스키마 11** 컬렉션 파일을 내려준다 (`http_server/handlers.rs`) **[확인]**.

이는 Emacs Lisp 구현에서 결정적으로 중요한 탈출구다(아래 난이도 평가 참조).
다만 AnkiWeb 프로덕션 서버가 이 레거시 경로를 아직 받아주는지는 **[불명]**.

### 4. 동기화 단계

**[확인] 전체 흐름 판정** — `collection/normal.rs::sync()` + `collection/status.rs::online_sync_status_check()`

1. 로컬 `SyncMeta` 수집 → `POST /sync/meta` 로 서버 meta 취득 (308이면 리다이렉트 후 재시도)
2. `remote.cont == false` 면 `msg`를 띄우고 중단
3. 클라이언트/서버 시계 차이가 **300초** 초과면 `ClockIncorrect` 에러로 중단 **[확인]**
4. `SyncMeta::compared_to_remote()` 로 필요한 동작 결정:
   - `remote.mod == local.mod` → **NoChanges**
   - `remote.scm != local.scm` → **FullSyncRequired** (`upload_ok = !local.empty || remote.empty`,
     `download_ok = !remote.empty || local.empty`)
   - 그 외 → **NormalSyncRequired**

**[확인] 증분 동기화 단계 순서** — `normal_sync_inner()`
```
1. start            POST /sync/start        → 서버의 삭제 목록(Graves) 수신
   applyGraves(반복) POST /sync/applyGraves  → 로컬 삭제 목록을 250개씩 전송
2. applyChanges     POST /sync/applyChanges → notetype/deck/deck_config/tag(+conf,crt) 일괄 교환
3. chunk(반복)      POST /sync/chunk        → 서버→로컬 revlog/cards/notes 스트림, done=true까지
4. applyChunk(반복) POST /sync/applyChunk   → 로컬→서버 스트림, done=true까지
5. sanityCheck2     POST /sync/sanityCheck2 → 카운트 비교
6. finish           POST /sync/finish       → 서버 mtime(ms) 수신, 로컬에 반영
```
실패 시 로컬 트랜잭션 롤백 + `POST /sync/abort`. sanity check 실패면 `set_schema_modified()`를 호출해
다음 동기화를 풀 싱크로 강제한다 **[확인]**.

**[확인] 각 단계 페이로드**

`meta` 요청: `MetaRequest { "v": <u8>, "cv": "<client version>" }`

`meta` 응답: `SyncMeta` (`collection/meta.rs`)
```
mod      : i64 (ms)   컬렉션 수정 시각
scm      : i64 (ms)   스키마 수정 시각
usn      : i32
ts       : i64 (s)    서버 현재 시각
msg      : string     서버 메시지
cont     : bool       계속 진행 가능 여부
hostNum  : u32        (sync version 11 미만 전용, deprecated)
empty    : bool       카드가 하나도 없음
media_usn: i32
```
> 주의: `media_usn`은 rename이 없어 JSON 키가 그대로 **`media_usn`** (snake_case), `hostNum`은 camelCase다.
> 한 메시지 안에 두 규약이 섞여 있으므로 손으로 구현할 때 주의해야 한다 **[확인]**.

`start` 요청: `StartRequest { "minUsn": <usn>, "lnewer": <bool>, "graves": null }`
(`graves`는 구 클라이언트/AnkiDroid 전용. 현재 클라이언트는 `None`을 보낸다) **[확인]**

`start` 응답 / `applyGraves` 요청의 `chunk`: `Graves { "cards": [id...], "decks": [id...], "notes": [id...] }`
청크 크기 `CHUNK_SIZE = 250` (`collection/graves.rs`, `collection/chunks.rs`) **[확인]**

`applyChanges` 요청: `{"changes": UnchunkedChanges}`, 응답: `UnchunkedChanges` (`collection/changes.rs`)
```
models : [NotetypeSchema11 ...]
decks  : [ [DeckSchema11 ...], [DeckConfSchema11 ...] ]   ← serde_tuple, 2원소 배열
tags   : [ "tag" ... ]
conf   : {키: 값}        ← local_is_newer 일 때만 포함
crt    : i64 (초)        ← local_is_newer 일 때만 포함
```
> **중요**: notetype/deck/deck_config는 와이어에서 **Schema 11 형식의 JSON**으로 오간다.
> 로컬 DB(스키마 18)의 protobuf blob 형식이 아니다 **[확인]**.

`chunk` 응답 / `applyChunk` 요청의 `chunk`: `Chunk` (`collection/chunks.rs`)
```
done   : bool
revlog : [RevlogEntry ...]
cards  : [CardEntry ...]     ← Serialize_tuple: 18원소 배열
notes  : [NoteEntry ...]     ← Serialize_tuple: 11원소 배열
```
빈 배열은 `skip_serializing_if`로 생략된다 **[확인]**.

`RevlogEntry` 배열 순서 (9): `id, cid, usn, ease, ivl, lastIvl, factor, time, type` **[확인]**
`CardEntry` 배열 순서 (18): `id, nid, did, ord, mtime, usn, ctype, queue, due, ivl, factor, reps, lapses, left, odue, odid, flags, data`
`NoteEntry` 배열 순서 (11): `id, guid, mid, mod, usn, tags, fields, sfld, csum, flags, data`
- `NoteEntry.fields`는 필드를 **`\x1f`(US)** 로 이어 붙인 문자열 **[확인]**
- `NoteEntry.sfld` / `csum`은 **송신 시 항상 빈 문자열**이며, 수신 측이 재계산한다
  (`From<NoteEntry> for Note` → `prepare_for_update`) **[확인]**
- `CardEntry.data`는 카드의 FSRS/커스텀 데이터가 담긴 JSON **문자열** (`card_data_string`) **[확인]**

`sanityCheck2` 요청: `{"client": SanityCheckCounts}` , 응답: `SanityCheckResponse` (`collection/sanity.rs`)
```
SanityCheckResponse: { "status": "ok"|"bad", "c": <counts|null>, "s": <counts|null> }
SanityCheckCounts (Serialize_tuple, 8원소):
  [ [new, learn, review], cards, notes, revlog, graves, models, decks, deck_config ]
```
서버는 비교 전에 `client.counts`(due 카운트)를 기본값으로 밀고 `graves`를 양쪽 다 0으로 만든다
— 스키마 17 이하 클라이언트가 중복 삭제 마커를 보낼 수 있기 때문 **[확인]**.
따라서 **실질 비교 대상은 cards, notes, revlog, models, decks, deck_config 6개 카운트뿐** **[확인]**.

`finish` 요청: `{}` (빈 맵. `EmptyInput`이 `null` 대신 `{}`를 만들도록 설계됨 — `collection/protocol.rs` 주석)
`finish` 응답: `TimestampMillis` 를 **JSON 숫자 하나로** 반환 **[확인]**
클라이언트 후처리(`collection/finish.rs`):
```rust
self.storage.set_last_sync(new_server_mtime)?;
let mut usn = state.server_usn; usn.0 += 1;
self.storage.set_usn(usn)?;
self.storage.set_modified_time(new_server_mtime)
```

**[확인] 풀 싱크 경로**
- 업로드: `POST /sync/upload`. 본문은 **`.anki2` SQLite 파일 바이트 전체**(JSON 아님).
  `before_upload()` → `close(Some(SchemaVersion::V18))`로 스키마 다운그레이드 없이 저장한 뒤 읽어서 보낸다.
  응답은 **JSON이 아닌 맨 문자열** `"OK"` 또는 에러 메시지 (`collection/upload.rs`, `response.rs::upload_response`) **[확인]**
- 다운로드: `POST /sync/download`, 본문 `{}`. 응답은 `.anki2` 파일 바이트.
  스키마 버전은 요청의 sync version으로 결정 (v11 → 18, v≤10 → 11).
  서버는 보내기 전에 `increment_usn()` 한다. 클라이언트는 받은 파일을 무결성 검사 후
  `update col set ls=mod` 를 실행하고 원자적 rename 한다 (`collection/download.rs`) **[확인]**

### 5. 미디어 동기화

**[확인] 별도 엔드포인트 계열** `<base>/msync/<method>`, 컬렉션 동기화와 같은 `anki-sync` 헤더/zstd 규약을 쓴다
(`media/protocol.rs` + `http_client/protocol.rs`가 같은 `self.request()`를 호출).

**[확인] 응답 래핑** — 미디어 응답은 `JsonResult<T>` 로 한 겹 감싼다 (`media/protocol.rs`):
```
성공: {"data": <T>, "err": ""}
실패: {"err": "<message>"}
```
`downloadFiles` 만 예외로 **zip 바이너리를 그대로** 반환한다 **[확인]**.

**[확인] 단계** (`media/syncer.rs::sync_inner`)
1. 로컬 미디어 폴더 스캔해 미디어 DB 갱신 (`ChangeTracker::register_changes`)
2. `POST /msync/begin` 본문 `{"v": "<client version>"}` → 응답 `{"usn": <i32>, "sk": "<hostKey 재전송>"}`
   (`sk`는 과거 세션키 자리였으나 지금은 hostKey를 그대로 돌려준다 — `media/begin.rs`)
3. 서버 usn ≠ 로컬 `lastUsn` 이면 `POST /msync/mediaChanges` 본문 `{"lastUsn": <i32>}` 반복 호출.
   응답은 `[[fname, usn, sha1], ...]` 배열(`MediaChange`, Serialize_tuple 3원소). 빈 배열이면 종료.
4. 필요한 파일은 `POST /msync/downloadFiles` 본문 `{"files": [fname...]}` → zip 수신.
   **한 번에 최대 25개** (`MAX_MEDIA_FILES_IN_ZIP`)
5. 업로드 대기분은 zip으로 묶어 `POST /msync/uploadChanges` (본문 = zip 바이너리) →
   응답 `[processed, current_usn]` (`MediaUploadResponse`, Serialize_tuple 2원소)
6. 뭔가 했다면 `POST /msync/mediaSanity` 본문 `{"local": <파일 수 u32>}` →
   응답 `"OK"` 또는 `"mediaSanity"` (문자열 enum). 불일치면 로컬 미디어 DB를 지우고 재동기화 강제 **[확인]**

**[확인] zip 포맷** (`media/zip.rs`) — **압축 없이(`CompressionMethod::Stored`)** 저장한다.
- 다운로드 zip: 엔트리 이름이 `"0"`, `"1"`, … 인덱스 문자열. 추가로 `_meta` 엔트리에
  `{"0": "실제파일명", "1": ...}` JSON 맵.
- 업로드 zip: 같은 인덱스 규칙 + `_meta`에 `[[actual_filename, filename_in_zip|null], ...]` 배열
  (`UploadEntry`, Serialize_tuple). `filename_in_zip`이 `null`(또는 구클라이언트의 `""`)이면 **삭제** 를 뜻한다.

**[확인] 제한값** (`media/mod.rs`)
| 항목 | 값 |
|---|---|
| `MAX_MEDIA_FILENAME_LENGTH` (클라이언트) | 120 |
| `MAX_MEDIA_FILENAME_LENGTH_SERVER` | 255 |
| `MAX_INDIVIDUAL_MEDIA_FILE_SIZE` | 100 MiB |
| `MAX_MEDIA_FILES_IN_ZIP` | 25 |
| `MEDIA_SYNC_TARGET_ZIP_BYTES` | 2.5 MB |

서버는 업로드 파일명이 NFC가 아니거나 경로 구분자를 포함하면 거부한다 **[확인]**.

**[확인] 미디어 DB 스키마** (`media/database/client/schema.sql`) — `collection.media.db2` 와 별개 파일
```sql
CREATE TABLE media (
  fname text NOT NULL PRIMARY KEY,
  csum  text,          -- null이면 삭제된 파일. 값은 sha1의 hex 문자열
  mtime int NOT NULL,  -- 삭제면 0
  dirty int NOT NULL   -- 1이면 마지막 동기화 이후 변경됨
) without rowid;
CREATE INDEX idx_media_dirty ON media (dirty) WHERE dirty = 1;
CREATE TABLE meta (dirMod int, lastUsn int);
INSERT INTO meta VALUES (0, 0);
```
PRAGMA: `page_size=4096`, `legacy_file_format=false`, `journal_mode=wal` **[확인]**

### 6. USN / mod / 충돌 해소 규칙

**[확인] USN 타입** — `Usn(pub i32)` (`rslib/src/types.rs`, `define_newtype!`). 부호 있는 32비트.

**[확인] 클라이언트 관점의 USN 규약** (`rslib/src/storage/sync.rs`)
```rust
fn usn(&self, server: bool) -> Result<Usn> {
    if server { /* select usn from col */ } else { Ok(Usn(-1)) }
}
fn pending_object_clause(self) -> &'static str {
    if self.0 == -1 { "usn = ?" } else { "usn >= ?" }
}
```
- **클라이언트에서 로컬 변경은 `usn = -1`로 기록**된다. 동기화 시 `pending_usn = Usn(-1)`로 두고
  `where usn = -1` 로 미전송 객체를 모은다.
- **서버에서는 `pending_usn = client_usn`(클라이언트가 보낸 `minUsn`)이고 `where usn >= ?`** 로 모은다.
- 객체를 서버에 보내기 직전 클라이언트는 `maybe_update_object_usns(table, ids, Some(server_usn))`로
  로컬 USN을 서버 USN으로 덮어쓴다 (`chunks.rs`, `changes.rs`) **[확인]**.
- `finish` 후 클라이언트는 `col.usn = server_usn + 1` 로 설정한다 **[확인]**.
- 서버는 `finish` 시 `increment_usn()`, 풀 다운로드 제공 시에도 `increment_usn()` 한다 **[확인]**.

**[확인] mod / scm / ls 의미** (`col` 테이블)
| 컬럼 | 의미 |
|---|---|
| `mod` | 컬렉션 마지막 수정 시각 (밀리초) |
| `scm` | 스키마 마지막 수정 시각 (밀리초). **양쪽이 다르면 증분 동기화 불가 → 풀 싱크** |
| `ls` | 마지막 동기화 시각 (밀리초) |
| `usn` | 컬렉션 레벨 USN |

**[확인] 충돌 해소 규칙**

1. **카드/노트 (`chunks.rs`)** — 수신 객체 적용 여부:
   ```rust
   let proceed = if let Some(existing) = storage.get(entry.id)? {
       !existing.usn.is_pending_sync(pending_usn) || existing.mtime < entry.mtime
   } else { true };
   ```
   즉 **로컬에 미전송 변경이 없으면 무조건 원격을 적용**하고, 미전송 변경이 있으면
   **`mtime`이 더 큰 쪽이 이긴다**. `mtime`이 같으면 로컬 유지 (엄격 부등호) **[확인]**.
2. **revlog** — 병합 판정 없이 `add_revlog_entry(entry, false)`로 그대로 삽입. revlog는 추가 전용 **[확인]**.
3. **notetype (`changes.rs::merge_notetypes`)** — `existing.mtime_secs <= remote.mtime_secs` 면 원격 채택.
   단 채택 대상인데 **필드 수 또는 템플릿 수가 다르면** `ResyncRequired` 에러를 던져 전체 재동기화를 요구한다 **[확인]**.
4. **deck (`merge_decks`)** — `existing.mtime_secs <= remote.mtime` 이면 원격 채택. 이름 충돌 시 유일화 **[확인]**.
5. **deck_config (`merge_deck_config`)** — 동일 규칙 **[확인]**.
6. **tags** — 그냥 `register_tag` 로 등록 (병합 판정 없음) **[확인]**.
7. **config (`conf`)** — `local_is_newer`인 쪽만 전체 config를 보내고, 받는 쪽은
   **전부 덮어쓴다** (`set_all_config`). 주석: "legacy clients overwrite the local items" **[확인]**.
8. **삭제(graves)** — 삭제가 수정을 이긴다. `apply_graves`는 mtime 비교 없이 제거 후 무덤 기록 **[확인]**.
9. **`local_is_newer`** = `local.mod > remote.mod` (`meta.rs`). `conf`/`crt` 전송 방향만 결정한다 **[확인]**.

**[확인] graves 테이블** — `oid, type, usn` (PK `(oid, type)`), `type`은 카드/노트/덱 구분.
`idx_graves_pending ON graves (usn)`.

### 7. 스케줄러

**[확인] 새 컬렉션의 기본값** — Anki 26.08.1로 실제 생성한 컬렉션의 `config` 테이블
```
schedVer   = 2
sched2021  = true      → v3 스케줄러 활성
creationOffset = -540  (타임존 오프셋 존재 → v2 timezone)
```
Python API 확인 결과 `col.sched_ver() == 2`, `col.v3_scheduler() == True` **[확인]**.

**[확인] FSRS 기본값** — 새 컬렉션에 `fsrs` config 키가 **존재하지 않고**, 기본 덱 프리셋의
`fsrsWeights` / `fsrsParams5` / `fsrsParams6` 가 모두 빈 배열이다.
→ **새 컬렉션에서 FSRS는 기본 비활성(SM-2 계열 v3 스케줄러)** **[확인]**.
기존 사용자가 FSRS를 켰다면 `fsrs` 키가 생기고 파라미터가 채워진다 **[추정]**.

**[확인] 동기화 정합성에 스케줄러 구현이 미치는 영향 — 결론: 낮다.**

근거:
- 동기화는 카드 상태를 **불투명한 값으로 그대로 왕복**시킨다. `CardEntry`의 18개 필드
  (`type, queue, due, ivl, factor, reps, lapses, left, odue, odid, data`)는 서버가 해석하지 않고
  저장/전달만 한다. `server_apply_chunk` → `col.apply_chunk` 는 스케줄링 계산을 하지 않는다 **[확인]**.
- FSRS 상태(memory state, desired retention, decay, last review time, custom data)는 전부
  `CardEntry.data` JSON 문자열 안에 들어간다 (`chunks.rs::From<Card> for CardEntry` → `card_data_string`) **[확인]**.
  즉 **FSRS를 구현하지 않아도 `data` 문자열을 원형 그대로 보존하면 동기화 정합성은 유지된다.**
- `sanityCheck2`가 비교하는 due 카운트(`new/learn/review`)는 **서버가 비교 전에 0으로 밀어버린다**
  (`server_sanity_check`: `client.counts = Default::default()`). 따라서 **스케줄러 큐 계산이 달라도
  sanity check는 통과한다** **[확인]**. 이것이 가장 중요한 발견이다.
- 다만 클라이언트 `sanity_check()`는 `storage.sanity_check_info()`가 채운 카운트를 보내고, 서버가
  비교하는 것은 cards/notes/revlog/models/decks/deck_config **개수**뿐이므로,
  **테이블 행 수만 정확하면 된다** **[확인]**.
- 프로토콜 버전 게이트: `meta` 응답에서 서버는 `v2_scheduler_or_later`인데 클라이언트 sync version < 9면
  거부한다. sync version 11을 선언하면 이 게이트는 통과한다 **[확인]**.

---

## 복원한 protobuf 정의

`refs/anki-linux/python/bin/python3` 로 `anki.sync_pb2.DESCRIPTOR.serialized_pb`(1777바이트)를
`FileDescriptorProto`로 파싱해 복원했다. **[확인]**

재확인 명령:
```bash
cd refs/anki-linux
./python/bin/python3 -c "
import sys; sys.path.insert(0,'app_packages')
from google.protobuf import descriptor_pb2
from anki import sync_pb2
fdp = descriptor_pb2.FileDescriptorProto()
fdp.ParseFromString(sync_pb2.DESCRIPTOR.serialized_pb)
print(fdp)"
```

**다시 강조: 이 정의들은 네트워크 와이어 포맷이 아니라 Rust 백엔드 IPC용이다.**
실제 AnkiWeb 통신은 JSON이다. 참고용으로 동기화에 관여하는 메시지만 옮긴다.

```proto
// anki/sync.proto  (package anki.sync, proto3)

message SyncAuth {
  string hkey = 1;
  optional string endpoint = 2;
  optional uint32 io_timeout_secs = 3;
}

message SyncLoginRequest {
  string username = 1;
  string password = 2;
  optional string endpoint = 3;
}

message SyncCollectionResponse {
  uint32 host_number = 1;          // deprecated (sync v11부터 308 리다이렉트로 대체)
  string server_message = 2;
  ChangesRequired required = 3;
  optional string new_endpoint = 4;
  int32 server_media_usn = 5;
  enum ChangesRequired {
    NO_CHANGES = 0; NORMAL_SYNC = 1; FULL_SYNC = 2;
    FULL_DOWNLOAD = 3; FULL_UPLOAD = 4;
  }
}

message FullUploadOrDownloadRequest {
  SyncAuth auth = 1;
  bool upload = 2;                 // true=업로드, false=다운로드
  optional int32 server_usn = 3;
}

service BackendSyncService {
  rpc SyncLogin(SyncLoginRequest) returns (SyncAuth);
  rpc SyncStatus(SyncAuth) returns (SyncStatusResponse);
  rpc SyncCollection(SyncCollectionRequest) returns (SyncCollectionResponse);
  rpc FullUploadOrDownload(FullUploadOrDownloadRequest) returns (anki.generic.Empty);
  rpc SyncMedia(SyncAuth) returns (anki.generic.Empty);
  rpc AbortSync(anki.generic.Empty) returns (anki.generic.Empty);
  rpc AbortMediaSync(anki.generic.Empty) returns (anki.generic.Empty);
  rpc MediaSyncStatus(anki.generic.Empty) returns (MediaSyncStatusResponse);
  rpc SetCustomCertificate(anki.generic.String) returns (anki.generic.Bool);
}
```
(생략: `SyncStatusResponse`, `SyncCollectionRequest`, `MediaSyncStatusResponse`, `MediaSyncProgress` —
모두 UI 진행률/상태 표시용)

**protobuf가 실제로 필요한 곳은 따로 있다.** 아래 "컬렉션 스키마"의 blob 컬럼이다.

---

## 컬렉션 스키마

Anki 26.08.1로 빈 컬렉션을 실제로 생성해 `sqlite_master`를 덤프했다 **[확인]**.
`select ver from col` → **18**.

재현 명령:
```bash
cd refs/anki-linux
./python/bin/python3 -c "
import sys; sys.path.insert(0,'app_packages')
from anki.collection import Collection
col = Collection('/tmp/x/collection.anki2'); print(col.db.scalar('select ver from col')); col.close()"
sqlite3 /tmp/x/collection.anki2 .schema
```

### 테이블

```sql
CREATE TABLE col (
  id integer PRIMARY KEY,   -- 항상 1
  crt integer NOT NULL,     -- 컬렉션 생성 시각(초). 하루 경계 계산 기준
  mod integer NOT NULL,     -- 마지막 수정(ms)
  scm integer NOT NULL,     -- 스키마 수정(ms). 서버와 다르면 풀 싱크
  ver integer NOT NULL,     -- 스키마 버전 = 18
  dty integer NOT NULL,     -- dirty. 미사용(레거시)
  usn integer NOT NULL,
  ls  integer NOT NULL,     -- 마지막 동기화(ms)
  conf  text NOT NULL,      -- 스키마 18에서는 빈 문자열 (config 테이블로 이동)
  models text NOT NULL,     -- 빈 문자열 (notetypes 테이블로 이동)
  decks  text NOT NULL,     -- 빈 문자열 (decks 테이블로 이동)
  dconf  text NOT NULL,     -- 빈 문자열 (deck_config 테이블로 이동)
  tags   text NOT NULL      -- 빈 문자열 (tags 테이블로 이동)
);

CREATE TABLE notes (
  id integer PRIMARY KEY,   -- 생성 시각(ms) = 노트 ID
  guid text NOT NULL,       -- 전역 고유 ID (동기화/임포트 매칭용)
  mid integer NOT NULL,     -- notetype id
  mod integer NOT NULL,     -- 수정 시각(초)
  usn integer NOT NULL,     -- -1이면 미전송
  tags text NOT NULL,       -- 공백으로 구분, 앞뒤에도 공백
  flds text NOT NULL,       -- 필드를 \x1f 로 연결
  sfld integer NOT NULL,    -- 정렬 필드. integer 타입 선언은 의도적(숫자 정렬)
  csum integer NOT NULL,    -- int(sha1(첫 필드)[:8], 16) — 아래에서 실측 확인
  flags integer NOT NULL,
  data text NOT NULL
);

CREATE TABLE cards (
  id integer PRIMARY KEY,   -- 생성 시각(ms)
  nid integer NOT NULL,     -- note id
  did integer NOT NULL,     -- deck id
  ord integer NOT NULL,     -- 템플릿 인덱스 (cloze면 cloze 번호-1)
  mod integer NOT NULL,     -- 수정 시각(초)
  usn integer NOT NULL,
  type integer NOT NULL,    -- 0=new 1=learning 2=review 3=relearning
  queue integer NOT NULL,   -- -3=user buried -2=sched buried -1=suspended
                            --  0=new 1=learning 2=review 3=day learn 4=preview
  due integer NOT NULL,     -- new: 위치 / review: crt 기준 일수 / learning: 유닉스 초
  ivl integer NOT NULL,     -- 간격(일)
  factor integer NOT NULL,  -- ease factor × 1000 (2500 = 250%)
  reps integer NOT NULL,
  lapses integer NOT NULL,
  left integer NOT NULL,    -- 남은 학습 스텝
  odue integer NOT NULL,    -- 필터덱 이전의 원래 due
  odid integer NOT NULL,    -- 필터덱 이전의 원래 deck id
  flags integer NOT NULL,   -- 하위 3비트가 색 플래그
  data text NOT NULL        -- JSON. FSRS memory state, decay, custom data 등
);

CREATE TABLE revlog (
  id integer PRIMARY KEY,   -- 복습 시각(ms)
  cid integer NOT NULL,     -- card id
  usn integer NOT NULL,
  ease integer NOT NULL,    -- 1..4 (리뷰), 학습 타입에 따라 의미 다름
  ivl integer NOT NULL,     -- 새 간격. 음수면 초 단위
  lastIvl integer NOT NULL, -- 이전 간격. 음수면 초 단위
  factor integer NOT NULL,
  time integer NOT NULL,    -- 소요 ms
  type integer NOT NULL     -- RevlogReviewKind. 아래 표 참조
);

CREATE TABLE graves (
  oid integer NOT NULL,     -- 삭제된 객체 id
  type integer NOT NULL,    -- GraveKind: 0=card 1=note 2=deck [확인]
  usn integer NOT NULL,
  PRIMARY KEY (oid, type)
) WITHOUT ROWID;

CREATE TABLE config (
  KEY text NOT NULL PRIMARY KEY,
  usn integer NOT NULL,
  mtime_secs integer NOT NULL,
  val blob NOT NULL         -- JSON 바이트
) without rowid;

CREATE TABLE decks (
  id integer PRIMARY KEY NOT NULL,
  name text NOT NULL COLLATE unicase,   -- 계층 구분자는 \x1f
  mtime_secs integer NOT NULL,
  usn integer NOT NULL,
  common blob NOT NULL,     -- protobuf: anki.decks.Deck.Common
  kind blob NOT NULL        -- protobuf: anki.decks.Deck.KindContainer
);

CREATE TABLE deck_config (
  id integer PRIMARY KEY NOT NULL,
  name text NOT NULL COLLATE unicase,
  mtime_secs integer NOT NULL,
  usn integer NOT NULL,
  config blob NOT NULL      -- protobuf: anki.deck_config.DeckConfig.Config
);

CREATE TABLE notetypes (
  id integer NOT NULL PRIMARY KEY,
  name text NOT NULL COLLATE unicase,
  mtime_secs integer NOT NULL,
  usn integer NOT NULL,
  config blob NOT NULL      -- protobuf: anki.notetypes.Notetype.Config
);

CREATE TABLE fields (
  ntid integer NOT NULL,
  ord integer NOT NULL,
  name text NOT NULL COLLATE unicase,
  config blob NOT NULL,     -- protobuf: anki.notetypes.Notetype.Field.Config
  PRIMARY KEY (ntid, ord)
) without rowid;

CREATE TABLE templates (
  ntid integer NOT NULL,
  ord integer NOT NULL,
  name text NOT NULL COLLATE unicase,
  mtime_secs integer NOT NULL,
  usn integer NOT NULL,
  config blob NOT NULL,     -- protobuf: anki.notetypes.Notetype.Template.Config
  PRIMARY KEY (ntid, ord)
) without rowid;

CREATE TABLE tags (
  tag text NOT NULL PRIMARY KEY COLLATE unicase,
  usn integer NOT NULL,
  collapsed boolean NOT NULL,
  config blob NULL          -- protobuf (nullable)
) without rowid;
```

인덱스 (전량) **[확인]**:
```
idx_cards_odid (odid) WHERE odid != 0
idx_decks_name (name) UNIQUE
idx_fields_name_ntid (name, ntid) UNIQUE
idx_graves_pending (usn)
idx_notes_mid (mid)
idx_notetypes_name (name) UNIQUE
idx_notetypes_usn (usn)
idx_templates_name_ntid (name, ntid) UNIQUE
idx_templates_usn (usn)
ix_cards_nid (nid)
ix_cards_sched (did, queue, due)
ix_cards_usn (usn)
ix_notes_csum (csum)
ix_notes_usn (usn)
ix_revlog_cid (cid)
ix_revlog_usn (usn)
```
그 외 `sqlite_stat1`, `sqlite_stat4`가 `analyze` 결과로 존재한다.

### 실측으로 확정한 열거값과 계산식

**[확인] `notes.csum`** — Anki 26.08.1로 노트를 실제 추가해 대조했다.
```
flds = "hello world\x1fb",  sfld = "hello world",  csum = 716074037
sha1("hello world") = 2aae6c35c94fcfb415dbe95f408b9ce91ee846ed
int("2aae6c35", 16)  = 716074037     ← 일치
```
즉 `csum = int(sha1(정렬필드)[:8], 16)`. 32비트 부호 없는 범위의 정수다.

**[확인] `graves.type` (`GraveKind`)** — `rslib/src/storage/graves/mod.rs`
```rust
enum GraveKind { Card, Note, Deck }   // 0, 1, 2
```
실측으로도 노트 삭제 시 `(oid, 0)`+`(oid, 1)` 두 행, 덱 삭제 시 `(did, 2)` 한 행이 생겼다.
같은 파일에서 `update_pending_grave_usns`는 `pending_object_clause()`가 아니라
**`update graves set usn=? where usn=-1`** 로 하드코딩되어 있다 **[확인]**.

**[확인] `cards.type` / `cards.queue`** — 번들 `anki.consts` 실측
```
CARD_TYPE_NEW=0  CARD_TYPE_LRN=1  CARD_TYPE_REV=2  CARD_TYPE_RELEARNING=3
QUEUE_TYPE_MANUALLY_BURIED=-3  QUEUE_TYPE_SIBLING_BURIED=-2  QUEUE_TYPE_SUSPENDED=-1
QUEUE_TYPE_NEW=0  QUEUE_TYPE_LRN=1  QUEUE_TYPE_REV=2
QUEUE_TYPE_DAY_LEARN_RELEARN=3  QUEUE_TYPE_PREVIEW=4
STARTING_FACTOR=2500
```

**[확인] `revlog.type` (`RevlogReviewKind`)** — `rslib/src/revlog/mod.rs`
| 값 | Rust 이름 | 의미 |
|---|---|---|
| 0 | `Learning` | 학습 |
| 1 | `Review` | 복습 |
| 2 | `Relearning` | 재학습 |
| 3 | `Filtered` | 필터덱/조기 복습 (구 "Cram"/"Early"). `factor == 0`이면 cramming |
| 4 | `Manual` | 수동 (set due date / reset). `factor == 0`이면 reset |
| 5 | `Rescheduled` | 설정 변경에 따른 재스케줄 |

> **주의 — 이름 불일치 [확인]**: 번들 Python `anki.consts`는 `REVLOG_CRAM=3`, `REVLOG_RESCHED=4`
> 까지만 정의하고 5가 없다. Python 쪽 `REVLOG_RESCHED`(4)는 Rust의 `Manual`(4)에 해당한다.
> **DB에 실제로 들어가는 값은 Rust 열거형이 기준이므로 Python 상수 이름을 믿으면 안 된다.**

**[확인] `RevlogEntry` 와이어 표현** — `Serialize_tuple` 9원소 JSON 배열
```
[ id, cid, usn, ease, ivl, lastIvl, factor, time, type ]
```
- `ease` = `button_chosen` (u8). **0이면 수동 재스케줄** (평가 버튼을 누른 것이 아님)
- `ivl` / `lastIvl` = 양수면 일, **음수면 초** (i32)
- `factor` = ease factor ×10 (2500 = 250%). FSRS 활성 시에는 difficulty를 100~1100으로 정규화해 넣는다
- `time` = 응답 소요 밀리초 (u32)

### blob 컬럼이 protobuf임을 실제로 검증

**[확인]** 생성한 컬렉션의 각 blob을 해당 protobuf 메시지로 파싱해 성공했다.

| 테이블.컬럼 | 원시 바이트 (선두) | 파싱 결과 |
|---|---|---|
| `decks.common` | `08 01 10 01` | `anki.decks.Deck.Common` → `study_collapsed: true, browser_collapsed: true` |
| `decks.kind` | `0a 02 08 01` | `anki.decks.Deck.KindContainer` → `normal { config_id: 1 }` |
| `notetypes.config` | `1a 94 01 .card {...` | `anki.notetypes.Notetype.Config` → `css, latex_pre, latex_post, reqs, original_stock_kind` |
| `deck_config.config` | `0a 08 00 00 80 3f ...` | `anki.deck_config.DeckConfig.Config` → `learn_steps, relearn_steps, new_per_day, ...` |
| `fields.config` | `1a 05 Arial 20 14 ...` | `anki.notetypes.Notetype.Field.Config` → `font_name, font_size, id` |
| `templates.config` | `0a 09 {{Front}} ...` | `anki.notetypes.Notetype.Template.Config` → `q_format, a_format, id` |

**결론: 스키마 18 로컬 DB를 직접 읽고 쓰려면 protobuf 인코더/디코더가 필요하다.**
반대로 **와이어 프로토콜(`applyChanges`)은 Schema 11 JSON**이므로, 네트워크 쪽만 보면 protobuf가 필요 없다 **[확인]**.

---

## Emacs Lisp 구현 관점의 난이도 평가

전제: 로컬 Emacs 환경 실측 **[확인]**
```
emacs        = 29.4
zlib         = t            (zlib-decompress-region 사용 가능 — 압축 해제만, gzip/zlib)
sqlite       = t            (sqlite-open 등 내장 SQLite 사용 가능)
zstd-fn      = nil          (zstd 관련 내장 함수 없음)
json-parse   = t            (json-parse-string / json-serialize 내장, C 구현)
gnutls       = 사용 가능      (url.el HTTPS 가능)
module-file-suffix = .so    (동적 모듈 로드 가능)
외부 바이너리: /usr/bin/zstd 존재
```

| 항목 | 난이도 | 근거 |
|---|---|---|
| **HTTPS POST + 커스텀 헤더** | 쉬움 | `url-retrieve` + `url-request-extra-headers`로 `anki-sync` 헤더 전송 가능. gnutls 사용 가능. 바이너리 본문은 `url-request-data`에 unibyte 문자열로 넣으면 된다. 안정성을 원하면 `curl` 서브프로세스가 더 쉽다 |
| **JSON 직렬화/역직렬화** | 쉬움 | `json-parse-string` / `json-serialize` 내장(C). 단 `\x1f` 구분자와 unibyte 처리에 주의 |
| **SQLite 읽기/쓰기** | 쉬움 | Emacs 29+ 내장 `sqlite-open`/`sqlite-select`/`sqlite-execute`. blob은 unibyte 문자열로 오간다 |
| **zstd (sync v11 경로)** | 보통 — **순수 elisp로는 사실상 불가** | `zlib-decompress-region`은 gzip/zlib 전용이고 zstd를 못 읽는다. 내장 zstd 함수 없음(`zstd-decompress-region` 미정의). 압축(compress) 함수는 zlib조차 없다. → **외부 `zstd` 바이너리를 `call-process-region`으로 파이프하거나 동적 모듈 필요**. 순수 elisp로 zstd 인코더/디코더를 쓰는 것은 (FSE/Huffman/시퀀스 디코딩 구현이라) 현실적이지 않다 |
| **zstd를 아예 피하기 (sync v10 multipart)** | 보통 | **[확인]** 레퍼런스 서버는 `anki-sync` 헤더가 없으면 multipart로 폴백하고, `c=0`이면 무압축 `data`를 받는다. 응답도 v10이면 무압축. 즉 압축 없이 전 과정 가능. multipart/form-data 바디를 손으로 조립하는 것은 elisp로 어렵지 않다. **단 AnkiWeb이 이를 허용하는지는 [불명]** |
| **protobuf — 와이어 프로토콜용** | 불필요 | **[확인]** 와이어는 전부 JSON. protobuf 불필요 |
| **protobuf — 스키마 18 로컬 DB용** | 어려움 | `decks.common/kind`, `notetypes.config`, `deck_config.config`, `fields.config`, `templates.config`, `tags.config` 가 전부 protobuf blob **[확인]**. proto3 와이어 포맷 자체는 단순(varint + length-delimited)이라 elisp 디코더는 쓸 만하지만, `DeckConfig.Config`는 필드가 50개가 넘고 float/packed repeated/enum이 섞여 있어 **정확한 인코더**를 만드는 비용이 크다. 특히 float32 packed(`00 00 80 3f`)를 elisp에서 바이트로 굽는 것은 `bindat`으로 가능하나 손이 많이 간다 |
| **protobuf를 아예 피하기 (스키마 11 유지)** | 보통 | **[확인]** 레거시 경로로 풀 다운로드를 받으면 스키마 11 `.anki2`가 온다. 스키마 11은 `col.models`/`col.decks`/`col.dconf`/`col.conf`가 **전부 JSON 텍스트**이므로 protobuf가 전혀 필요 없다. 증분 동기화의 `applyChanges`도 원래 Schema11 JSON이므로 자연스럽게 맞물린다. **단 AnkiWeb 허용 여부 [불명]**, 그리고 이 컬렉션을 데스크톱 Anki로 열면 스키마 18로 업그레이드되며 `scm`이 바뀌어 풀 싱크가 유발된다 **[추정]** |
| **증분 동기화 단계 구현 (meta/start/graves/changes/chunk/sanity/finish)** | 보통 | 단계 수가 12개지만 각각 단순한 JSON 요청/응답이다. 까다로운 부분은 (a) `Serialize_tuple` 구조체들이 **JSON 배열**이라는 점 (`CardEntry` 18원소, `NoteEntry` 11원소, `SanityCheckCounts` 8원소, `DecksAndConfig` 2원소, `MediaChange` 3원소, `UploadEntry` 2원소), (b) `SyncMeta`에서 `hostNum`(camel)과 `media_usn`(snake)이 섞이는 점, (c) `finish` 응답이 JSON 숫자 스칼라라는 점, (d) `upload` 응답이 JSON이 아니라 맨 문자열 `"OK"`라는 점 |
| **USN / 충돌 규칙 구현** | 보통 | 규칙 자체는 명확하고 위에 전부 기술함. `usn = -1` 관례와 `finish` 후 `usn = server_usn + 1` 만 정확히 지키면 된다 |
| **sanity check 통과** | 보통 | 서버가 비교하는 것은 cards/notes/revlog/models/decks/deck_config **행 수 6개**뿐이다 (due 카운트와 graves는 서버가 0으로 밀어버림) **[확인]**. 로컬 테이블 행 수만 맞으면 통과한다 — 스케줄러 구현과 무관 |
| **스케줄러 (SM-2/FSRS)** | 동기화에는 불필요 | **[확인]** 카드 상태는 불투명하게 왕복하고 FSRS 상태는 `CardEntry.data` JSON 문자열에 들어간다. 그 문자열을 훼손하지 않고 보존하면 정합성 유지. 다만 **로컬에서 복습을 하려면** 스케줄러가 필요하다(그건 동기화와 별개 문제) |
| **미디어 동기화** | 보통 | zip이 **무압축 Stored**라서 elisp로 조립/해체 가능(로컬 헤더 + 중앙 디렉터리 + EOCD). 손으로 짜기 싫으면 `unzip`/`zip` 서브프로세스. sha1은 Emacs 내장 `secure-hash` 사용 가능 |
| **풀 업로드/다운로드** | 보통 | 본문이 `.anki2` 파일 바이트 전체. 무결성 검사는 서버가 한다. 100MB 한도 주의 |
| **전체 프로젝트로서** | **보통 ~ 어려움** | 프로토콜은 전부 JSON이라 알고리즘적 난관은 없다. **유일한 하드 블로커는 zstd이며 외부 바이너리 1개로 해결된다.** 두 번째 부담은 스키마 18의 protobuf blob인데, 레거시 스키마 11 경로를 쓰거나 elisp 디코더를 작성해 회피 가능. **"사실상 불가"에 해당하는 항목은 없다.** |

### 권장 구현 전략 (판단 근거 요약)

두 갈래가 있고, 각각의 비용은 위 표대로다.

**A. sync version 11 (현행 경로)**
- 필요한 외부 의존: `zstd` 바이너리 1개 (또는 동적 모듈). `call-process-region`으로 stdin/stdout 파이프.
- 로컬 저장소를 스키마 18 `.anki2`로 유지하려면 protobuf blob 처리 필요 → elisp protobuf 코덱 작성.
- 로컬 저장소를 **자체 포맷(org/자체 sqlite)** 으로 두고 와이어에서만 Schema11 JSON을 다루면
  **protobuf가 전혀 필요 없다.** 단 풀 다운로드로 받는 스키마 18 파일을 읽어야 할 때는 필요.
- 장점: 현행 프로토콜이라 서버 호환성 걱정이 없다.

**B. sync version 10 (레거시 multipart)**
- 압축 불필요(`c=0`), 응답도 무압축, 풀 싱크 파일은 스키마 11 JSON.
- 즉 **외부 바이너리 0개, protobuf 0줄로 동기화가 가능**하다.
- 단점: **AnkiWeb 프로덕션이 아직 받아주는지 확인되지 않았다 [불명]**. 레퍼런스 서버는
  `SYNC_VERSION_MIN = 8`이라 받아준다 **[확인]**. 또 v10을 선언하면 `hostNum` 기반 구식 라우팅에
  걸릴 수 있고, 서버가 `cont=false`로 거부할 여지도 있다 **[추정]**.

현실적인 순서는 **(1) 자체 호스팅 sync server(`anki --syncserver`)로 B를 검증 →
(2) AnkiWeb 상대로 B가 되는지 실측 → (3) 안 되면 A + `zstd` 바이너리** 이다.

---

## 실측 부록 — 2026-09-14, 실제 클라이언트 통신 캡처

Anki 26.8.1 클라이언트를 번들 레퍼런스 서버에 붙이고, 그 사이에 zstd를 푸는
로깅 프록시를 두어 증분 동기화 전 단계를 캡처했다. 아래는 **추론이 아니라 관측된
바이트**다. AnkiWeb 계정은 쓰지 않았다(로컬 `probe:probe`).

```
start        REQ {"minUsn":2,"lnewer":false,"graves":null}
             RES {"cards":[],"decks":[],"notes":[]}
applyGraves  REQ {"chunk":{"cards":[1789313144391],"decks":[],"notes":[1789313144391]}}
             RES null
applyChanges REQ {"changes":{conf,crt,decks,models,tags}}     ← lnewer=true일 때
             RES {"decks":[[...],[...]],"models":[],"tags":[]} ← 서버가 최신이면 conf,crt 추가
chunk        REQ {"_pad":null}
             RES {"done":true,"cards":[...],"notes":[...]}     ← 빈 배열은 생략됨
applyChunk   REQ {"chunk":{"done":true,"cards":[...],"notes":[...]}}
sanityCheck2 REQ {"client":[[0,0,0],5,5,0,2,6,6,1]}
             RES {"status":"ok","c":[...],"s":[...]}
finish       REQ {"_pad":null}
             RES 1789313154849                                  ← JSON 숫자 스칼라
```

이 캡처로 닫힌 미지 항목:

- **#4 `conf`의 와이어 표현** — 임의 키를 가진 평범한 JSON 객체다(관측 21개 키,
  `_deck_<id>_lastNotetype` 같은 동적 키 포함). 보내는 쪽이 최신일 때만 실린다.
- **#5 Schema11 필드 목록** — 덱 키 관측:
  `browserCollapsed collapsed conf desc desiredRetention dyn extendNew extendRev
   id lrnToday mod name newLimit newLimitToday newToday revToday reviewLimit
   reviewLimitToday timeToday usn`
- **#8 sanity 카운트** — 8원소
  `[[new,learn,review], cards, notes, revlog, graves, models, decks, deck_config]`.
  서버가 응답에서 graves를 0으로 밀어버리는 것을 실제로 확인했다(요청 2 → 응답 0).

조사에 **없던** 사실 두 가지:

- `chunk`와 `finish`의 요청 본문은 `{}`가 아니라 **`{"_pad":null}`** 이다.
- `Chunk`의 빈 배열은 생략된다. 서버가 보낼 것이 없으면 응답은 `{"done":true}` 하나뿐이다.

`CardEntry`(18원소)와 `NoteEntry`(11원소)의 순서는 조사 기술과 일치했고,
`NoteEntry`의 `sfld`/`csum`이 **빈 문자열로 전송**되며 `tags`가 양쪽에 공백을 두른
문자열(`" mytag other::nested "`), `flds`가 U+001F로 이어진 문자열인 것도 관측됐다.

여전히 미지: **#7 revlog PK 충돌 처리.** 캡처에서 revlog 행이 생기지 않아 관측하지
못했다.

## 불명 / 추가 조사 필요

1. **AnkiWeb 프로덕션 서버가 sync version 10(multipart+무압축)을 아직 수용하는가.**
   가장 중요한 미확인 항목. 레퍼런스 서버 코드는 수용하지만 AnkiWeb은 비공개이고, 구버전 클라이언트를
   언제든 잘라낼 수 있다. 실제 계정으로 `POST https://sync.ankiweb.net/sync/hostKey` 를
   multipart(`c=0`)로 보내 확인해야 한다. **[불명]**
2. **AnkiWeb이 `c=0` 무압축 요청을 받아도, 응답을 정말 무압축으로 주는가.**
   레퍼런스 서버는 `make_response(sync_version)` 로직상 그렇지만 AnkiWeb은 리버스 프록시가 끼어 있을 수 있다. **[불명]**
3. **AnkiWeb의 실제 호스트 리다이렉트 동작.** `meta`에 308 + `Location`이 오는 구체적 조건(계정 샤딩,
   지역)과 그 URL 형태를 확인하지 못했다. 코드상 존재는 확인 **[확인]**, 실제 값은 **[불명]**.
4. **`col.conf` / `config` 테이블 값의 정확한 와이어 표현.** `UnchunkedChanges.conf`는
   `HashMap<String, serde_json::Value>`인데, 로컬 `config.val`은 JSON 바이트 blob이다.
   `get_all_config()`/`set_all_config()`의 변환 세부(키 이름 그대로인지, usn 처리)를 소스로 확인하지 못했다. **[불명]**
5. **`NotetypeSchema11` / `DeckSchema11` / `DeckConfSchema11`의 전체 JSON 필드 목록.**
   `applyChanges`로 실제 주고받는 형태를 정확히 알아야 하는데, 이번 조사에서 해당 파일
   (`rslib/src/notetype/schema11.rs`, `rslib/src/decks/schema11.rs`, `rslib/src/deckconfig/schema11.rs`)을
   가져오지 않았다. 구현 착수 전 필수 후속 조사. **[불명]**
6. **`CardEntry.data` JSON의 정확한 키 목록.** `card_data_string()` (`rslib/src/storage/card/data.rs`)
   미확인. `_rsbridge.so` 문자열에 `pos`, `memory_state`, `decay`, `last_review_time`, `custom_data` 등이
   보이지만 정확한 직렬화 키/생략 규칙은 **[불명]**.
7. **`chunk`의 `revlog` 배열에 `usn`이 서버 USN으로 덮여 나가는지.** `get_chunk()`에서
   revlog도 `maybe_update_object_usns`를 거치는 것은 확인했으나 **[확인]**, 수신 측 `merge_revlog`는
   비교 없이 무조건 삽입한다. 동일 `id`(=복습 시각 ms)가 양쪽에 있을 때 SQLite PK 충돌을
   `add_revlog_entry(entry, false)`가 어떻게 처리하는지(무시/치환) 미확인. **[불명]**
8. **`sanity_check_info()`가 세는 정확한 대상.** 서버가 비교하는 6개 카운트에 어떤 WHERE 절이 붙는지
   (예: 기본 덱/기본 notetype 포함 여부) 확인하지 못했다. `rslib/src/storage/sqlite.rs` 계열 확인 필요. **[불명]**
9. **Emacs에서 `url.el`이 바이너리 요청 본문과 응답을 손상 없이 다루는지.**
   coding-system 관련 함정이 알려져 있다. 실측 필요. 대안으로 `curl` 서브프로세스. **[불명]**
10. **FSRS가 기본 활성인 조건.** 새 컬렉션은 비활성임을 확인했으나 **[확인]**,
    최근 버전에서 신규 사용자에게 온보딩 중 켜주는지 여부는 **[불명]**.
11. **AnkiWeb 계정의 2단계 인증/OAuth.** `hostKey`가 평문 username/password를 받는데,
    2FA가 걸린 계정에서 어떻게 동작하는지 **[불명]**.
12. **동시 동기화 충돌 시 서버 응답.** `.so`에 `"active sync with different key"`,
    `"aborting active sync"` 문자열이 있으나 HTTP 상태 코드와 본문 형태를 확인하지 못했다. **[불명]**
13. **`ORIGINAL_SIZE`(`anki-original-size`) 헤더를 클라이언트도 요청에 붙여야 하는가.**
    코드상 클라이언트는 붙이지 않고 서버도 요구하지 않는다 **[확인]** 이지만,
    AnkiWeb이 요구할 가능성은 **[불명]**.

---

## 근거 파일 목록

**로컬 (실행/덤프로 확인)**
- `/home/gglee/emacs-anki/refs/anki-linux/python/bin/python3` — 번들 Python 3.13
- `/home/gglee/emacs-anki/refs/anki-linux/app_packages/anki/sync_pb2.pyc` — protobuf 디스크립터 복원 대상
- `/home/gglee/emacs-anki/refs/anki-linux/app_packages/anki/_rsbridge.so` — Rust 문자열/경로 교차 검증
- `/home/gglee/emacs-anki/refs/anki-linux/app_packages/anki/buildinfo.pyc` — `26.08.1 / 39e4b0b4`

**외부 (wiki_fetch로 수집, `captures/urls/` 저장)** — 모두 `ankitects/anki` 태그 `26.08.1`
```
rslib/src/sync/collection/protocol.rs      rslib/src/sync/collection/meta.rs
rslib/src/sync/collection/normal.rs        rslib/src/sync/collection/start.rs
rslib/src/sync/collection/graves.rs        rslib/src/sync/collection/changes.rs
rslib/src/sync/collection/chunks.rs        rslib/src/sync/collection/sanity.rs
rslib/src/sync/collection/finish.rs        rslib/src/sync/collection/status.rs
rslib/src/sync/collection/upload.rs        rslib/src/sync/collection/download.rs
rslib/src/sync/request/mod.rs              rslib/src/sync/request/header_and_stream.rs
rslib/src/sync/request/multipart.rs        rslib/src/sync/response.rs
rslib/src/sync/version.rs                  rslib/src/sync/login.rs
rslib/src/sync/http_client/mod.rs          rslib/src/sync/http_client/protocol.rs
rslib/src/sync/http_client/io_monitor.rs   rslib/src/sync/http_server/routes.rs
rslib/src/sync/http_server/handlers.rs     rslib/src/sync/media/mod.rs
rslib/src/sync/media/protocol.rs           rslib/src/sync/media/begin.rs
rslib/src/sync/media/changes.rs            rslib/src/sync/media/syncer.rs
rslib/src/sync/media/upload.rs             rslib/src/sync/media/sanity.rs
rslib/src/sync/media/zip.rs                rslib/src/sync/media/database/client/mod.rs
rslib/src/sync/media/database/client/schema.sql
rslib/src/storage/sync.rs                  rslib/src/storage/graves/mod.rs
rslib/src/revlog/mod.rs                    rslib/src/types.rs
rslib/src/version.rs
https://docs.ankiweb.net/sync-server.html
```
