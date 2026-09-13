# Elisp 네이티브 백엔드 타당성 조사 (Anki 파이썬 패키지 비의존)

- 조사일: 2026-09-13
- 조사 환경: GNU Emacs 29.4 (PGTK, SQLITE3/ZLIB/GNUTLS/JSON, native-comp 없음), Linux x86_64
- 대조군: `refs/anki-linux` 번들 Anki **26.08.1** (`app_packages/anki`, `_rsbridge.so`)
- 결론 요약: **학습 루프(카드·노트·복습기록·설정)는 순수 elisp로 완전히 구현 가능함이 실증됨.**
  단, `unicase` collation 때문에 **덱·노트타입·태그 레지스트리의 구조 변경은 순수 elisp로 불가능**하다.
  이 경계가 백엔드 추상화의 자연스러운 분할선이다.

---

## 실측 결과

모든 수치는 `emacs -Q --batch`로 직접 실행한 결과다.

### 0. 환경 확인

```
emacs-version=29.4
sqlite-available-p=t
zlib-available-p=t
json-parse-string=t
native-comp=nil
gnutls-available-p=(... ALPN ... Supported Versions ... gnutls)
system-configuration-features=ACL CAIRO ... GNUTLS ... JSON ... MODULES ... SQLITE3 ... THREADS ... ZLIB
```

내장 SQLite 라이브러리 버전은 `SELECT sqlite_version()` → **3.46.1**.
`sqlite-*` 함수 전체 목록:

```
sqlite-available-p sqlite-close sqlite-columns sqlite-commit sqlite-execute
sqlite-finalize sqlite-load-extension sqlite-mode-open-file sqlite-more-p
sqlite-next sqlite-open sqlite-pragma sqlite-rollback sqlite-select
sqlite-transaction sqlite-version
```

### 1. SQLite — 읽기/쓰기/BLOB/트랜잭션

#### 1-1. 기본 동작은 전부 정상

```
1. sqlite-open OK: #<sqlite db=... name=.../t1.db>
2. CREATE TABLE OK
5. text roundtrip equal=t value="한글 text ☃"
8. real roundtrip=1.25 equal=t
9. int64 roundtrip=9007199254740993 expected=9007199254740993 equal=t
11. sqlite-transaction fboundp=t commit=t rollback=t
12. after rollback count=1
13. after commit count=2
15. NULL roundtrip=(nil nil)
18. journal_mode=(("wal"))
19. sqlite_version=(("3.46.1"))
```

- **53비트를 넘는 정수가 정확히 왕복된다.** Anki의 밀리초 타임스탬프 ID(13자리)는 안전.
- 트랜잭션 3종(`sqlite-transaction`/`commit`/`rollback`)이 모두 동작하며 롤백이 실제로 반영된다.
- WAL 모드 전환 가능.
- UTF-8(한글·이모지) 왕복 무손실.

#### 1-2. BLOB 읽기는 완벽, **쓰기는 함정이 있다**

기본 파라미터 바인딩은 unibyte 문자열을 **TEXT로 저장한다**:

```
A1. sqlite typeof(param-bound unibyte string) = "text"
A2. sqlite length(b)=0        ← TEXT 이므로 임베디드 NUL 에서 길이가 끊김
A3. hex(b) 앞 32자 = "000102030405060708090A0B0C0D0E0F"   ← 바이트 자체는 보존됨
```

그리고 그렇게 저장된 값을 다시 읽으면 Emacs가 **multibyte로 디코드해 버려 바이트 동일성이 깨진다**:

```
1 param-bind unibyte   typeof=text  hexlen=512/512 hexOK=t  read-identical=nil multibyte=t
```

반면 SQL 쪽에서 타입을 BLOB으로 못박으면 **전 256 바이트가 완전 무손실로 왕복한다**:

```
2 CAST(? AS BLOB)      typeof=blob  hexlen=512/512 hexOK=t  read-identical=t  multibyte=nil
3 x'HEX' literal (조립) typeof=blob  hexlen=512/512 hexOK=t  read-identical=t  multibyte=nil
4 unhex(?) param       typeof=blob  hexlen=512/512 hexOK=t  read-identical=t  multibyte=nil
7 read CAST(b AS BLOB) on id=1: identical=t multibyte=nil   ← 잘못 저장된 TEXT 도 읽기에서 복구 가능
```

**판정: `CAST(? AS BLOB)`가 정답이다.** 파라미터 바인딩의 안전성(SQL 인젝션·이스케이프 불필요)을
유지하면서 타입만 강제하므로, `x'HEX'` 문자열 조립(1MB당 hex 문자열 2MB 생성 비용)보다 우월하다.
읽기 쪽은 아무 조치 없이 이미 unibyte로 정확히 온다.

- **반드시 지켜야 할 불변식**: BLOB 컬럼에 쓰는 모든 경로는 `CAST(? AS BLOB)`을 통과해야 한다.
  이걸 어기면 조용히 TEXT가 되고, Anki Rust 백엔드가 protobuf 파싱에 실패한다.
- 임베디드 NUL은 TEXT 경로에서도 **잘리지 않는다**(`hex="41004243"`, 즉 `A\0BC` 4바이트 전부 보존).
  다만 SQL `length()`가 1을 반환하므로 SQL 쪽 길이 계산을 신뢰하면 안 된다.

대용량 BLOB도 문제없다:

```
B0. 1MB len=1048576 multibyte=nil
B1. 1MB INSERT CAST(? AS BLOB): 0.0032s typeof="blob" sqllen=1048576
B2. 1MB SELECT: 0.0005s byte-identical=t multibyte=nil
BLOB-3 8MB INSERT: 0.0301s sqllen=8388608
BLOB-4 8MB SELECT: 0.0275s identical=t
```

#### 1-3. **치명적 블로커: `unicase` collation**

실제 Anki 26.08.1 컬렉션(`col.ver=18`)을 elisp로 열어 조회하면 특정 쿼리가 실패한다:

```
Database error: ("SQL logic error" "no such collation sequence: unicase" 1 257)
```

`unicase`는 Anki의 **Rust 백엔드(`_rsbridge.so`)가 런타임에 등록하는 커스텀 collation**이다.
파이썬 측 소스에는 없고(`grep -rn unicase app_packages/anki/*.py` → 결과 없음), 스키마 DDL에만 박혀 있다.

영향받는 테이블은 정확히 **6개**다 (`SELECT type,name,sql FROM sqlite_master WHERE sql LIKE '%unicase%'`):

| 테이블 | unicase 컬럼 | 비고 |
|---|---|---|
| `notetypes` | `name` | |
| `decks` | `name` | |
| `deck_config` | `name` | |
| `fields` | `name` | `WITHOUT ROWID`, PK=(ntid,ord) |
| `templates` | `name` | `WITHOUT ROWID`, PK=(ntid,ord) |
| `tags` | `tag` | `WITHOUT ROWID`, **PK 자체가 unicase** |

