# 서드파티 Anki 구현체 조사 — 공식 `anki` 패키지 없이 백엔드를 만들기 위한 근거 자료

- 작성일: 2026-09-13
- 목적: `emacs-anki`가 공식 `anki` Python 패키지(및 `_rsbridge.so` 네이티브 백엔드) 의존을 벗어나 자체 백엔드를 구성할 때, 참고·차용 가능한 외부 구현체를 식별한다.
- 조사 범위: 1순위 `phu54321/kian`, 2순위 독립 sync 서버/클라이언트 구현체 및 Emacs Lisp 기존 자산.
- 표기 규칙: 문서로 확인한 사실과 추론을 구분하며, 확인하지 못한 항목은 **불명**으로 남긴다.

## 조사 맥락 (emacs-anki 현재 상태)

확인된 사실:

- `scripts/emacs_anki_bridge.py`는 `anki.collection.Collection`, `anki.decks_pb2`, `anki.import_export_pb2` 등 공식 패키지 API를 직접 호출한다 (해당 파일 315, 362, 780행 등).
- `refs/anki-linux/app_packages/anki/`에 공식 Anki 26.08.1 런타임이 번들되어 있고, 그 안에 `_rsbridge.so`가 포함된다. 즉 현행 공식 pylib은 Rust 백엔드의 얇은 래퍼이며, 순수 Python 재구현 대상이 아니다.
- `docs/research.md`에 "implementation direction was changed to remove runtime dependency on `refs/kian/backend`"라고 기록되어 있다. 즉 kian은 과거에 이미 참조 대상이었다가 공식 패키지로 선회한 이력이 있다.
- 저장소 루트에 `LICENSE` 파일이 없다. **이 사실은 아래 라이선스 판정에서 결정적이다.**

## kian 분석

- 저장소: https://github.com/phu54321/kian
- 조사 방법: `git clone --depth 1` 후 직접 열람 + upstream Anki와 `diff` 대조.

### 무엇을 하는 프로젝트인가

Anki2의 **대체 데스크톱 프론트엔드**다 (저장소 설명: "Alternative desktop frontend for Anki2"). 동기화 클라이언트를 새로 만든 프로젝트가 아니라, 기존 Anki 컬렉션 위에 새 UI를 얹은 것이다.

README가 명시하는 특징: 마크다운 에디터 중심 편집, 기존 노트 기반 단어 자동완성, MiniPaint 이미지 에디터 내장, 카드 추가 창 하단의 브라우저. README 첫 줄에 "Work in progress. Lots of functionalities missing!"라고 적혀 있고, "Right now kian cannot create an empty collection. Not yet implemented."라며 기존 컬렉션이 있어야만 동작한다고 밝힌다.

### 사용 언어/스택

| 층 | 스택 |
|---|---|
| 프론트엔드 | Vue 2 + TypeScript (`vue-cli-service`), Bootstrap-Vue, CodeMirror, markdown-it, summernote |
| 통신 | Socket.IO (`socket.io-client` ↔ 파이썬 `python-socketio`) |
| 백엔드 | Python 3 + aiohttp + python-socketio |
| 컬렉션 | SQLite (`collection.anki2`) |

- 포트 28735에서 aiohttp 서버가 뜨고, Socket.IO `msg` 이벤트로 JSON RPC를 주고받는다 (`backend/server.py`).
- 이는 emacs-anki의 `{"id", "api", "args"}` JSON-lines 브리지와 **구조적으로 동일한 패턴**이다.

### 핵심 발견 — `backend/anki/`는 Anki 2.1.2 pylib의 벤더링 사본이다

kian의 백엔드는 자체 Anki 구현이 **아니다**. Anki 2.1.2의 순수 Python 라이브러리(pylib)를 저장소에 그대로 복사해 넣은 것이다.

확인 근거:

- `backend/anki/__init__.py`에 `version="2.1.2"`, 저작권 표기 `Copyright: Damien Elmes <anki@ichi2.net>`.
- upstream `ankitects/anki` 태그 `2.1.2`의 파일과 직접 diff한 결과:

| 파일 | diff 결과 |
|---|---|
| `anki/sync.py` | **0줄 (완전 동일)** |
| `anki/schedv2.py` | **0줄 (완전 동일)** |
| `anki/storage.py` | **0줄 (완전 동일)** |
| `anki/consts.py` | **0줄 (완전 동일)** |
| `anki/db.py` | 1줄 (`sqlite.connect(..., check_same_thread=False)` 추가) |

- `backend/anki/` 전체에 문자열 `kian`이 단 한 번도 등장하지 않는다.

즉 **kian의 독자적 기여는 `backend/api/`, `backend/utils/`, `src/`(프론트엔드)이며, Anki 핵심 로직은 upstream 그대로다.** kian 자체 백엔드 코드는 약 1,850 LOC에 불과하다.

이 발견의 실질적 의미: kian을 참고한다는 것은 사실상 **"Anki 2.1.2 pylib을 참고한다"**는 뜻이며, kian은 그 pylib을 JSON RPC 서버로 감싸는 방법의 예제 역할을 한다.

### AnkiWeb 동기화를 실제로 구현하는가

**예. 단, 구현 주체는 upstream Anki 2.1.2 pylib이다.**

- 파일: `backend/anki/sync.py` (864줄, upstream과 바이트 동일)
- kian 자체 래퍼: `backend/api/sync.py` (aqt/sync.py의 `SyncThread`를 백그라운드 스레드로 이식한 것. 주석에 "SyncThread, from aqt/sync.py"라고 명시)