실제로 무엇이 되고 무엇이 안 되는지:

```
FAIL  SELECT id FROM notetypes WHERE name='Basic'                    -> no such collation sequence: unicase
OK    SELECT id FROM notetypes WHERE name='Basic' COLLATE BINARY     -> ((1789284298168))
OK    SELECT id,name FROM notetypes                                  -> ((1789284298168 "Basic") ...)
FAIL  SELECT id FROM notetypes ORDER BY name                         -> no such collation sequence: unicase
OK    SELECT id FROM notetypes ORDER BY name COLLATE BINARY          -> ((1789284298168) ...)
OK    SELECT id,name FROM decks                                      -> ((1 "Default"))
OK    SELECT ntid,ord,name FROM fields                               -> ((1789284298168 0 "Front") ...)
OK    SELECT ntid,ord,name FROM templates                            -> ((1789284298168 0 "Card 1") ...)
FAIL  SELECT tag FROM tags                                           -> ("SQL logic error" "no query solution" 1 1)
OK    SELECT key,val FROM config WHERE key='activeDecks'             -> (("activeDecks" "[1]"))
OK    SELECT id,flds FROM notes WHERE csum=3502574188                -> ((1789284298172 "F0 한글B0"))
OK    SELECT id FROM notes WHERE flds LIKE '%한글%'                   -> 3건
OK    SELECT count(*) FROM notes                                     -> ((4))
FAIL  INSERT INTO notetypes (...) VALUES (...)                       -> no such collation sequence: unicase
FAIL  INSERT INTO decks (...) VALUES (...)                           -> no such collation sequence: unicase
OK    UPDATE cards SET due=99 WHERE id=...                           -> 성공
```

정리하면:

- **단순 투영(projection) SELECT는 통과한다.** collation이 필요 없기 때문이다.
- **해당 컬럼에 대한 `WHERE`/`ORDER BY`는 실패**하지만 `COLLATE BINARY`를 명시하면 우회된다.
  단 이건 의미론이 다르다(대소문자 구분). 덱 이름 조회 등에서 미묘한 불일치를 낳는다.
- **`tags` 테이블은 평범한 전체 SELECT조차 실패한다.** `WITHOUT ROWID` + PK가 unicase라 테이블
  스캔 계획 자체를 세울 수 없다(`no query solution`). `COLLATE BINARY`로도 못 뚫는다.
- **6개 테이블에 대한 INSERT/UPDATE는 무조건 실패한다.** PK/유니크 인덱스 유지에 collation이
  필요하기 때문이다. `CREATE TEMP TABLE ... AS SELECT`로 복제하는 우회도 실패한다.
- `notes`, `cards`, `revlog`, `config`, `graves`, `col`은 **읽기·쓰기 모두 완전히 정상**이다.

**확장 로드로 collation을 공급할 수 있는가? — 불가능하다.**
`sqlite-load-extension`은 존재하지만 Emacs가 모듈명 allowlist로 전면 차단한다:

```
  pcre         -> "Module name not on allowlist"
  csvtable     -> "Module name not on allowlist"
  vfsstat      -> "Module name not on allowlist"
  memvfs       -> "Module name not on allowlist"
  vsv          -> "Module name not on allowlist"
  unicase      -> "Module name not on allowlist"
  /tmp/x.so    -> "Module name not on allowlist"
```

문서상 allowlist에 있다는 이름들조차 거부된다(이 빌드에서는 경로/설치 위치 조건을 만족하지 못함).
따라서 **커스텀 `unicase` 확장을 컴파일해 주입하는 경로는 이 환경에서 닫혀 있다.**
(참고로 `/usr/include/sqlite3ext.h`도 없어 헤더부터 별도 조달이 필요하다.)

남은 이론적 경로는 Emacs 동적 모듈(`MODULES` 기능은 켜져 있음)로 자체 SQLite 핸들을 들고 가는
것인데, 그건 "elisp만으로"라는 전제를 깨고 C 빌드 툴체인을 요구하므로 파이썬 브리지 대비 이점이 없다.

### 2. 압축 — 해제는 되고 **압축은 안 된다**

elisp에 압축 함수가 존재하는지 심볼 전수 조사:

```
Z1. zlib 관련 심볼: ("auto-compression-mode" "jka-compr-get-compression-info"
    "jka-compr-info-compress-args" "jka-compr-info-compress-message"
    "jka-compr-info-compress-program" "jka-compr-info-uncompress-args"
    "jka-compr-info-uncompress-function" "jka-compr-info-uncompress-message"
    "jka-compr-info-uncompress-program" "pcomplete/gzip" "with-auto-compression-mode"
    "zlib-available-p" "zlib-decompress-region")
Z3. zstd 관련 심볼: nil
```

**판정: 압축(deflate) 함수는 elisp에 존재하지 않는다.** `zlib-decompress-region` 단 하나뿐이고
이름 그대로 해제 전용이다. `jka-compr-*`는 함수가 아니라 **외부 바이너리 래퍼 설정**이다
(첫 항목: `["\\.Z\\'" "compressing" "compress" ("-c") ... "gzip" ("-c" "-q" "-d") ...]`).
즉 Emacs 자신도 압축은 외부 프로세스에 맡긴다.

`zlib-decompress-region`이 먹는 포맷:

```
Z5. zsrc.gz          decompress=t -> "hello hello hello hello 한글 반복 "
Z5. zsrc.zlib        decompress=t -> "hello hello hello hello 한글 반복 "
Z5. zsrc.raw         decompress=nil -> nil
```

- gzip 래퍼(`1f 8b`)와 zlib 래퍼(`78 ..`)는 해제 가능.
- **raw deflate(헤더 없음, `wbits=-15`)는 해제 불가.** 이게 중요한 이유는
  **ZIP 아카이브 엔트리가 raw deflate**이기 때문이다. 즉 `.apkg`(= zip) 내부 엔트리를
  `zlib-decompress-region`만으로 풀 수 없다.

**zstd는 elisp에 아무 지원도 없다** (`zstd-decompress-region` 부재). Anki가 최신 포맷에서
zstd를 쓰는 지점(신형 `.apkg`, 싱크 페이로드)은 전적으로 외부 바이너리에 의존해야 한다.

외부 바이너리 가용성과 왕복 비용(64KB, `call-process-region` 사용):

```
Z6. gzip = /usr/bin/gzip     zstd = /usr/bin/zstd     curl = /usr/bin/curl
Z6. python3 = .../bin/python3  openssl = /usr/bin/openssl  xz = /usr/bin/xz  pigz = /usr/bin/pigz
Z7a. gzip 압축 64KB: 0.0046s  65536 -> 597 bytes  multibyte=nil
Z7b. zlib-decompress-region 해제: 0.0001s byte-identical=t
Z8a. zstd 압축 64KB: 0.0092s 65536 -> 280 bytes
Z8b. zstd 해제: 0.0054s byte-identical=t
Z8c. elisp 내장 zstd 해제 함수 존재=nil
```

- `call-process-region`은 **바이너리 안전하다**(왕복 byte-identical=t, 결과가 unibyte로 유지됨).
  단 호출 전 `set-buffer-multibyte nil`이 필수다.
- 프로세스 기동 비용은 5~9ms 수준이라 건당 호출은 괜찮지만, 미디어 수천 건을 개별 호출하면
  누적된다. 배치화가 필요하다.
- elisp로 deflate를 직접 구현하는 비용은 **정당화되지 않는다.** 순수 elisp 압축기는
  비트 단위 허프만 인코딩을 요구해 수백 줄 + 느린 성능이 되고, 이미 `gzip`/`zstd` 바이너리가
  사실상 어디에나 있다.

### 3. protobuf — **스키마 없이 왕복 가능함이 실증됨**

먼저 중요한 사실: **`config.val`은 protobuf가 아니라 JSON이다.**

```
  config.val  key="activeDecks"  typeof="blob" val="[1]"
  config.val  key="addToCur"     typeof="blob" bytes=(116 114 117 101)   ← "true"
  config.val  key="collapseTime" typeof="blob" bytes=(49 50 48 48)       ← "1200"
```

BLOB 컬럼이지만 내용은 JSON 텍스트다. `json-parse-string`/`json-serialize`로 그대로 처리된다.
**진짜 protobuf인 컬럼은 5종**이다: `notetypes.config`, `decks.common`, `decks.kind`,
`deck_config.config`, `fields.config`, `templates.config`.

```
  notetypes.config   len=357 hex12="1A94012E63617264207B0A20"   ← 0x1A = field3, wiretype2(LEN)
  decks.common       len=4   hex12="08011001"                    ← 0x08 = field1, varint
  decks.kind         len=4   hex12="0A020801"
  deck_config.config len=109 hex12="0A080000803F000020411204"
  fields.config      len=19  hex12="1A05417269616C201448E8D5"
  templates.config   len=62  hex12="0A097B7B46726F6E747D7D12"
```

**핵심 통찰: 전체 스키마 컴파일은 필요 없다.** protobuf wire format은 자기기술적이라
(필드번호 + wire type + 페이로드) 스키마 없이 파싱·재직렬화할 수 있고, 모르는 필드는
바이트 그대로 보존하면 된다. 약 40줄짜리 범용 코덱으로 충분하다.

이를 실제로 작성해 **진짜 Anki 컬렉션의 모든 protobuf BLOB에 적용**했다
(`pb-varint` / `pb-encode-varint` / `pb-decode` / `pb-encode`, wiretype 0·1·2·5 지원).

결과:

```
P1. 실제 Anki protobuf BLOB 왕복: 33/33 바이트 동일
```

`notetypes`/`decks`/`deck_config`/`fields`/`templates`의 **모든 행 33개가 디코드 → 재인코드 후
원본과 바이트 단위로 일치**했다. 실패 0건.

최상위 구조 덤프 예시(`decks.common`, Default 덱):

```
P4. 원본 bytes=(8 1 16 1) decode=((1 0 1) (2 0 1)) re-encode-identical=t
```

**판정: protobuf는 "어려움"이 아니라 "보통"이다.** 다만 두 층위를 구분해야 한다.

- **레벨 A (필요, 쉬움)**: 범용 wire codec. 알 수 없는 필드 보존형 편집. 구현 완료·검증 완료.
- **레벨 B (선택, 보통)**: 특정 필드의 *의미* 해석(예: `notetypes.config`의 CSS·정렬필드·
  LaTeX 헤더, `deck_config.config`의 신규/복습 한도). 필요한 필드만 점진적으로 매핑하면 된다.
  전체 `.proto` 컴파일러를 만들 이유는 없다.
- 기존 elisp protobuf 라이브러리는 시스템·프로젝트 어디에도 없다(`find / -name "*protobuf*.el"` → 없음).
  자체 구현이 유일한 길이지만, 위 실측대로 비용이 낮다.

주의: 부동소수(`wiretype 1/5`)와 packed repeated 필드는 현재 코덱이 **바이트 그대로 보존**만
한다. FSRS 파라미터처럼 float 배열을 *해석*하려면 IEEE754 디코딩을 추가해야 한다.

### 4. HTTP/TLS — 문제 없음

```
H1. gnutls-available-p=t  url-retrieve-synchronously=t
H2. HTTPS GET httpbin: 1.09s buf=t
H3. payload 65536 bytes multibyte=nil
H4. 바이너리 POST 1.00s 응답 87989 bytes
H4a. 서버가 받은 Content-Length=65536 (보낸 것=65536) 일치=t
H4b. 커스텀 헤더 전달됨: test
H4c. AnkiWeb-Client 헤더: emacs-anki/0.1
H5. curl 바이너리 POST 1.79s 응답 87853 bytes
H5a. curl Content-Length=65536 일치=t
```

- `url-retrieve-synchronously`로 **64KB 바이너리 POST가 바이트 정확히 전달**된다.
  `url-request-data`에 unibyte 문자열을 넣고 `url-request-extra-headers`로 커스텀 헤더를
  붙이는 방식이 그대로 동작한다.
- TLS는 GnuTLS로 처리되며 ALPN·TLS1.3 관련 확장이 컴파일돼 있다.
- `curl` 대비 지연은 오히려 내장 쪽이 낮았다(1.00s vs 1.79s — 프로세스 기동 비용 차이).

**다만 멀티메가바이트 업로드는 이번에 측정하지 않았다.** `url.el`은 요청 바디를 전부 메모리에
올리고, 스트리밍 업로드·진행률 콜백·재개(resume)가 없다. 미디어 싱크처럼 수백 MB가 오갈 수
있는 경로에서는 `curl` 서브프로세스가 낫다(`--data-binary @file`로 파일에서 직접 스트리밍,
`--max-time`, 진행률 파싱 가능). 실제 AnkiWeb 싱크 프로토콜 자체는 **미검증**이다(아래 참조).

### 5. 성능 — 병목이 아니다

Anki 유사 스키마로 5만 노트 + 5만 카드를 만들어 측정:

```
PERF-1  notes INSERT 1000건 (트랜잭션 없음):   0.041s -> 24,127 rows/s
PERF-2  notes INSERT 50,000건 (단일 트랜잭션): 0.208s -> 239,893 rows/s
PERF-3  cards INSERT 50,000건 (단일 트랜잭션): 0.255s -> 196,359 rows/s
PERF-4  count(*) cards:                        0.0003s
PERF-5  due 큐 LIMIT 100 (인덱스 사용):        0.0003s
PERF-6  전체 due 카드 5만행 materialize:       0.025s
PERF-8  JOIN + ORDER BY LIMIT 1000:            0.0263s
PERF-10 UPDATE 1000건 (단일 트랜잭션):         0.004s -> 231,193/s
PERF-12 db 파일 크기:                          18.1 MB

P7.  notes 전체 SELECT 50,000행 materialize:   0.147s
P9a. LIKE 전체 스캔 (5만행 전건 매치):          0.029s
P9b. LIKE 전체 스캔 (1건 매치):                 0.009s
P11. 5만행 flds 를 \037 로 split:               0.056s
P13. 5만건 sha1 csum 계산:                      0.070s
P14a. json-parse-string x100 (35,781B):        0.096s
```