구현 방식 (모두 `backend/anki/sync.py` / `consts.py`에서 확인):

| 항목 | 값 |
|---|---|
| 프로토콜 버전 | `SYNC_VER = 9` (`consts.py:54`) |
| 컬렉션 스키마 | `SCHEMA_VERSION = 11` (`consts.py:50`) |
| 엔드포인트 베이스 | `SYNC_BASE = "https://sync%s.ankiweb.net/"` (`consts.py:53`), hostNum으로 샤드 지정 |
| 인증 | `hostKey` 호출에 `{u: 사용자, p: 비밀번호}` JSON POST → `key`(hkey) 수신. 이후 postVar `k=hkey`, `s=skey`(세션키) |
| 전송 형식 | `multipart/form-data`, 고정 boundary `Anki-sync-boundary`, 페이로드는 `name="data"` 파일 파트 |
| 압축 | gzip (`comp=6` 기본), postVar `c=1`로 압축 여부 표시 |
| 업로드 한도 | 압축 후 100MB 또는 원본 250MB 초과 시 예외 |
| 외부 의존 | `requests` 하나뿐 |

동기화 계층 구성:

- `Syncer` — 증분 동기화 상태 기계. meta → start/graves → changes → chunk 스트리밍(양방향) → sanityCheck → finish.
- `RemoteServer` — HTTP 메서드 래퍼: `hostKey`, `meta`, `start`, `applyGraves`, `applyChanges`, `chunk`, `applyChunk`, `sanityCheck2`, `finish`, `abort`.
- `FullSyncer` — 전체 업/다운로드. 업로드 성공 판정은 응답 바디가 정확히 `b"OK"`인지로 한다.
- `MediaSyncer` / `RemoteMediaServer` — 미디어 동기화. `begin`, `mediaChanges`, `uploadChanges`, ZIP 배치 (`SYNC_ZIP_SIZE = 2.5MB`, `SYNC_ZIP_COUNT = 25`).

### 이 레거시 프로토콜은 아직 살아 있는가 — 현행 Anki 소스로 교차 검증

kian이 2019년 2월에 멈춘 프로젝트이므로, 그 프로토콜이 현재도 통하는지가 재사용 판정의 핵심이다. 현행 `ankitects/anki` `main` 브랜치의 Rust 구현으로 확인했다.