**판정: 5만 카드 규모에서 elisp + 내장 SQLite는 여유롭다.**

- 학습 루프의 실제 쿼리(인덱스 탄 due 큐 조회)는 **0.3ms**다. 체감 지연 없음.
- 5만 행 전체를 elisp 리스트로 올려도 0.15s. 브라우저 전체 로드조차 견딘다.
- 인덱스 없는 `LIKE` 전체 스캔도 30ms 이내 — 단순 검색은 FTS 없이도 실용적이다.
- **트랜잭션 유무가 10배 차이를 만든다**(24k/s vs 240k/s). 배치 쓰기는 반드시
  `sqlite-transaction`으로 감싸야 한다.
- `sha1`(csum 계산)과 `json-parse-string`은 C로 구현돼 있어 충분히 빠르다.
- native-comp가 없어도 문제되지 않는다. 무거운 일은 전부 C 레벨(SQLite/sha1/json)에서 일어난다.

주의: 미측정 영역은 (a) 50만 카드 이상 대형 컬렉션, (b) 정렬 필드 기준 브라우저 페이지네이션,
(c) 통계 화면이 요구하는 대량 revlog 집계다.

### 6. 스케줄러 — SM-2는 쉽고, FSRS는 "적용만" 하면 된다

실제 `deck_config`가 무엇을 들고 있는지 확인:

```
F1. deck_config 키: ['answerAction','autoplay','buryInterdayLearning','desiredRetention','dyn',
    'easyDaysPercentages','fsrsParams5','fsrsParams6','fsrsWeights','id','ignoreRevlogsBeforeDate',
    'interdayLearningMix','lapse','maxTaken','mod','name','new','newGatherPriority','newMix',
    'newPerDayMinimum','newSortOrder','questionAction','replayq','rev','reviewOrder',
    'secondsToShowAnswer','secondsToShowQuestion','sm2Retention','stopTimerOnAnswer','timer',
    'usn','waitForAudio','weightSearch']
F2. fsrs 관련: {'fsrsWeights': [], 'fsrsParams5': [], 'fsrsParams6': [],
                'desiredRetention': 0.9, 'ignoreRevlogsBeforeDate': '', 'sm2Retention': 0.9}
F4. cards.data 예시: [[.., '{"lrt":1789284480}'], [.., '{}'], [.., '{}']]
F6. sched_ver=2, v3_scheduler=True
```

**FSRS 파라미터(`fsrsParams5`/`fsrsParams6`)는 컬렉션 안에 저장돼 있다.**
따라서 "복습 시 적용"에는 **최적화기가 전혀 필요 없다.** 필요한 것은:

1. `deck_config.config` protobuf에서 파라미터 float 배열과 `desiredRetention`을 읽기
2. `cards.data` JSON에서 메모리 상태(안정성 S / 난이도 D)를 읽기 — 현재는 `{}` 또는 `{"lrt":...}`
3. FSRS 갱신 공식(초등 산술 + `exp`/`pow`, elisp 기본 제공)으로 다음 간격 계산
4. 결과를 `cards` + `revlog` + `cards.data`에 기록

FSRS **파라미터 최적화**(수천 건 revlog로 가중치를 경사하강)는 전혀 다른 문제다.
elisp로 가능은 하나 매우 느리고 검증이 어렵다. **범위 밖으로 두고, 최적화는 Anki 본체나
브리지 백엔드에 위임**하는 것이 옳다. 사용자는 Anki 데스크톱에서 한 번 최적화하고,
elisp 백엔드는 그 결과를 읽어 적용만 한다.

SM-2는 순수 elisp로 즉시 구현 가능하다. 이번 검증에서 약 15줄로 작성해 동작시켰다.

### 7. 종단 검증 — **Anki Rust 백엔드가 elisp의 쓰기를 수용한다**

가장 결정적인 실험이다. 번들 Anki 26.08.1로 컬렉션을 만들고, **순수 elisp만으로**
(a) 신규 카드에 SM-2로 "Good" 답하기, (b) 노트+카드 신규 생성, (c) `config.val` 갱신을 수행한 뒤,
**Anki의 Rust 백엔드로 다시 열어** 무결성을 검사했다.

elisp 측:

```
E0. col.crt=1789239600 today=0 schema-ver=18
E1. 답할 카드(신규): id=1789284480106 queue=0 due=1 ivl=0 factor=0
E2. SM-2 결과: type=2 queue=2 ivl=1 factor=2500 reps=1 lapses=0
E3. cards UPDATE + revlog INSERT + col.mod 커밋 완료
E4. 순수 elisp 로 노트+카드 추가 완료 nid=1789284480248 csum=1582194648
E5. config.val 쓰기 후 typeof="blob" val="1"
```

Anki Rust 백엔드 측 검증:

```
V1. Anki Rust 백엔드가 컬렉션 열기: OK, ver= 18
V2. 카드 수: 6 노트 수: 6
V3. elisp 생성 노트 검색 결과: [1789284480248]
     fields= ['Elisp제작 질문', 'Elisp제작 답'] tags= [] notetype= Basic
V4. elisp 이 답한 카드: [[1789284480106, 2, 2, 1, 1, 2500, 1]]
V5. revlog: [[1789284480247, 1789284480106, 3, 1, 2500, 4200, 0]]
V6. fix_integrity 결과: ('Added last review time to ⁨1⁩ card.\nDatabase rebuilt and optimized.', False)
V7. 검사 후 카드/노트 수: 6 6
V8. 스케줄러 큐 길이: 5
V9. 덱 트리: [('Default', 5, 0)]
V10. 정상 close
```

- **elisp가 만든 노트를 Anki가 자기 검색 문법으로 찾아낸다**(`find_notes('Elisp제작')`).
  즉 `csum` 계산과 `flds`의 `\x1f` 구분자 처리가 정확했다.
- `fix_integrity()`가 손상을 보고하지 않았다(반환값 두 번째가 `False` = 재업로드 불필요).
  카드/노트 수도 보존됐다.
- 스케줄러가 elisp 생성 카드를 정상적으로 큐에 넣었다.
- 유일한 자동 보정은 `"Added last review time to 1 card"` — Anki 26이 `cards.data`에
  `{"lrt": ...}`(last review time)을 기대하는데 elisp가 안 썼기 때문이다. **양성이지만
  네이티브 백엔드가 반드시 채워야 할 필드**임을 알려준다.

`csum` 재현도 확인했다 — Anki 규칙은 `sha1(sfld의 UTF-8)`의 앞 8 hex를 정수로 읽는 것이며,
elisp `(string-to-number (substring (sha1 (encode-coding-string sfld 'utf-8)) 0 8) 16)`으로 일치했다.

---

## 현재 브리지 경계면 목록

### 프로세스·RPC 기반 구조

| 역할 | 정의 위치 |
|---|---|
| 동기 RPC 본체 | `lisp/emacs-anki.el:1604` `emacs-anki--request` |
| RPC 얇은 래퍼 | `lisp/emacs-anki.el:1624` 부근 `emacs-anki--rpc` |
| 프로세스 기동 | `lisp/emacs-anki.el:1548` `emacs-anki-start` |
| 프로세스 종료 | `lisp/emacs-anki.el:1575` `emacs-anki-stop` |
| 생존 확인 | `lisp/emacs-anki.el:1296` `emacs-anki--process-live-p` |
| 출력 필터 | `lisp/emacs-anki.el:1498` `emacs-anki--process-filter` |
| 센티넬 | `lisp/emacs-anki.el:1514` `emacs-anki--process-sentinel` |
| 응답 라인 소비 | `lisp/emacs-anki.el:1531` `emacs-anki--consume-line` |
| 브리지 디스패치 | `scripts/emacs_anki_bridge.py:1991` `dispatch()` |
| 컬렉션 경로 주입 | `lisp/emacs-anki.el:1313` (`EMACS_ANKI_COLLECTION_PATH` 환경변수) |
| 경로 defcustom | `lisp/emacs-anki.el:151` `emacs-anki-collection-path` |

프로토콜은 JSON-lines다. 요청은 `{"id":N,"api":"...","args":{...}}`, 응답은
`ok`/`result`/`error` 3필드. elisp는 `emacs-anki--pending` 해시에 4슬롯 벡터 티켓을 넣고
`accept-process-output`으로 기다린다(기본 타임아웃 20초). 실패 시 `error` 시그널을 올린다.

`emacs-anki--request`가 **이미 유일한 관문**이라는 점이 중요하다. 모든 RPC가 여기를 통과한다.

### 브리지 API 전체 47개

`scripts/emacs_anki_bridge.py`의 `dispatch()` 분기를 전수 추출한 결과다
(`grep -n 'if api == "\|elif api == "' | sed ... | sort`, 47줄).

| API | 분류 | 네이티브 백엔드 가능성 |
|---|---|---|
| `bridge_ping` | 헬스체크 | 자명 |
| `browser_card` | 읽기 | 가능 |
| `browser_search` | 읽기 + **검색문법 파서** | 부분 (아래 참조) |
| `cards_bury` / `cards_unbury` | 스케줄러 쓰기 | 가능 (`cards.queue`) |
| `cards_forget` | 스케줄러 쓰기 | 가능 |
| `cards_reschedule` / `cards_set_due_date` | 스케줄러 쓰기 | 가능 |
| `cards_set_flag` | 쓰기 | 가능 (`cards.flags`) |
| `cards_suspend` / `cards_unsuspend` | 스케줄러 쓰기 | 가능 |
| `config_get` | 읽기 | 가능 (`config` 테이블) |
| `deck_create` | **구조 쓰기** | **불가 (unicase)** |
| `deck_set_current` | 쓰기 | 가능 (`config.val`) |
| `deck_tree_flat` | 읽기 + 집계 | 가능 (덱 이름 투영은 통과) |
| `export_file` / `export_start` / `export_poll` | 압축·미디어 | 외부 바이너리 필요 |
| `filtered_deck_create` / `_rebuild` / `_empty` / `_order_labels` | **구조 쓰기 + 스케줄러** | **불가 (unicase)** |
| `import_file` / `import_csv_metadata` | 압축·미디어·구조 | 외부 바이너리 + 부분 불가 |
| `ir_all_cards` / `ir_due_cards` | 읽기 | 가능 |
| `media_export` / `media_import` / `media_write_batch` | 파일 IO | 가능 (elisp 파일 API) |
| `note_create` / `notes_create_batch` | 쓰기 | 가능 (`notes`+`cards`) |
| `note_update` / `notes_update_batch` | 쓰기 | 가능 |
| `notes_delete` | 쓰기 | 가능 (`notes` 삭제 + `graves`) |
| `note_tags_add` / `note_tags_remove` | 쓰기 | **부분** (`notes.tags`는 가능, `tags` 레지스트리 불가) |
| `note_type_ensure` / `note_type_set_kind` | **구조 쓰기** | **불가 (unicase)** |
| `plugins_list` | 파일시스템 | 가능 |
| `stats_report` | 읽기 + HTML 생성 | 가능하나 렌더링 재구현 필요 |
| `study_answer` | 스케줄러 쓰기 | **가능 (실증됨)** |
| `study_next` | 읽기 + **템플릿 렌더링** | 부분 (아래 참조) |
| `study_undo` | 쓰기 | 별도 실행취소 스택 필요 |
| `sync_login` / `sync_run` / `sync_start` / `sync_poll` | 네트워크 | **미검증, 고위험** |

`browser_search`와 `study_next`가 특히 무겁다. 전자는 Anki 검색 문법(`deck:`, `is:due`,
`-tag:`, 정규식, 괄호·부울)을 SQL로 컴파일해야 하고, 후자는 노트타입 템플릿의 Mustache 변형
(`{{Front}}`, `{{cloze:Text}}`, `{{#Cond}}`, `{{type:...}}`, filter 체인)을 렌더링해야 한다.
둘 다 Anki Rust 구현의 상당 부분이다.

### elisp 호출 지점

리터럴 API 이름으로 호출하는 지점은 **55곳**이다(`grep -n 'emacs-anki--rpc "\|emacs-anki--request "' lisp/*.el`).