`rslib/src/sync/version.rs` (https://github.com/ankitects/anki/blob/main/rslib/src/sync/version.rs):

```rust
pub const SYNC_VERSION_MIN: u8 = SYNC_VERSION_08_SESSIONKEY;   // 8
pub const SYNC_VERSION_MAX: u8 = SYNC_VERSION_11_DIRECT_POST;  // 11
```

같은 파일의 버전별 주석이 프로토콜 역사를 직접 서술한다:

- v8 (2013): 세션키 도입. "At the end of 2022, only used by 0.045% of syncers."
- v9 (2018-01): V2 스케줄러 지원 표시.
- v10 (2020-03): V2 타임존 지원 표시.
- v11 (2023-01): **"Switches from packaging messages in a multipart request with gzip to using headers and zstd"**, 미디어 동기화 세션키 폐지, 스키마 18 업/다운로드 지원, hostNum을 리다이렉트로 대체.

그리고 결정적으로:

```rust
pub fn is_multipart(&self) -> bool { self.0 < SYNC_VERSION_11_DIRECT_POST }

pub fn collection_schema(&self) -> SchemaVersion {
    if self.is_multipart() { SchemaVersion::V11 } else { SchemaVersion::V18 }
}
```

부수 확인:

- `rslib/src/sync/request/multipart.rs`가 존재하고 `SyncRequest::from_multipart`가 `request/mod.rs`에서 호출된다. 주석에 "May not be set on some requests by legacy clients", "Set by legacy clients when posting to msync/begin"이 있다.
- `rslib/src/sync/http_server/handlers.rs:182`에서 `let schema_version = req.sync_version.collection_schema();`로 클라이언트 버전에 따라 스키마를 고른다.
- `rslib/src/sync/collection/protocol.rs`의 메서드 집합(`host_key`, `meta`, `start`, `apply_graves`, `apply_changes`, `chunk`, `apply_chunk`, `sanity_check`, `finish`, `abort`, `upload`, `download`)이 Anki 2.1.2 `RemoteServer`의 메서드와 **1:1로 일치**한다.
- `rslib/src/sync/collection/upload.rs:107`에 "the legacy protocol expects this exact string" 주석이 있다 — kian의 `FullSyncer.upload()`가 검사하는 `b"OK"`와 대응한다.

**판정(문서화된 사실):** 현행 Anki 서버 구현은 `SYNC_VERSION_MIN = 8`을 받아들이며, v11 미만 클라이언트에게는 multipart+gzip 경로와 **스키마 11 컬렉션**을 그대로 제공한다. 레거시 경로는 방치된 잔재가 아니라 현재도 유지되는 1급 코드 경로다.

**추론(미검증):** `sync.ankiweb.net` 프로덕션 서버가 위 `rslib` 코드와 동일한 것을 구동하는지는 소스로 확인할 수 없다. 코드 구조상 동일 구현을 공유하는 것으로 보이나, **실제 AnkiWeb 계정으로 v9 동기화가 성공하는지는 실측 전까지 불명**이다. 이는 착수 전 반드시 검증해야 할 항목이다.

### 컬렉션 DB를 직접 읽고 쓰는가, 스키마를 어떻게 다루는가

직접 읽고 쓴다. 네이티브 확장이나 Rust 백엔드가 전혀 없다.

- `backend/anki/db.py`: 파이썬 표준 `sqlite3`의 얇은 래퍼(110줄). ORM 없음, 원시 SQL.
- `backend/anki/storage.py`: 스키마 생성·업그레이드 담당. `_createDB`, `_addSchema`, `_upgradeSchema`, `_upgrade` 보유. `SCHEMA_VERSION = 11` 미만이면 업그레이드, 초과면 거부한다.
- 즉 **빈 컬렉션 생성 능력은 pylib에 존재한다** (`storage.py:208 _createDB`). kian README가 "cannot create an empty collection"이라 한 것은 kian UI 레벨의 미구현이지 pylib의 한계가 아니다.
- 노트/카드/덱/모델/태그는 각각 `notes.py`, `cards.py`, `decks.py`, `models.py`, `tags.py`가 담당하며, 덱과 모델은 `col` 테이블의 JSON 컬럼에 저장하는 스키마 11 방식이다.
- 검색은 `find.py`(579줄)가 Anki 검색 문법을 SQL로 번역해 구현한다.

### 스케줄러를 자체 구현하는가

upstream pylib에 순수 Python으로 **완전히 포함되어 있다.**

| 파일 | 내용 | 줄 수 |
|---|---|---|
| `anki/sched.py` | v1 스케줄러 (SM-2 변형) | 1,446 |
| `anki/schedv2.py` | v2 스케줄러 (`class Scheduler: name = "std2"`) | 1,621 |

FSRS는 **없다**. FSRS는 Anki 23.10 이후 Rust 백엔드에 도입된 것으로, 2.1.2 시점에는 존재하지 않는다.

### 라이선스

- kian 저장소: **AGPL-3.0** (README "This project is licensed under AGPL.", GitHub 사이드바 "AGPL-3.0 license", 루트 `LICENSE`가 GNU AGPL v3 전문).
- 벤더링된 `backend/anki/*`: 각 파일 헤더에 `License: GNU AGPL, version 3 or later` — upstream Anki와 동일.

**즉 kian에서 가져올 수 있는 모든 코드는 AGPL-3.0-or-later다.** AGPL은 네트워크 이용자에게도 소스 제공 의무를 부과하는 강한 카피레프트다. emacs-anki 저장소에는 현재 `LICENSE` 파일이 없으므로, 코드를 차용하려면 **emacs-anki를 AGPL-3.0-or-later로 라이선싱하고 저작권·라이선스 고지를 보존해야 한다.** 이는 법적 판단이 필요한 사안이며, 본 문서는 그 결정을 대신하지 않는다.

다만 emacs-anki는 이미 공식 `anki` 패키지(동일 AGPL)에 의존하고 있어, 라이선스 성격 자체는 새로 도입되는 제약이 아니다. (참고: 단순 사용과 코드 차용은 법적으로 구분되나, 그 경계 판단은 본 문서의 범위를 벗어난다.)

### emacs-anki 관점 — 직접 재사용 가능한 부분

`backend/anki/`에서 순수 Python 핵심만 추리면 다음 규모다 (실측):

| 파일 | 줄 수 | 역할 |
|---|---|---|
| `schedv2.py` | 1,621 | v2 스케줄러 |
| `sched.py` | 1,446 | v1 스케줄러 |
| `collection.py` | 913 | 컬렉션 파사드 |
| **`sync.py`** | **864** | **AnkiWeb 동기화 전체** |
| `models.py` | 593 | 노트 타입 |
| `find.py` | 579 | 검색 |
| `media.py` | 570 | 미디어 |
| `decks.py` | 562 | 덱 |
| `utils.py` | 400 | 유틸 |
| `storage.py` | 328 | 스키마 생성·업그레이드 |
| `template/template.py` | 239 | 카드 템플릿 렌더링 |
| `cards.py` | 192 | 카드 |
| `tags.py` | 183 | 태그 |
| `notes.py` | 163 | 노트 |
| `db.py` | 110 | sqlite3 래퍼 |
| `consts.py` | 92 | 상수 |
| **합계** | **약 8,855** | |

외부 의존성 실측 (`grep`으로 전체 pylib 대조):

- `sync.py` → `requests`
- `hooks.py` → `decorator`
- `sound.py` → `pyaudio` (**불필요, 제외 가능**)
- 그 외 전부 Python 표준 라이브러리 (`sqlite3` 포함)
- `requirements.txt`의 `bs4`, `send2trash`는 pylib 핵심 경로에서 사용되지 않는다 (kian 쪽 또는 미사용).

**즉 `requests` + `decorator` + 표준 라이브러리만으로 동작하는, 네이티브 확장 없는 완전한 Anki 백엔드를 약 8,900줄로 확보할 수 있다.** 이것이 kian 조사의 최대 수확이다.

직접 재사용 후보:

1. `anki/sync.py` — AnkiWeb 동기화. 대체재를 새로 쓸 이유가 거의 없다.
2. `anki/db.py` + `anki/storage.py` — 스키마 11 생성·업그레이드. 손으로 재작성하면 오류가 잦은 부분이다.
3. `anki/schedv2.py` — v2 스케줄러. 정확한 재구현이 매우 어렵다.
4. `anki/find.py` — Anki 검색 문법 파서.
5. `anki/template/template.py` — 카드 템플릿 렌더링.

개념만 참고할 부분:

1. `backend/api/sync.py`의 `SyncThread` — 동기화를 별도 스레드로 돌리고 이벤트를 큐로 흘려 폴링하는 구조. emacs-anki의 `sync_start`/`sync_poll` API와 정확히 대응한다. 다만 `fullSyncChoice`를 `time.sleep(0.1)` 폴링으로 기다리는 구현은 그대로 쓰지 말 것.
2. `backend/utils/col.py`의 `Col` 컨텍스트 매니저 + `mainColLock` + 1초 debounce 저장 — 영속 프로세스에서 컬렉션 열기/잠금/저장을 관리하는 패턴.
3. `backend/utils/dispatchTable.py`의 `@registerApi` 데코레이터 기반 디스패치 — emacs-anki 브리지의 API 등록에 대응.
4. `backend/api/reviewer.py`의 카드 반환 형태(`cardId`, `noteId`, `front`, `back`, `ansButtonCount`, `remaining`) — emacs-anki `study_next`의 응답 설계 참고.

재사용하면 **안 되는** 부분: Vue/Socket.IO 프론트엔드 전체, `win32ui` 의존 경로(`utils/col.py`의 `getDBPath`는 Windows 전용), 하드코딩된 `testdata` 경로.

### kian 자체의 한계 (중요)

- 마지막 커밋 `a437e99`, **2019년 2월 22일**. 약 7년 6개월 방치.
- 스타 37, 포크 1. 실사용 커뮤니티가 사실상 없다.
- 스키마 11 고정. 현행 Anki가 쓰는 스키마 18의 기능(FSRS, 새 덱 설정, notetype 테이블화 등)을 전혀 모른다.
- **스키마 11 클라이언트로 동기화하면 서버가 스키마 11 표현으로 내려주므로**, 스키마 18에서만 표현 가능한 데이터가 어떻게 처리되는지(손실/변환/거부) **불명**이다. 이것이 가장 큰 미해결 위험이다.

### kian보다 나은 벤더링 기준점 — Anki 2.1.16

kian은 2.1.2를 벤더링했지만, 이는 최선이 아니다. **순수 Python으로 남은 마지막 Anki 릴리스는 2.1.16**이다.

각 태그의 파일 존재 여부를 HTTP 상태코드로 직접 확인한 결과:

| 태그 | `anki/sync.py` | `pylib/anki/rsbackend.py` | 판정 |
|---|---|---|---|
| 2.1.11 / 2.1.14 / 2.1.15 / **2.1.16** | 200 | 404 | **순수 Python** |
| 2.1.17 / 2.1.18 / 2.1.19 / 2.1.20+ | 404 (경로가 `pylib/`로 이동) | 200 | Rust 백엔드 도입 |

즉 **2.1.17에서 Rust 백엔드(`rsbackend.py`)가 도입**되었다. 2.1.16 소스 아카이브를 내려받아 확인한 결과:

- 저장소 전체에 `rslib` 디렉터리도 `.rs` 파일도 **0개**.
- `anki/consts.py`: `SCHEMA_VERSION = 11`, `SYNC_VER = 9`, `SYNC_BASE = "https://sync%s.ankiweb.net/"` — **kian(2.1.2)과 동일한 프로토콜·스키마**.
- `anki/sync.py` 894줄, `anki/schedv2.py` 1,644줄, `anki/collection.py` 948줄, `anki/storage.py` 328줄.
- `anki/` 전체 13,849 LOC, 핵심 부분집합(sound/latex/exporting/importing/statsbg 제외) **9,645 LOC**.

외부 의존성을 파일 단위로 실측한 결과가 특히 깔끔하다:

| 패키지 | 사용 파일 | 필요성 |
|---|---|---|
| `requests` | `sync.py` | **필수** (동기화) |
| `decorator` | `hooks.py` | **필수** (사소함, 제거도 가능) |
| `distro` | `utils.py`의 `platDesc()` | 선택 — Linux 배포판 이름을 동기화 User-Agent에 넣는 용도이며 `try/except` 안에 있다 |
| `beautifulsoup4` | `importing/supermemo_xml.py` | 불필요 (제외 가능) |
| `pyaudio` | `sound.py` | 불필요 (제외 가능) |
| `markdown`, `jsonschema` | `anki/` 내 사용처 없음 (aqt 전용) | 불필요 |

**결론: `requests` + `decorator` + 표준 라이브러리만으로 동작하는 약 9,600 LOC의 완전한 Anki 백엔드를 2.1.16에서 확보할 수 있다.** 벤더링한다면 kian이 고른 2.1.2가 아니라 2.1.16을 기준점으로 삼는 것이 합리적이다 — 프로토콜과 스키마는 동일하면서 버그 수정과 기능이 14개 릴리스만큼 더 들어 있다.

PyPI 경로는 불가능하다: PyPI의 `anki` 패키지는 **2.1.24가 가장 오래된 릴리스**(2020-04-27)이며, 2.1.24 휠을 내려받아 확인한 결과 `anki/rsbackend.py`가 포함되어 있어 이미 네이티브 백엔드에 의존한다. 따라서 순수 Python 버전은 **git 태그에서 직접 가져오는 방법밖에 없다.**

## 기타 독립 구현체

### 동기화 서버·클라이언트 구현체

| 프로젝트 | 언어 | 동기화 구현 | 라이선스 | 상태 | emacs-anki 관점 가치 |
|---|---|---|---|---|---|
| [dsnopek/anki-sync-server](https://github.com/dsnopek/anki-sync-server) | Python 2 | 서버 사이드 (레거시). 구버전 libanki에 의존하므로 "공식 패키지 없이"에는 부합하지 않음 | AGPL-3.0 | 2020-06 이후 중단, ankicommunity로 이관 명시 | 역사적 원형. 낮음 |
| [ankicommunity/ankicommunity-sync-server](https://github.com/ankicommunity/ankicommunity-sync-server) | Python 3 | 서버 사이드 (`src/ankisyncd/`), **레거시 프로토콜 전용** | AGPL-3.0 | 마지막 push 2024-09. 정체 | **중간** — 레거시 프로토콜의 *서버 측* 해석을 읽을 수 있는 유일한 Python 자료 |
| [ankicommunity/anki-sync-server-rs](https://github.com/ankicommunity/anki-sync-server-rs) | Rust | 서버 사이드. rslib 2.1.46 기준 시작, 2.1.57 전후까지 추적 | AGPL-3.0 | **유지보수 중단 선언** ("may work with Anki clients ~2.1.64") | 낮음 |
| [ankitects/anki](https://github.com/ankitects/anki) 내장 sync server (`--syncserver`) | Rust | **서버·클라이언트 양쪽 (현행 정본)** | AGPL-3.0-or-later | **활발 (공식)** | **최고** — 프로토콜 근거의 1차 출처 |
| danielpmichalski/anki-cloud | Rust | 불명 — 프로토콜 로직을 별도 저장소에 위임, 공식 rslib 래퍼로 보이나 미확인 | **Elastic License 2.0** (OSI 오픈소스 아님) | 2026 신규 | 낮음 (라이선스가 부적합) |
| glechic/anki-connect-server | 불명 | "AnkiWeb sync support" 표방하나 오류 메시지에 `anki.errors.DBError`가 등장 → **공식 anki 패키지 사용 정황** | 불명 | 불명 | 낮음 (전제 불일치 가능성) |

Go/JavaScript로 작성된 독립 AnkiWeb 동기화 서버는 검색 범위에서 **발견되지 않았다**. 존재하지 않는다는 확증은 아니다.

**공식 프로젝트의 입장**도 기록해 둔다. Anki 공식 문서(docs.ankiweb.net/sync-server.html)는 서드파티 동기화 서버에 대해 "No testing is done against them, and they tend to take time to catch up when the sync protocol changes, so they are not recommended."라고 명시한다.

### 프로토콜 호환성의 방향 — 혼동하기 쉬운 지점

ankicommunity 서버 README의 경고("This project is incompatible with Anki Desktop >=2.1.57")와, 본 문서 kian 절에서 확인한 "현행 서버는 `SYNC_VERSION_MIN = 8`을 받는다"는 사실은 **모순이 아니라 서로 반대 방향의 이야기**다.

| 방향 | 상황 | 현황 |
|---|---|---|
| 레거시 **서버** ← 현대 **클라이언트** | Anki Desktop 2.1.57+가 v11(zstd, direct post)로 말을 건다 | **깨짐.** 레거시 전용 서버가 v11을 모른다 → ankicommunity의 경고 |
| 현대 **서버** ← 레거시 **클라이언트** | v9 클라이언트가 multipart+gzip으로 말을 건다 | **유지됨.** `SYNC_VERSION_MIN = 8`, `collection_schema()`가 V11 반환 |

emacs-anki가 필요한 것은 **두 번째 방향**(레거시 클라이언트 → AnkiWeb)이다. 따라서 서드파티 서버들이 죽었다는 사실은 emacs-anki의 선택지를 직접 막지 않는다. 이 구분을 놓치면 잘못된 결론에 이른다.

### AnkiDroid — 자체 구현을 포기한 선례

AnkiDroid는 오랫동안 **자체 Java 동기화 클라이언트**를 유지했으나, `ankidroid/Anki-Android-Backend`(JNI 브리지)를 통해 공식 Rust 백엔드를 도입했고 **2.17.0(2024년)부터 신규 백엔드가 기본이자 필수**가 되었다.

- 근거: [Anki-Android issue #14686](https://github.com/ankidroid/Anki-Android/issues/14686) — "now in 2.17 you get the new backend no matter what. And the new backend uses the Rust code for synchronization."
- 2.17.x 체인지로그 취지: "AnkiDroid now directly includes and uses the same backend as Anki Desktop (23.12.1)... we no longer need to re-implement..."
- **검증 한계:** 공식 체인지로그 원문 HTML 추출에 실패해 GitHub 이슈 + 커뮤니티 재게시라는 2차 출처로 교차 확인했다. 정확한 전환 커밋은 **불명**이다.

시사점: Anki 생태계에서 가장 크고 자원이 많은 서드파티 클라이언트조차 **동기화 자체 구현을 유지하지 못하고 공식 백엔드로 회귀했다.** 이는 "최신 프로토콜(v11)을 새로 구현한다"는 선택지의 비용을 현실적으로 보여준다.

### 컬렉션/`.apkg`를 다루는 독립 라이브러리

| 프로젝트 | 언어 | READ / WRITE / EXPORT | 라이선스 | 동기화 | 비고 |
|---|---|---|---|---|---|
| [genanki](https://github.com/kerrickstaley/genanki) | Python 3 | **EXPORT 전용** (`.apkg` 생성) | MIT (확인) | 없음 | 애드온 컨텍스트에서만 컬렉션 직접 쓰기 |
| [AnkiPandas](https://github.com/klieret/AnkiPandas) | Python 3 | **READ** (pandas로 `collection.anki2` 파싱). WRITE는 이슈 #137로 **현재 비활성화** | MIT (확인) | 없음 | 메인테이너 구인 상태 |
| genanki-rs (yannickfunk) | Rust | WRITE/EXPORT | **불명 (확인 실패)** | 없음 | |
| genanki-js / genanki-go | JS / Go | WRITE/EXPORT | **불명 (확인 실패)** | 없음 | |

이 계열은 **모두 동기화 기능이 없고**, 라이선스가 관대한 대신 emacs-anki가 필요로 하는 부분(스케줄러·동기화)을 제공하지 않는다.

## Emacs Lisp 기존 자산

| 프로젝트 | Anki 접근 방식 | Anki 데스크톱 상시 실행 필요 | 라이선스 | 유지보수 |
|---|---|---|---|---|
| [louietan/anki-editor](https://github.com/louietan/anki-editor) | AnkiConnect HTTP | **예** | GPL-3.0-or-later (헤더 선언, LICENSE 파일 없음) | 2022-10 이후 중단 |
| [anki-editor/anki-editor](https://github.com/anki-editor/anki-editor) | AnkiConnect HTTP | **예** | GPL-3.0 (LICENSE 전문) | **활발** (2026-09). "de-facto version"으로 자칭 |
| [Elilif/emacs-anki-helper](https://github.com/Elilif/emacs-anki-helper) | AnkiConnect HTTP (curl, `127.0.0.1:8765`) | **예** | GPL-3.0-or-later (SPDX 헤더) | 2024-02 이후 정체 |
| [eyeinsky/org-anki](https://github.com/eyeinsky/org-anki) | AnkiConnect HTTP (`localhost:8765`) | **예** | **BSD-3-Clause** (전문 확인) | 활발 (2026-04) |
| [chenyanming/anki.el](https://github.com/chenyanming/anki.el) | **직접 SQLite (emacsql)** + AnkiConnect 병행 | 읽기는 **아니오** | GPL-3.0-or-later (헤더 선언) | 2021-04 이후 정체 |
| [cjennings/org-drill](https://github.com/cjennings/org-drill) | 없음 (자체 SRS) | 해당 없음 | GPL-3.0 (전문 확인) | 활발 (2026-07) |
| [abo-abo/pamparam](https://github.com/abo-abo/pamparam) | 없음 (자체 SRS, git 기반) | 해당 없음 | GPL-3.0-or-later (헤더 선언) | 2021-01 이후 정체 |
| [gnosis](https://git.thanosapollo.org/gnosis) | 없음 (자체 SQLite SRS) + Anki **1회성 가져오기**만 | 해당 없음 | **불명 (확인 실패)** | 활발 (GNU/NonGNU ELPA 배포) |

### 확인된 사실 — AnkiConnect 계열은 이 목적에 부적합

`FooSoft/anki-connect`는 GitHub 저장소가 https://git.sr.ht/~foosoft/anki-connect 로 영구 이전되었으며, README에 "Anki must be kept running in the background in order for other applications to be able to use Anki-Connect."라고 명시한다. **즉 AnkiConnect는 Anki 데스크톱 앱이 상시 실행되어야 동작하는 애드온이며, 독립 백엔드로는 부적합하다는 전제가 사실로 확인되었다.** 라이선스는 GPL-3.0-or-later.

예상대로 **Emacs 쪽 Anki 연동 패키지의 절대다수(anki-editor 2종, emacs-anki-helper, org-anki)가 AnkiConnect에 의존**한다. 이들은 emacs-anki가 풀려는 문제(Anki 없이 동작)를 아예 풀지 않는다.

### 주목할 선례 — `chenyanming/anki.el`

이번 조사에서 **`collection.anki2`를 직접 SQLite로 여는 것이 확인된 유일한 Emacs 패키지**다.

- `anki-core.el`에서 `emacsql-sqlite`로 `<anki-collection-dir>/collection.anki2`를 직접 연다.
- 코드에 `;; TODO Copy to temp file to avoid database collision, but not ideal solution` 주석이 있어 DB 충돌 위험을 저자가 인지하고 있다.
- **Emacs 안에서 실제 복습 UI를 제공**한다 (Again/Hard/Good/Easy 4단계, SM-2 기반).
- 결정적 설계 판단: README에 "does not modify the original anki database (at this moment), therefore, the review feature uses its own database" — **원본 `anki2`를 쓰지 않고 복습 기록을 별도 DB에 분리 저장한다.**

emacs-anki 관점의 가치: 원본을 건드리지 않는 분리 저장은 안전하지만, **AnkiWeb 동기화와는 근본적으로 양립하지 않는다.** 복습 기록이 `revlog`/`cards`에 반영되지 않으면 동기화할 것이 없기 때문이다. 즉 anki.el의 안전장치는 "동기화를 포기한 대가"다. emacs-anki가 동기화를 목표로 한다면 이 패턴을 따라갈 수 없고, 오히려 pylib의 정식 경로(스케줄러가 `cards`/`revlog`를 갱신 → `usn = -1` → 동기화)를 그대로 써야 한다.

### Emacs 네이티브 SRS (Anki 미연동)

`org-drill`(SM2/SM5/Simple8/Leitner), `pamparam`(SM-2 유사), `gnosis`(자체 "amnesia-based interval" 알고리즘) 세 가지가 Emacs 안에서 복습을 구현한다. 다만 **모두 Anki의 스케줄링과 다른 자체 알고리즘**이므로, Anki 컬렉션과 상태를 공유해야 하는 emacs-anki가 이들의 알고리즘을 가져올 수는 없다.

**FSRS를 Emacs Lisp으로 구현한 사례는 이번 조사에서 발견되지 않았다.**

참고 가치는 UI에 있다: pamparam의 `ivy`/`ivy-posframe` 기반 답변 검증 UX, anki.el의 4단계 키바인딩은 터미널·GUI 겸용 복습 UI 설계에 참고할 만하다.

## 재사용 가능성 판정

판정은 세 등급으로 나눈다. **모든 "코드 차용 가능" 판정은 emacs-anki가 AGPL-3.0-or-later로 라이선싱된다는 전제 위에서만 성립한다** (현재 저장소에 `LICENSE` 파일이 없으므로 이는 미결 사안이다).

### A. 코드 차용 가능 (AGPL 전제)

| 대상 | 출처 | 근거 |
|---|---|---|
| `anki/sync.py` (894줄) | **Anki 2.1.16** (kian은 2.1.2를 벤더링) | AnkiWeb 동기화 전체. 의존성은 `requests` 하나. 현행 서버가 `SYNC_VERSION_MIN=8`로 여전히 수용 |
| `anki/db.py` + `anki/storage.py` | Anki 2.1.16 | 스키마 11 생성·업그레이드. 손으로 재작성 시 오류가 잦은 영역 |
| `anki/schedv2.py` (1,644줄) | Anki 2.1.16 | v2 스케줄러. 정확한 재구현 난도가 매우 높음 |
| `anki/find.py` | Anki 2.1.16 | Anki 검색 문법 → SQL 번역기 |
| `anki/template/` | Anki 2.1.16 | 카드 템플릿 렌더링 |
| `anki/decks.py`, `models.py`, `notes.py`, `cards.py`, `tags.py`, `media.py`, `collection.py`, `utils.py`, `consts.py` | Anki 2.1.16 | 핵심 데이터 계층 |

합계 약 **9,645 LOC**, 런타임 의존성 `requests` + `decorator` + 표준 라이브러리.

**권고: kian에서 복사하지 말고 `ankitects/anki` 태그 `2.1.16`에서 직접 가져올 것.** kian의 사본은 2.1.2로 더 낡았고, 중간에 한 겹을 더 거칠 이유가 없다. 저작권·라이선스 헤더는 반드시 보존한다.

### B. 알고리즘·설계만 참고

| 대상 | 참고할 것 |
|---|---|
| kian `backend/api/sync.py`의 `SyncThread` | 동기화를 별도 스레드에서 돌리고 이벤트를 큐로 흘려 폴링하는 구조. emacs-anki의 `sync_start`/`sync_poll`과 정확히 대응. 단 `fullSyncChoice`를 `time.sleep(0.1)`로 기다리는 부분은 그대로 쓰지 말 것 |
| kian `backend/utils/col.py` | 영속 프로세스에서 컬렉션 열기/락/디바운스 저장 관리 패턴 |
| kian `backend/utils/dispatchTable.py` | `@registerApi` 데코레이터 기반 JSON RPC 디스패치 |
| kian `backend/api/reviewer.py` | 카드 응답 스키마(`cardId`, `noteId`, `front`, `back`, `ansButtonCount`, `remaining`) |
| `chenyanming/anki.el` | 직접 SQLite 접근 시의 DB 충돌 위험 인식, 원본 보존 전략(단, 동기화와 양립 불가) |
| `pamparam`, `org-drill`, `anki.el` | Emacs 복습 UI/키바인딩 패턴만 |
| AnkiDroid 2.17 전환 | "자체 동기화 구현은 장기적으로 유지 불가"라는 경험적 교훈 |

### C. 프로토콜 근거로만 사용 (코드는 가져오지 않음)

| 대상 | 용도 |
|---|---|
| `ankitects/anki` `rslib/src/sync/**` (현행 main) | 프로토콜 정본. `version.rs`(버전별 의미), `request/multipart.rs`(레거시 경로), `collection/protocol.rs`(엔드포인트 집합), `storage/upgrades/`(스키마 11 다운그레이드) |
| `ankicommunity/ankicommunity-sync-server` | 레거시 프로토콜의 *서버 측* 해석을 Python으로 읽을 수 있는 유일한 자료. 동작 검증이 아니라 독해용 |
| `ankicommunity/anki-sync-server-rs` | rslib 2.1.46~2.1.64 세대 프로토콜 참고. 유지보수 중단 |
| Anki 공식 문서 sync-server 페이지 | 서드파티 서버 비권장 입장 |

### D. 사용 부적합 (기록만)

- **AnkiConnect 계열 전부** (`anki-connect`, `anki-editor` 2종, `org-anki`, `emacs-anki-helper`): Anki 데스크톱이 상시 실행되어야 하므로 자체 백엔드 목적에 부적합. README로 확인 완료.
- **genanki / AnkiPandas / genanki-rs / genanki-js / genanki-go**: 동기화 없음. AnkiPandas는 WRITE도 현재 비활성화.
- **danielpmichalski/anki-cloud**: Elastic License 2.0으로 OSI 오픈소스가 아니며 차용 부적합.

### 종합 권고

1. 자체 백엔드의 현실적 형태는 **"Anki 2.1.16 pylib 벤더링(AGPL) + emacs-anki 전용 JSON-lines 래퍼"**다. 처음부터 다시 쓰는 선택지는 스케줄러와 동기화 두 곳에서 비용이 비대칭적으로 크다.
2. **착수 전 반드시 실측할 것**: 실제 AnkiWeb 계정으로 v9 동기화가 성공하는지. 이것이 전제 전체를 떠받친다 (아래 "불명" 참조).
3. 라이선스 결정(AGPL-3.0-or-later 채택 여부)을 코드 차용보다 **먼저** 확정할 것.
4. 현재의 공식 패키지 기반 브리지를 즉시 버리지 말 것. 레거시 경로 검증이 끝날 때까지 두 경로를 병존시키는 편이 안전하다.

## 불명 / 추가 조사 필요

**차단 요인 (착수 전 반드시 해소)**

1. **AnkiWeb 프로덕션이 실제로 v9를 받아주는가.** `rslib` 소스는 `SYNC_VERSION_MIN = 8`로 선언하지만, `sync.ankiweb.net`이 그 코드를 그대로 구동하는지는 소스로 확인할 수 없다. 실계정 실측이 유일한 검증 수단이다. **이 항목 하나가 A등급 판정 전체의 전제다.**
2. **스키마 11 ↔ 18 왕복에서 무엇이 손실되는가.** `downgrade_to_schema_11()`이 유지·테스트되는 경로임은 확인했고, `cards.data`(FSRS 상태 보관처)가 스키마 11 `cards` 테이블에도 존재하며 2.1.16 `sync.py`의 청크 직렬화가 `data` 컬럼을 그대로 포함한다는 것까지 확인했다. 그러나 **레거시 스케줄러로 카드를 답하면 `ivl`/`factor`/`due`만 갱신되고 `data`의 FSRS 상태는 그대로 남아 불일치가 생긴다.** 실제 결과(무시/재계산/손상)는 **불명**이며 실측이 필요하다.
3. **emacs-anki의 라이선스.** 저장소에 `LICENSE` 파일이 없다. AGPL 코드 차용 가능 여부는 이 결정에 종속된다. 법적 판단이 필요하며 본 문서의 범위 밖이다.

**조사 미완 (도구 한계로 확인 실패)**

4. `genanki-rs`, `genanki-js`, `genanki-go`의 정확한 라이선스 — GitHub API 도구 오류로 `LICENSE` 미확인.
5. `gnosis.el`의 코드 라이선스 — 공식 페이지에 명시 없음. GNU ELPA 배포이므로 GPL 계열이 유력하나 SPDX 확정 불가.
6. `danielpmichalski/anki-cloud-sync`가 프로토콜을 독립 재구현했는지, 공식 rslib를 감쌌는지 — 별도 저장소 미확인.
7. `glechic/anki-connect-server`가 공식 `anki` 패키지를 쓰는지 — 소스 직접 확인 실패 (오류 메시지의 `anki.errors.DBError`는 정황일 뿐).
8. AnkiDroid의 신규 백엔드 전환 **정확한 커밋/릴리스** — 공식 체인지로그 원문 추출 실패, 2차 출처로만 교차 확인.
9. **Go/JS 독립 동기화 서버의 부재** — 검색에서 발견되지 않았을 뿐, 존재하지 않는다는 확증이 아니다.
10. `collection.anki2`를 직접 읽는 **다른 Emacs 패키지**의 존재 여부 — GitHub 코드 검색 도구 장애로 전수 조사 미완. `chenyanming/anki.el`이 유일하다는 결론은 잠정적이다.

**미조사 (범위 밖이나 향후 필요)**

11. 레거시 v9 경로에서 **미디어 동기화**가 실제로 동작하는지 — 프로토콜 상수(`SYNC_ZIP_SIZE`, `SYNC_ZIP_COUNT`)와 `msync` 엔드포인트 구조는 확인했으나 실측하지 않았다. v11이 "미디어 동기화용 별도 세션키를 폐지"했다는 점에서 레거시 미디어 경로의 현행 동작은 별도 검증 대상이다.
12. 스키마 11 고정이 **emacs-anki의 기존 기능**(IR, image occlusion, cloze overlapper 등)에 미치는 영향 — 이들이 스키마 18 전용 API에 의존하는지 확인되지 않았다.
13. 최신 v11 프로토콜(zstd + direct post)을 순수 Python으로 구현하는 비용 — 본 조사는 레거시 경로가 살아 있다는 전제에서 v11 자체 구현을 평가하지 않았다.

## 출처

- kian: https://github.com/phu54321/kian (AGPL-3.0, 최종 커밋 `a437e99` 2019-02-22) — `git clone --depth 1` 후 직접 열람
- Anki upstream: https://github.com/ankitects/anki — 태그 `2.1.2`, `2.1.16`, 브랜치 `main`
  - `rslib/src/sync/version.rs`, `request/mod.rs`, `request/multipart.rs`, `collection/protocol.rs`, `collection/meta.rs`, `collection/upload.rs`, `collection/download.rs`, `http_server/handlers.rs`, `storage/upgrades/mod.rs`, `storage/upgrades/schema11_downgrade.sql`, `storage/upgrades/schema18_downgrade.sql`, `storage/card/data.rs`
- PyPI `anki`: https://pypi.org/pypi/anki/json (최초 릴리스 2.1.24, 2020-04-27)
- 동기화 서버: dsnopek/anki-sync-server, ankicommunity/ankicommunity-sync-server, ankicommunity/anki-sync-server-rs (모두 AGPL-3.0)
- AnkiDroid: https://github.com/ankidroid/Anki-Android/issues/14686
- AnkiConnect: https://github.com/FooSoft/anki-connect → https://git.sr.ht/~foosoft/anki-connect (GPL-3.0-or-later)
- Emacs 패키지: louietan/anki-editor, anki-editor/anki-editor, Elilif/emacs-anki-helper, eyeinsky/org-anki, chenyanming/anki.el, cjennings/org-drill, abo-abo/pamparam, https://git.thanosapollo.org/gnosis