| API | 호출 위치 |
|---|---|
| `browser_card` | `emacs-anki.el:4729`, `5339`, `5488`, `5625`, `5637` |
| `browser_search` | `emacs-anki.el:799`, `813`, `824`, `4623`, `5382` |
| `cards_reschedule` | `emacs-anki.el:5594` |
| `cards_set_flag` | `emacs-anki.el:4425` |
| `config_get` | `emacs-anki.el:1321`, `7390` |
| `deck_create` | `emacs-anki.el:2635` |
| `deck_set_current` | `emacs-anki.el:4601` |
| `deck_tree_flat` | `emacs-anki.el:2452`, `2698` |
| `export_poll` | `emacs-anki.el:1863` |
| `export_start` | `emacs-anki.el:7308` |
| `filtered_deck_create` | `emacs-anki.el:2595` |
| `filtered_deck_empty` | `emacs-anki.el:2568`, `4540` |
| `filtered_deck_order_labels` | `emacs-anki.el:2585` |
| `filtered_deck_rebuild` | `emacs-anki.el:2548`, `4522` |
| `import_csv_metadata` | `emacs-anki.el:7199` |
| `import_file` | `emacs-anki.el:7169` |
| `ir_due_cards` | `emacs-anki.el:7442` |
| `media_export` | `emacs-anki.el:4981` |
| `media_import` | `emacs-anki.el:5811`, `6149` |
| `media_write_batch` | `emacs-anki-image-occlusion.el:915`, `1060` |
| `note_create` | `emacs-anki.el:6586`, `6734`, `emacs-anki-image-occlusion.el:1028` |
| `notes_create_batch` | `emacs-anki.el:6656`, `6755`, `6942`, `emacs-anki-image-occlusion.el:933`, `1074` |
| `notes_delete` | `emacs-anki-image-occlusion.el:912` |
| `notes_update_batch` | `emacs-anki.el:6932` |
| `note_type_ensure` | `emacs-anki.el:6568` |
| `note_update` | `emacs-anki.el:5866` |
| `plugins_list` | `emacs-anki.el:7349` |
| `stats_report` | `emacs-anki.el:4150` |
| `study_answer` | `emacs-anki.el:4448` |
| `study_next` | `emacs-anki.el:4270` |
| `study_undo` | `emacs-anki.el:4482` |
| `sync_login` | `emacs-anki.el:1703` |
| `sync_poll` | `emacs-anki.el:2078` |
| `sync_run` | `emacs-anki.el:2056` |
| `sync_start` | `emacs-anki.el:2149` |

**추가로 API 이름을 변수로 받는 동적 디스패치 헬퍼가 6곳 있다.** 이것들은 이미 부분적인
"좁은 허리"이며, 추상화 작업에서 그대로 활용할 수 있다.

| 헬퍼 | 위치 |
|---|---|
| `emacs-anki--study-card-action (api &optional args)` | `emacs-anki.el:4315` |
| `emacs-anki--study-note-tag-action (api tags)` | `emacs-anki.el:4329` |
| `emacs-anki--card-action (api &optional args)` | `emacs-anki.el:4647` |
| `emacs-anki--card-tag-action (api tags)` | `emacs-anki.el:4704` |
| `emacs-anki-browser--card-action (api &optional args)` | `emacs-anki.el:5505` |
| `emacs-anki-ir--rpc (api args &optional timeout)` | `emacs-anki-ir.el:26` |

파일별 호출 밀도: `emacs-anki.el` 57건, `emacs-anki-image-occlusion.el` 7건,
`emacs-anki-ir.el` 1건(래퍼). 나머지 elisp 파일은 브리지를 직접 부르지 않는다.

`emacs-anki-ir.el`은 `emacs-anki-ir--rpc`로 이미 **자체 관문을 갖고 있고** 에러를 삼켜
`nil`을 반환한다(`emacs-anki-ir.el:26-33`). IR은 별도 저장소를 쓰지 않고 같은 브리지를 쓴다.

**백엔드 선택 변수는 아직 존재하지 않는다.** `emacs-anki-backend`는 코드베이스에 없고,
설정은 `emacs-anki-collection-path`(`emacs-anki.el:151`) 하나뿐이다.

---

## 백엔드 추상화 설계안

### 원칙

1. **기존 47개 API 이름을 그대로 계약으로 삼는다.** 새 계약을 정의하지 않는다.
2. **`emacs-anki--request`가 이미 유일 관문이므로, 디스패치를 그 자리에 끼운다.**
3. **네이티브가 못 하는 것은 숨기지 않고 명시적으로 거절한다.** 조용한 폴백 금지.

### 결정 1: 기존 API 이름을 계약으로 유지한다

**결정**: `study_next`, `browser_search` 같은 현재 47개 이름과 인자/반환 JSON 모양을
백엔드 계약으로 동결하고, 네이티브 백엔드가 이를 구현한다.

**근거**:
- 호출 지점이 55곳 + 동적 6곳이다. 계약을 바꾸면 **전부 손대야 하고**, 그 작업은 네이티브
  백엔드의 실현 가능성과 무관한 순수 리스크다.
- 현재 계약은 이미 "프론트엔드 지향"으로 설계돼 있다(`AGENTS.md`의 백엔드 규칙과 일치).
  Anki 내부 자료구조가 아니라 elisp UI가 원하는 모양으로 되어 있어 재사용 가치가 높다.
- 두 백엔드가 같은 계약을 만족하면 **동일 UI 코드로 A/B 대조 테스트가 가능하다.**
  이건 네이티브 백엔드의 정확성을 검증할 유일하게 현실적인 수단이다.

**대안과 기각 사유**:
- *새 계약을 정의(정규화된 레코드 타입 등)*: 이론적으로 깔끔하나, 두 백엔드를 동시에
  새 계약에 맞추는 작업이 되어 위험이 곱해진다. 기각.
- *네이티브 전용 저수준 API를 별도로 노출*: UI가 백엔드를 알게 되어 추상화가 무의미해진다. 기각.

**하위 호환성**: 완전히 보존된다. 기존 브리지 백엔드는 디스패처가 추가되기 전과
동일한 경로를 탄다.

### 결정 2: 디스패치를 `emacs-anki--request` 한 곳에 모은다

**결정**: `emacs-anki--rpc`를 **유일한 공개 진입점**으로 승격하고, 그 안에서
`emacs-anki-backend` 값에 따라 분기한다. `emacs-anki--request`는 브리지 백엔드의
*구현 함수*로 강등한다.

```
현재:  호출지점 55곳 ──→ emacs-anki--rpc ──→ emacs-anki--request ──→ 파이썬 프로세스

이후:  호출지점 55곳 ──→ emacs-anki--rpc ──┬─ 'emacs-anki   → emacs-anki--request (기존 그대로)
                                            └─ 'anki-native → emacs-anki-native-dispatch
```

**마이그레이션 경로** (각 단계가 독립적으로 배포 가능하다):

1. **1단계 (무동작 변경)**: `emacs-anki-backend` defcustom 추가, 기본값 `'emacs-anki`.
   `emacs-anki--rpc`에 분기를 넣되 네이티브 가지는 `unsupported` 에러만 던진다.
   기존 동작은 비트 단위로 동일. 회귀 위험 0.
2. **2단계 (읽기 전용 네이티브)**: `config_get`, `deck_tree_flat`, `browser_card`,
   `ir_due_cards`, `ir_all_cards` 구현. 이 단계에서 **컬렉션에 절대 쓰지 않는다.**
   브리지와 결과를 대조하는 테스트를 붙인다.
3. **3단계 (학습 루프 쓰기)**: `study_next`, `study_answer`, `cards_*`.
   종단 검증에서 안전성이 확인된 영역이다.
4. **4단계 (노트 CRUD)**: `note_create`, `note_update`, `notes_*`.
5. **구조 변경 API는 영구히 네이티브 미지원**으로 남긴다(결정 3).

**동적 헬퍼 6곳은 손대지 않아도 된다.** 이미 `emacs-anki--rpc`를 부르므로 자동으로
디스패치를 탄다. 이게 현재 구조의 큰 이점이다.

### 결정 3: 미구현 API는 **명시적 에러**로 처리하고, 폴백은 옵트인으로만 둔다

**결정**: 네이티브 백엔드가 구현하지 않은 API는 `emacs-anki-unsupported` 에러 심볼을
시그널한다. 자동 폴백은 기본 꺼둔다.

**근거**:
- `unicase` 제약은 **일시적 미구현이 아니라 구조적 불가**다(확장 로드가 차단됨).
  "나중에 구현하면 됨" 목록에 섞어두면 잘못된 기대를 낳는다.
- 조용한 폴백은 **사용자가 지금 무엇이 자기 컬렉션을 만지고 있는지 모르게 만든다.**
  덱 생성만 파이썬이 처리하는 동안 파이썬 프로세스가 컬렉션을 열면, elisp가 쥔
  SQLite 핸들과 **동시 쓰기 충돌**이 난다. 이건 데이터 손상 경로다.
- 폴백을 원하는 사용자를 위해 `emacs-anki-backend-fallback` (기본 `nil`)을 제공하되,
  폴백 시 **elisp 측 DB 핸들을 먼저 닫고** 브리지에 위임한 뒤 재개방하는 절차를 강제한다.

**대안과 기각 사유**:
- *항상 자동 폴백*: 위 동시성 위험 + 사용자가 "네이티브 백엔드"를 쓴다고 믿으면서
  실제로는 파이썬을 띄우는 상태가 된다. 기각.
- *네이티브에서 구조 변경을 억지로 지원(스키마 재작성 등)*: Anki 호환성을 깬다. 기각.

에러는 API 이름과 사유를 담아야 한다. 예: `"deck_create: 네이티브 백엔드는 덱 생성을
지원하지 않습니다 (SQLite unicase collation 부재). emacs-anki-backend 를 'emacs-anki 로
전환하거나 Anki 본체에서 덱을 먼저 만드십시오."`

### 결정 4: 파일 분할

**결정**: 네이티브 백엔드를 계층별 5개 파일로 나눈다. 기존 파일은 최소로만 수정한다.

| 새 파일 | 책임 |
|---|---|
| `lisp/emacs-anki-backend.el` | 백엔드 계약 정의. `emacs-anki-backend` defcustom, `emacs-anki--rpc` 디스패치, `emacs-anki-unsupported` 에러 심볼, 백엔드 능력 조회(`emacs-anki-backend-supports-p`) |
| `lisp/emacs-anki-native-db.el` | SQLite 접근 계층. 컬렉션 열기/닫기, 트랜잭션 헬퍼, **BLOB 쓰기 시 `CAST(? AS BLOB)` 강제**, `unicase` 회피 규칙, 스키마 버전 확인 |
| `lisp/emacs-anki-native-proto.el` | protobuf wire codec (`pb-decode`/`pb-encode`/varint). 알 수 없는 필드 보존형 편집. 필요한 필드의 의미 매핑을 점진적으로 축적 |
| `lisp/emacs-anki-native-sched.el` | SM-2 + FSRS **적용**. `deck_config`에서 파라미터 읽기, `cards`/`revlog`/`cards.data` 갱신. 최적화는 범위 밖 |
| `lisp/emacs-anki-native.el` | 47개 API 계약 구현체. 위 3개 계층을 조합해 `study_next` 등을 제공. 미지원 API 테이블 보유 |

`browser_search`의 검색문법 컴파일러와 `study_next`의 템플릿 렌더러는 규모가 커지면
각각 `emacs-anki-native-search.el`, `emacs-anki-native-render.el`로 다시 분리한다.
**처음부터 나누지 않는다** — 어느 부분이 실제로 커지는지 모르는 상태에서의 분할은 추측이다.

**기존 파일 수정 범위**:
- `emacs-anki.el`: `emacs-anki--rpc` 정의를 `emacs-anki-backend.el`로 옮기고 `require` 추가.
  `emacs-anki--request`는 이름 그대로 두되 브리지 구현으로 문서화. **55개 호출 지점은 무수정.**
- 나머지 elisp 파일: 수정 없음.

### 경합·안전 규칙 (설계의 일부로 못박을 것)

1. **한 번에 한 백엔드만 컬렉션을 연다.** 백엔드 전환 시 이전 백엔드를 완전히 종료한다.
2. **네이티브 백엔드는 Anki 데스크톱이 실행 중이면 쓰기를 거부한다.** Anki는 컬렉션을
   잠그지만, `.anki2-wal` 존재와 무관하게 동시 쓰기는 위험하다. 기동 시 확인한다.
3. **모든 쓰기는 `usn=-1`로 표시한다.** 싱크가 로컬 변경으로 인식하게 하는 Anki 규약이다.
   종단 검증에서 이 방식으로 `fix_integrity` 통과를 확인했다.
4. **`col.mod`를 갱신한다.** Anki가 변경 감지에 쓴다.
5. **삭제는 `graves`에 기록한다.** 그러지 않으면 싱크가 삭제를 전파하지 못한다.
6. **`cards.data`의 `lrt`(last review time)를 채운다.** 종단 검증 `V6`이 이 누락을 잡아냈다.
7. **스키마 버전을 확인하고 거부한다.** `col.ver != 18`이면 네이티브 백엔드를 켜지 않는다.
   본 조사는 v18에 대해서만 유효하다.

---

## 난이도/리스크 등급표

| 구성요소 | 등급 | 근거 |
|---|---|---|
| SQLite 읽기 (notes/cards/revlog/config/col) | **쉬움** | 전 타입 왕복 확인. 53비트 초과 정수 정확. 인덱스 쿼리 0.3ms |
| SQLite 쓰기 (notes/cards/revlog/config/graves) | **쉬움** | 종단 검증에서 Anki `fix_integrity` 통과 (`V6`) |
| BLOB 왕복 | **쉬움 (단, 함정 있음)** | `CAST(? AS BLOB)` 필수. 미적용 시 조용히 TEXT가 됨(`A1`) |
| 트랜잭션·배치 쓰기 | **쉬움** | 롤백/커밋 정상. 트랜잭션 사용 시 240k rows/s (`PERF-2`) |
| 성능 (5만 카드) | **쉬움** | 모든 핵심 쿼리 30ms 이내. native-comp 불필요 |
| protobuf 왕복 (필드 보존) | **쉬움** | 실제 Anki BLOB 33/33 바이트 동일 (`P1`). 약 40줄 |
| protobuf 필드 의미 해석 | **보통** | 필요한 필드만 점진 매핑. float 배열은 IEEE754 디코딩 추가 필요 |
| SM-2 스케줄러 | **쉬움** | 15줄로 구현·검증. 부동소수 불필요 |
| FSRS **적용** | **보통** | 파라미터가 `deck_config.fsrsParams5/6`에 저장돼 있음 (`F2`). `exp`/`pow`만 필요 |
| FSRS **파라미터 최적화** | **어려움 (범위 밖 권장)** | 수천 revlog 경사하강. Anki 본체에 위임 |
| HTTP 바이너리 POST + 커스텀 헤더 | **쉬움** | 64KB 왕복 Content-Length 정확 일치 (`H4a`), 커스텀 헤더 전달 확인 |
| HTTPS/TLS | **쉬움** | GnuTLS 컴파일됨, ALPN·TLS1.3 확장 보유 |
| 대용량(수백MB) 업로드 | **보통** | `url.el`은 전량 메모리 적재·스트리밍 부재. `curl` 위임 권장. **미측정** |
| 압축 해제 (gzip/zlib) | **쉬움** | `zlib-decompress-region` 동작 (`Z5`) |
| 압축 (deflate) | **불가 (elisp 단독)** | 압축 함수가 존재하지 않음 (`Z1`). 외부 `gzip` 필수 |
| raw deflate 해제 (ZIP 엔트리) | **불가 (elisp 단독)** | `zlib-decompress-region` 실패 (`Z5` zsrc.raw) — `.apkg` 직접 파싱 불가 |
| zstd 처리 | **불가 (elisp 단독)** | 관련 심볼 전무 (`Z3`). 외부 `zstd` 바이너리 필수 |
| `.apkg` import/export | **어려움** | zip(raw deflate) + 신형은 zstd. 외부 바이너리 조합 필요 |
| 미디어 파일 IO | **쉬움** | elisp 파일 API로 충분. `call-process-region` 바이너리 안전 확인 (`Z7`) |
| 덱 생성/이름변경 | **불가** | `unicase` — INSERT/UPDATE 무조건 실패, 확장 로드 차단 |
| 노트타입 생성/수정 | **불가** | 동일 |
| 필터덱 생성/재구축 | **불가** | `decks` 쓰기를 요구 |
| `tags` 레지스트리 읽기 | **불가** | `WITHOUT ROWID` + PK unicase → `no query solution` |
| 노트 태그 편집 (`notes.tags`) | **쉬움** | `notes` 테이블은 영향 없음. 단 레지스트리 동기화는 못 함 |
| 덱/노트타입 **읽기** | **보통** | 단순 투영 SELECT는 통과. `WHERE`/`ORDER BY`는 `COLLATE BINARY` 필요(의미 차이 발생) |
| 검색 문법 (`deck:`, `is:due`, 부울) | **어려움** | Anki 문법 → SQL 컴파일러 신규 작성. 부분집합부터 시작 권장 |
| 카드 템플릿 렌더링 (Mustache 변형) | **어려움** | `{{cloze:}}`, 조건절, filter 체인. Anki Rust 구현의 상당 부분 |
| 통계 리포트 | **보통~어려움** | 데이터 집계는 쉬우나 HTML/그래프 재현이 큼 |
| 실행취소 (`study_undo`) | **보통** | Anki의 실행취소 스택이 없으므로 elisp 자체 저널 필요 |
| AnkiWeb 싱크 | **어려움 (미검증, 고위험)** | 프로토콜 자체를 조사하지 않음. 실패 시 컬렉션 손상 가능 |
| Anki 데스크톱과 동시 실행 | **위험** | 동시 쓰기 방지 장치 필요 |

---

## 불명 / 추가 조사 필요

1. **AnkiWeb 싱크 프로토콜 전체가 미검증이다.** 이번 조사는 HTTP 전송 계층(바이너리 POST,
   커스텀 헤더, TLS)만 확인했다. 실제 엔드포인트·인증 흐름·페이로드 인코딩(protobuf + zstd로
   추정)·충돌 해소 규칙·`usn`/`ls` 관리는 전혀 보지 않았다. **잘못 구현하면 원격 컬렉션을
   손상시킬 수 있으므로 네이티브 백엔드의 마지막 단계로 미뤄야 하고, 그 전까지 싱크는
   무조건 브리지에 위임해야 한다.**

2. **`unicase`의 정확한 정렬 의미를 모른다.** Rust 쪽 구현을 읽지 않았으므로 `COLLATE BINARY`
   우회가 어떤 케이스에서 실제로 다른 결과를 내는지(대소문자 혼합 덱 이름, 유니코드 정규화,
   한글 자모 분리 등) 미확인이다. 덱 이름 조회의 오동작 가능성이 남아 있다.

3. **Emacs 확장 allowlist가 왜 모든 이름을 거부했는지 불명확하다.** 문서상 허용된
   `pcre`/`csvtable` 등도 거부됐다. 특정 디렉터리 조건이나 빌드 플래그 문제일 수 있다.
   만약 우회 가능하다면 `unicase` 블로커가 통째로 사라지므로 **가장 가치 높은 후속 조사**다.
   Emacs 30 이상에서 동작이 달라지는지도 확인 대상이다.

4. **Emacs 동적 모듈(`MODULES` 지원됨) 경로를 평가하지 않았다.** 작은 C 모듈이
   `unicase`를 등록한 SQLite 핸들을 제공하면 모든 제약이 풀린다. 다만 "elisp만으로"라는
   전제를 벗어나고 플랫폼별 빌드 배포 문제가 생긴다. 파이썬 브리지 대비 실익 비교가 필요하다.

5. **대형 컬렉션(50만 카드 이상) 미측정.** 5만까지는 여유로웠으나 선형 외삽이 안전한지,
   특히 브라우저 전체 로드와 revlog 집계에서 메모리가 어떻게 되는지 확인하지 않았다.

6. **멀티메가바이트 HTTP 업로드 미측정.** `url.el`이 100MB급 바디를 어떻게 다루는지
   (메모리, 타임아웃, 진행률) 실측이 필요하다.

7. **`cards.data` JSON 스키마가 문서화되지 않았다.** `{"lrt":...}` 외에 FSRS 메모리 상태가
   어떤 키로 들어가는지 확인하지 못했다(이번 컬렉션은 FSRS 미사용이라 비어 있었다).
   FSRS 적용 구현 전에 FSRS 켜진 실제 컬렉션으로 재조사해야 한다.

8. **`col.ver=18` 이외 스키마 미확인.** 구버전 컬렉션(v11 등)은 `col.conf/models/decks`에
   JSON이 들어 있어 오히려 unicase 제약이 없을 수 있다. 마이그레이션 경로 판단에 영향을 준다.

9. **실행취소 의미론 미조사.** Anki의 실행취소는 백엔드 op 단위다. elisp 자체 저널이
   Anki와 섞였을 때 무엇이 되돌려지는지 정의되지 않았다.

10. **템플릿 렌더링·검색 문법의 "충분한 부분집합"이 무엇인지 미정.** 전체 구현은 비현실적이지만,
    실사용의 몇 %를 덮으면 쓸 만한지에 대한 데이터가 없다. 사용자 컬렉션의 실제 노트타입·
    검색 패턴 표본 조사가 선행돼야 한다.
