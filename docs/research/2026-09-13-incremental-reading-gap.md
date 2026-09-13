# Incremental Reading 갭 분석 (emacs-anki vs 외부 레퍼런스)

- 작성일: 2026-09-13
- 대상 리비전: `62e8577` (main, clean)
- 범위: `lisp/emacs-anki-ir*.el`, `test/emacs-anki-ir*.el`, `docs/superpowers/specs/2026-03-2{6,7}-*`, `scripts/emacs_anki_bridge.py`
- 외부 레퍼런스: mir.el, org-inc, tvhong/incremental-reading, aleksejrs/anki-2.0-vsa-and-ire, AnkiWeb 1013949798(Incremento), parallel reading 자료 2건
- 코드 변경 없음 (읽기 전용 조사)

---

## 현재 emacs-anki IR 기능 목록

### 아키텍처 (2-layer)

`lisp/emacs-anki-ir.el:4-11` 주석에 명시된 대로 콘텐츠 레이어(Org heading ↔ 기존 emacs-anki push/pull)와 스케줄링 레이어(Anki `IR Meta` 카드)가 분리돼 있습니다. v2에서 `ANKI_IR_*` org 프로퍼티를 제거하고 SRS 상태를 Anki 쪽에만 두는 것이 설계 목표입니다 (`docs/superpowers/specs/2026-03-27-ir-v2-architecture-design.md`).

단, 이 원칙에는 실제 코드상 예외가 3개 남아 있습니다.

- `ANKI_IR_READ_POINT` — `lisp/emacs-anki-ir-backend-org.el:91-93` (org 백엔드는 org 프로퍼티에도 계속 기록), `lisp/emacs-anki-ir.el:947-951`
- `ANKI_IR_HIGHLIGHTS` / `ANKI_IR_IGNORES` — `lisp/emacs-anki-ir-backend-org.el:160-169`
- `ANKI_IR_TYPE` — 대시보드 사이드바가 v1 잔재를 걸러내는 데 사용 (`lisp/emacs-anki-ir-dashboard.el:816`)

### 데이터 모델

`IR Meta` 노트 타입은 17개 필드로 정의됩니다 (`lisp/emacs-anki-ir.el:67-92`).

`IRType`, `Title`, `OrgID`, `SourcePath`, `SourceHash`, `ParentOrgID`, `RefTitle`, `RefAuthor`, `RefSource`, `Content`, `IRPriority`, `IRInterval`, `IRAFactor`, `IRReviewCount`, `IRStatus`, `IRReadPoint`, `IRCreated`

- 모델 프로비저닝: `emacs-anki-ir--ensure-meta-model` (`lisp/emacs-anki-ir.el:94-103`), 세션당 1회 캐시
- 메타 카드 생성: `emacs-anki-ir--create-meta-card` (`lisp/emacs-anki-ir.el:116-141`)
- 카드 필드 접근자: `--card-interval` / `--card-a-factor` / `--card-review-count` / `--card-note-id` / `--card-org-id` (`lisp/emacs-anki-ir.el:144-176`)
- Cloze/QA에는 IR Meta 카드를 만들지 않음 (`lisp/emacs-anki-ir.el:824`, `:866` 주석 및 구현)

기본값 (`lisp/emacs-anki-ir-state.el`)

| 변수 | 값 | 위치 |
|---|---|---|
| `emacs-anki-ir-default-priority` | 50 (0=최고, 100=최저) | `:20` |
| `emacs-anki-ir-extract-priority-boost` | 5 | `:24` |
| `emacs-anki-ir-initial-interval` | 1.0일 | `:30` |
| `emacs-anki-ir-extract-initial-interval` | 2.0일 | `:34` |
| `emacs-anki-ir-default-a-factor` | 2.0 | `:38` |
| `emacs-anki-ir-again-interval` | 1일 | `:42` |
| `emacs-anki-ir-deck` | `"IR"` | `emacs-anki-ir.el:37` |
| `emacs-anki-ir-priority-step` | 10 | `emacs-anki-ir.el:41` |
| `emacs-anki-ir-directory` | `~/org/ir/` | `emacs-anki-ir.el:45` |
| `emacs-anki-ir-session-max-items` | nil(무제한) | `emacs-anki-ir.el:54` |

### 큐와 스케줄링

- 큐 구성: `emacs-anki-ir--build-queue` (`lisp/emacs-anki-ir.el:217-241`) — 브리지 `ir_due_cards` 호출 결과를 Anki 필드에서 직접 enrich
- 정렬: `emacs-anki-ir--sort-queue` (`lisp/emacs-anki-ir.el:201-215`) — priority 오름차순 → `IRCreated` → `IRType` 문자열 순
- 브리지 쿼리: `scripts/emacs_anki_bridge.py:1964-1989` — `"deck:IR" is:due`. `ir_all_cards`는 `include_suspended=True`로 같은 함수 재사용 (`:2096-2098`)
- 세션 구조체: `cl-defstruct emacs-anki-ir-session` (`lisp/emacs-anki-ir.el:180-189`) — queue / current-index / current-card / current-backend / current-buffer / started-at / stats / later-queue / window-config
- 세션 시작: `emacs-anki-ir-read` (`lisp/emacs-anki-ir.el:246-288`) — 타입 필터, 최대 항목 캡, 시작 전 확인 프롬프트
- 타입별 진입점: `-read-articles` (`:290`), `-read-extracts` (`:296`)
- 진행: `emacs-anki-ir--advance` (`lisp/emacs-anki-ir.el:301-327`) — **content 카드는 전부 건너뜀**, 큐 소진 시 `later-queue` 드레인
- 종료: `emacs-anki-ir--end-session` (`lisp/emacs-anki-ir.el:430-477`) — 통계 버퍼, 윈도우 복원, IR 유틸 버퍼 정리, 사이드바 닫기

### 채점(grading)

| 명령 | 동작 | 위치 |
|---|---|---|
| `-good` | `new-interval = interval * a-factor`, `IRInterval`/`IRReviewCount` 갱신, `cards_set_due_date` | `:552-582` |
| `-again` | `IRReviewCount`만 증가, due를 `again-interval`(1일)로. **`IRInterval`은 그대로** | `:584-608` |
| `-later-today` | 세션 로컬 `later-queue`에 push (Anki 미변경) | `:610-616` |
| `-done` | `IRStatus=done` + `cards_suspend` | `:620-629` |
| `-dismiss` | `IRStatus=dismissed` + `cards_suspend` | `:631-640` |
| `-postpone` | `read-number`로 일수 입력 → `cards_set_due_date` | `:642-654` |
| `-reactivate` | `browser_search`로 OrgID 조회 → unsuspend + due 0 + `IRStatus=active` | `:656-679` |
| `-priority-up/down` | ±`priority-step`(10), 0~100 클램프 | `:1151-1183` |

`IRAFactor`는 생성 시 2.0으로 기록되고 (`:76`) 읽히기만 하며 (`:156-161`), **갱신하거나 설정하는 코드 경로가 존재하지 않습니다.**

### Extract → Cloze → Card 파이프라인

- `emacs-anki-ir-extract` (`:683-762`) — 자식 heading 생성, `ID`/`ANKI_DECK`/`ANKI_NOTE_TYPE=Basic`/`ANKI_TAGS=ir`, 본문을 `#+BEGIN_QUOTE`로 감쌈, IR Meta 카드 생성(`IRPriority = max(0, parent - 5)`, `IRInterval = 2.0`), 원문 하이라이트, read-point 갱신, 사이드바 refresh
- `emacs-anki-ir-extract-scheduled` (`:764-822`) — priority/interval을 명시 입력
- `emacs-anki-ir-cloze` (`:824-864`) — 키워드 문자열을 받아 `{{c1::keyword}}`로 치환, `ANKI_NOTE_TYPE=Cloze` 자식 heading. **IR Meta 카드 없음**
- `emacs-anki-ir-qa` (`:866-899`) — `** Front` / `** Back` 하위 heading, `Basic`. **IR Meta 카드 없음**
- Ref 정보(`RefTitle`/`RefAuthor`/`RefSource`)는 extract 생성 시 부모 카드에서 상속 (`:733-735`, `:806-808`)

### 백엔드 (읽기 지점·하이라이트)

`lisp/emacs-anki-ir-backend.el:14-39`에 9개 제네릭, `:43-50`에 major-mode → backend 매핑.

| 백엔드 | read-point 포맷 | 하이라이트 | split-points | 파일 |
|---|---|---|---|---|
| org | `anchor(40자)\|offset` | overlay + org 프로퍼티 직렬화 | 자식 heading 위치 | `-backend-org.el:62`, `:122-177`, `:112` |
| pdf | `page\|0.0` (y-ratio 항상 0.0) | `pdf-annot-add-highlight-markup-annotation` | 전체 페이지 번호 | `-backend-pdf.el:34`, `:52`, `:80` |
| epub | `chapter\|char-pos` (nov.el) | overlay, **세션 한정(영속화 없음)** | 챕터 인덱스 | `-backend-epub.el:57`, `:66`, `:103` |
| eww | `anchor\|offset` | overlay, **세션 한정** | 수평선(`─{3,}`) 위치 | `-backend-eww.el:56`, `:66`, `:105` |

org 백엔드만 하이라이트/무시 표시를 `ANKI_IR_HIGHLIGHTS`/`ANKI_IR_IGNORES`로 영속화하고 앵커 검색으로 복원합니다 (`-backend-org.el:140-158`).

### Import 파이프라인

- `--create-article-file` (`:1201-1225`) — slug.org 생성, 충돌 시 `-N` 접미사, `#+TITLE`/`#+SOURCE`
- `--import-create-article` (`:1227-1265`) — 파일 + IR Meta 카드 + 초기 due
- `-import-region` (`:1267`), `-import-buffer` (`:1286`, org은 `#+IR_ARTICLE_ID` in-place), `-import-file` (`:1333`, org/pdf/epub(`NOTER_DOCUMENT` + SHA-256)/plain-text 분기), `-import-url` (`:1408`, `url-retrieve-synchronously` + `shr-render-region`), `-import-noter` (`:1440`)

### 무결성

- `-check-integrity` (`:1474-1525`) — org heading ↔ Anki OrgID 교차 검증, `*IR Integrity*` 버퍼
- `-repair` (`:1527-1556`) — 메타 카드 누락 extract 재생성
- `--file-hash` SHA-256 (`:1192-1199`)

### UI

- reading minor mode 키맵 26개 바인딩 (`:498-532`), `` ` `` 퀵 메뉴 (`:1068`), `*IR Help*` (`:1104`), `*IR Info*` (`:1003`), `*IR Tree*` (`:966`)
- 헤더라인: 타입 / n/총 / Pri / Rev / RefTitle (`:479-495`)
- 대시보드 (`lisp/emacs-anki-ir-dashboard.el`): item 구조체(`:16-27`), 60초 캐시(`:30-49`), `ir_all_cards` fetch(`:53-66`), ParentOrgID 트리 조립(`:112`), 4개 뷰 Contents/Outstanding/Pending/Dismissed(`:439-457`, 키 `1`~`4`), 통계 패널(`:368-406`), ewoc 렌더(`:262`, `:319`), 폴드(`:502`, `:528`), 액션 `o`/`L`/`+`/`-`/`D`/`d`/`R`(`:539-677`), 키맵(`:718-745`)
- 사이드바 (`:769-923`): 폭 30, 세션 큐 미리보기 + 현재 article의 org 자식(Cloze/QA) 지연 로드(`:791-822`)

### 테스트로 고정된 동작 (37개 `ert-deftest`)

- `test/emacs-anki-ir-test.el` — due-cards RPC(`:15`), 메타 모델 보장(`:39`,`:55`), 큐 정렬(`:66`), 카드 분류(`:77`), 세션 구조체(`:89`), 헤더라인(`:101`), extract(`:114`), cloze(`:158`), priority ±(`:189`), 파일 수집(`:214`), 모델 필드(`:228`), reactivate(`:241`,`:268`), Anki 필드 기반 큐(`:282`), max-items(`:302`), article 필터(`:325`)
- `test/emacs-anki-ir-backend-test.el` — resolve/register(`:6`,`:14`), org region/position/highlight/ignore/read-point(`:23`~`:67`), pdf/epub/eww **로드 가능 여부만**(`:81`,`:85`,`:89`)
- `test/emacs-anki-ir-dashboard-test.el` — 트리 조립(`:60`), outstanding/pending 필터(`:89`,`:107`), pp 렌더(`:123`,`:156`)
- `test/emacs-anki-ir-import-test.el` — region import(`:12`), noter import(`:54`)
- `test/emacs-anki-ir-state-test.el` — org-id 보장(`:15`,`:26`), defcustom 존재(`:36`)

**채점 알고리즘(good/again의 interval 계산)에 대한 단위 테스트는 없습니다.**

### 확인된 결손 (외부 비교 이전)

1. `emacs-anki-ir-split`은 `(user-error "Split: not yet implemented")` 스텁 (`lisp/emacs-anki-ir.el:926-928`). 반면 4개 백엔드 모두 `split-points`를 구현해 둔 상태 — 전형적인 missing wiring.
2. `emacs-anki-ir-migrate.el`이 v2 스펙 모듈 목록에 "NEW"로 명시돼 있으나 (`docs/superpowers/specs/2026-03-27-ir-v2-architecture-design.md` 모듈 섹션) `lisp/`에 존재하지 않음.
3. `README.md`(203줄)에 IR 관련 서술이 전무. `grep -i incremental README.md`는 `:89`의 "incremental cloze"(OVCloze 무관 항목) 1건만 매치.
4. `IRAFactor` 필드가 실질적으로 죽은 상태 (생성 시 기록, 읽기만, 갱신 경로 없음).
5. `-again`이 interval을 축소하지 않음 — 반복 Again 후 Good 한 번이면 예전 긴 interval이 그대로 부활.

---

## 레퍼런스별 요약

### 1. mir.el (gvalson) — Emacs + denote + SQLite

출처: https://github.com/gvalson/mir.el, 소스: `mir.el`

- **데이터 모델**: SQLite. `topics(id TEXT PK, priority REAL, a_factor REAL, interval REAL, added, last_review, times_read, archived, archived_date, title, due)` + `topic_reviews(topic_id, review_datetime, priority, a_factor)` 리뷰 이력 테이블. 파일은 denote 명명규칙으로 `mir-archive-directory`에 저장되고, extract 계층은 `denote-sequence`의 파일명 시퀀스로 표현.
- **우선순위**: 0~100, 낮을수록 중요(SuperMemo 관례). 핵심은 **정규화**: `mir--rescale-priority-values-db`가 SQL 윈도우 함수(`ROW_NUMBER() OVER (ORDER BY priority, id)`)로 전체 topic의 priority를 0~100에 균등 재배분. topic 추가/우선순위 변경/아카이브 때마다 호출.
- **A-Factor**: `mir-scale-a-factor-by-priority`(기본 t)일 때 `new_af = 1.2 + priority/17.543859` → priority 0~100이 A-factor 1.2~6.9에 대응. 중요한(=priority 낮은) 항목일수록 interval이 천천히 자람. `mir--do-topic-review-db`에서 `new_interval = old_interval * old_af`로 갱신하고 `topic_reviews`에 이력 append.
- **Extract 파이프라인**: `mir-extract-or-import-from-region` → `mir--add-extract` → 자식 denote 시퀀스 파일 생성 + `mir--add-extract-to-db`(기본 priority는 부모와 동일, `C-u`면 직접 입력) → **`mir--extract-lower-parent-priority`가 부모를 `old_priority + (100/n_topics)*4`로 강등** (추출 후 부모가 자식 4개 뒤로 밀림). cloze/flashcard 변환은 미구현("scope currently does not extend into...").
- **읽기 지점**: 없음. 파일 전체를 열고 사용자가 직접 편집.
- **큐**: `mir-query-function`으로 교체 가능 (기본 `mir-get-topics-up-to-today-by-priority` — `days_delta > 0 AND archived = 0 ORDER BY priority ASC`). `mir-randomize-topics-ratio`(0.0~1.0)로 큐 일부를 고정 시드로 셔플 — "상위 소수만 매일 반복 노출"되는 문제 완화용.
- **UI**: `mir-queue-list-mode` / `mir-topics-list-mode` (tabulated-list, 컬럼: ID/Title/Priority/A-Factor/Interval/Due/Added/Last Read/Reviews/Archived). header-line에 priority 표시. `mir-show-topic-hook`으로 표시 방식 커스터마이즈(예: HTML → eww).
- **철학**: `mir-default-topic-interval` 기본 1 — 임포트 당일에는 보여주지 않음. 이유는 README "Philosophy" 절에 명시(같은 날 이미 읽은 자료에서 새 정보가 적고, 하루 두면 이해가 개선됨).
- **Anki 연결**: 없음. 독립 시스템.

### 2. org-inc (bohonghuang) — Org + org-srs 기반

출처: https://github.com/bohonghuang/org-inc, 소스: `org-inc-algorithm.el`, `-priority.el`, `-topic.el`, `-item.el`, `-review.el`

- **데이터 모델**: org-srs의 로그 테이블(heading 하위 org 테이블)에 `timestamp / a-factor / action / priority-scale` 등을 행으로 append. `action`은 `:create :extract :review :postpone :dismiss`(+ `:transform`) 타입. 별도 DB 없음. 우선순위는 heading의 `[#N]` 쿠키로 저장.
- **A-Factor 공식** (`org-inc-algorithm.el`):
  - 범위 클램프 `(min (max x 1.2) 6.9)` — mir와 동일한 1.2~6.9
  - 리뷰 후: `a' = -0.20 + 1.18a`
  - extract 시 부모: `a_parent = 0.05 + 0.95a` (거의 유지, 살짝 축소)
  - extract 시 자식: 시그모이드형 `a_child = d + (a-d)/(1+(x/c)^b)` (SuperMemo 곡선 근사)
  - topic 최초 interval: `round(0.77 + 2.9 * a_factor)`
  - `optimal_interval = ceil(last_optimal_interval * a_factor)`
  - `priority-scale = -0.0107 + 1.056x - 0.115x²` (x = interval 성장비) → 리뷰 후 우선순위를 이 배율로 조정
  - 자식 topic 우선순위: `priority * 2/3` (부모보다 항상 상위)
- **우선순위 모델**: 절대값이 아니라 **상대 백분위**. `org-inc-priority-between`은 두 우선순위의 IEEE754 비트 표현 중간값을 취해 "사이에 끼워넣기"를 구현(무한 분할 가능). `org-inc-priority-set`은 0.0~1.0 실수를 받아 현재 컬렉션에서 해당 백분위 자리에 삽입. `org-inc-priority-balance`가 전체를 균등 재배분(mir의 rescale과 같은 목적).
- **Extract 파이프라인**: `org-inc-extract`는 원문에 `@@inc:[[id:...][본문]]@@inc:]]@@` 인라인 마커를 남기고 자식 heading을 생성 → 원문에서 추출 위치가 영구히 보임. `C-u`면 마커와 subtree를 함께 삭제, 마커 위에서 호출하면 대상 heading으로 점프. 추출 대상은 "New" 또는 기존 형제 topic 중 선택(completing-read).
- **topic → item 전환**: `org-inc-transform`이 **같은 heading을 제자리에서** topic에서 cloze 등 ratable item으로 변환(due timestamp 승계, 로그에 `:transform` 기록). 리뷰 중 cloze 마커가 있으면 "Transform this topic to cloze deletions?"를 자동으로 물음 (`org-inc-topic.el`, `org-srs-item-review` 메서드).
- **세션 전략(핵심)**: `org-inc-continue`가 `org-srs-review-strategy`를 다음으로 설정:
  ```
  (or (rotate (4 . (sort (or (difference due topic) (difference reviewing topic)
                             (ahead ...) ) priority))
              (1 . (sort (ahead old-topic) priority)))
      (sort (ahead topic) priority))
  ```
  즉 **일반 item 4 : 오래된 topic 1 비율로 인터리브**하며, `rotate` 구현은 각 그룹의 오늘 리뷰 수를 `repeat`으로 나눠 가장 뒤처진 그룹을 다음에 내보냅니다 (`org-inc-review.el`). `ahead`는 due가 아직 안 된 항목을 앞당겨 처리하는 전략.
- **Dismiss**: 삭제·suspend가 아니라 due를 `"2999-12-31T23:59:59Z"`(`org-inc-dismiss-timestamp`)로 밀고 priority 쿠키 제거.
- **읽기 지점**: 전용 read-point 없음. 대신 리뷰 시 `org-narrow-to-subtree`로 범위를 좁힘.
- **Anki 연결**: 없음 (org-srs가 자체 SRS).

### 3. tvhong/incremental-reading (Anki 애드온, v4)

출처: https://github.com/tvhong/incremental-reading (jdlorimer/luoliyan 계보 포크)

- **데이터 모델**: Anki 노트 자체(IR 노트 타입 + Title/Text 필드). 별도 스케줄러 없이 Anki 카드 큐에 얹음.
- **스케줄링**: "Soon / Later" 두 선택지로 IR 카드를 큐 안에서 앞/뒤로 이동. 추출물의 초기 스케줄을 옵션에서 설정. 정교한 우선순위 개념은 없음(조직자에서 수동 재배열).
- **Extract 파이프라인**: 읽는 중 텍스트 선택 → `x`로 추출(새 카드), `h` 하이라이트, `z` 제거, `u` **다중 레벨 undo**. Quick Keys로 임의 노트 타입/덱에 대한 단축 생성 키를 사용자가 정의 → 선택 영역이 바로 일반 Anki 카드가 됨.
- **읽기 지점**: 카드별 스크롤 위치 + 줌 배율 유지.
- **Import**: 웹페이지 단건(`Alt+3`), **RSS/Atom 피드**(`Alt+4`), **Pocket**(`Alt+5`).
- **UI**: 내장 organiser로 카드 재정렬, 카드 최대 폭 제한, 읽는 중 리치 텍스트 서식(`Ctrl+B/I/U/S`).

### 4. aleksejrs/anki-2.0-vsa-and-ire (아카이브됨, 2020-06-16 read-only)

출처: https://github.com/aleksejrs/anki-2.0-vsa-and-ire

- Anki 2.0용 "Incremental Reading Extension" + "View Size Adjust"에 대한 개인 패치. 현재 위 3번 계보로 대체됐다고 README가 직접 안내.
- 흡수 가치 있는 관찰은 두 가지뿐입니다.
  1. IRead2 카드에서 "Show answer"를 누르지 말고 `1`/`2`만 눌러 **통계를 오염시키지 않고 큐 위치만 바꾸는** 운용법.
  2. IR 덱을 일반 SR 덱과 같은 루트 서브트리에 배치하면 신규 카드 한도에 따라 **리뷰 사이사이에 IR 카드가 자연스럽게 끼어드는** 인터리브 효과.
- 나머지는 Anki 2.0 특유의 `.dat` 파일/Qt4 이슈로 현재와 무관.

### 5. Incremento (AnkiWeb 1013949798)

출처: https://ankiweb.net/shared/info/1013949798 (1.70MB, 2026-09-12 갱신)

AnkiWeb 페이지가 SvelteKit SPA라 일반 fetch가 비고, tavily advanced 추출로만 본문을 확보했습니다. **소스 비공개이며 아래는 저자 설명문 기준입니다(알고리즘 미검증).**

- Incremental learning session: "topic 자료와 일반 카드를 원하는 비율로 조합"해 세션 구성 — org-inc의 rotate와 같은 방향
- PDF·EPUB를 Anki 안에서 읽고 진행률 추적·하이라이트·추출
- **비디오 지원**: YouTube / Vimeo / 로컬 영상, 재생 위치 저장
- 웹페이지 저장 + writing 카드
- "Priorities and scheduling — importance, randomness, and review state로 세션 형태를 조정" — 무작위성이 명시적 1급 개념
- knowledge-tree 워크플로

### 6. Parallel reading (병렬/평행 읽기)

출처 A: https://wikidocs.net/306363 (『기적의 독서법』 4단계 "검증하며 읽기" 중 평행 읽기)

- 정의: 둘 이상의 책·자료를 **동시에** 읽으며 비교·대조
- 목적: 정보 흡수가 아니라 **관점 대조를 통한 비판적 사고**. 한 책의 개념이 다른 책 내용과 어떻게 연결되는지 분석
- 같은 단계에 "교차 읽기"(한 '점' — 예: 용어의 정의 — 을 좁혀 여러 책에서 교차 검증)가 별도 기법으로 배치됨
- 책 선택 기준이 방법의 일부: "비슷하지만 조금 다른 책", "같은 분야인데 의견이 전혀 다른 책"

출처 B: https://theinvisiblementor.com/parallel-reading-and-tips-for-reading-more-books/ (Avil Beckford, Cloudflare 차단 → tavily advanced로 획득)

- Chris Brady 『Turn the Page』 인용: **"매번 읽을 때 고를 책이 5~6권 있는 사람이 한 권뿐인 사람보다 훨씬 많이 읽는다."**
- 핵심 인용: **"초점은 읽고 있는 책이 아니라, 읽으면서 답하려는 질문과 과제에 있다. 이 접근에서는 여러 권이 한 권보다 훨씬 낫다."**
- 저자의 실행 구조: (1) 읽는 **목적** 선언 → (2) **Outcome Statement** 3개 → (3) **질문 목록** 8개 → (4) 후보 12권 중 7권 선정 → (5) 짧은 책부터 시작해 저널로 경과 기록
- 난이도 조절 용도도 명시: 어려운 책을 몇 달 방치하는 대신 가벼운 책을 병행해 독서 자체를 끊지 않음
- 저자 본인의 리스크 고백: 여러 권을 오가면 **아무것도 끝내지 못하는** 실패 모드가 있어 구조(목적·질문·순서)를 얹어야 함

---

## 갭 분석 표

가치/난이도는 emacs-anki의 현 아키텍처(Anki가 스케줄링 SSOT, org가 콘텐츠, 터미널 우선) 기준입니다.

### A. 스케줄링 알고리즘

| 기능 | 출처 | 현재 상태 | 흡수 가치 | 난이도 | 근거 |
|---|---|---|---|---|---|
| Priority 0-100, 낮을수록 중요 | mir, org-inc, SuperMemo | **있음** | — | — | `emacs-anki-ir-state.el:20`, `emacs-anki-ir.el:1185` |
| A-Factor로 interval 성장 | mir, org-inc | **부분** — 필드·읽기만 있고 항상 2.0 고정 | **높음** | 낮음 | `emacs-anki-ir.el:156-161`(읽기), `:566`(사용), 쓰기 경로 부재 |
| A-Factor를 priority에 연동 | mir `1.2 + p/17.543859` | **없음** | **높음** | 낮음 | mir.el `mir--do-topic-review-db`; 중요한 자료를 더 자주 보게 하는 유일한 자동 기전 |
| A-Factor 리뷰마다 성장 | org-inc `-0.20 + 1.18a` | **없음** | 높음 | 낮음 | `org-inc-a-factor-review` |
| A-Factor 1.2~6.9 클램프 | mir, org-inc 공통 | **없음** | 중간 | 낮음 | `org-inc-a-factor`; 폭주/정체 방지 |
| A-Factor 수동 설정 명령 | mir `mir-set-a-factor` | **없음** | 중간 | 낮음 | 자동 공식이 틀렸을 때의 탈출구 |
| Again 시 interval 축소 | 일반 SRS 관례 | **없음** — due만 1일로, `IRInterval` 유지 | 중간 | 낮음 | `emacs-anki-ir.el:584-608` |
| Priority 전역 정규화/재배분 | mir `rescale`, org-inc `priority-balance` | **없음** | 중간 | 중간 | 현재 `+`/`-` 10단위 절대 조정만(`:1151`); 컬렉션이 커지면 50 근처에 뭉침 |
| 백분위 기반 상대 우선순위 삽입 | org-inc `priority-between/set` | **없음** | 중간 | 중간 | IEEE754 중간값 삽입은 과하지만 "현재 큐 상위 20%에 넣기"는 유용 |
| 추출 시 부모 우선순위 강등 | mir `--extract-lower-parent-priority` | **없음** — 자식만 -5 부스트 | **높음** | 낮음 | `emacs-anki-ir-state.el:24`; 추출을 끝낸 원문이 계속 큐 앞을 차지하는 문제 |
| 부모/자식 A-Factor 분화 | org-inc `a-factor-parent/child` | **없음** | 중간 | 중간 | 자식은 더 촘촘히, 부모는 느슨히 |
| 리뷰 이력 로그 | mir `topic_reviews`, org-inc org-srs 로그 | **없음** — `IRReviewCount` 카운터만 | 중간 | 중간 | `emacs-anki-ir.el:163-168`; Anki revlog에 IR Meta 리뷰가 남지 않음(due 직접 설정이라) |
| 큐 무작위화 비율 | mir `randomize-topics-ratio`, Incremento | **없음** | 중간 | 낮음 | 고정 priority 정렬(`:201`)이라 상위 소수만 반복 노출 |
| 큐 질의 함수 교체 | mir `mir-query-function` | **부분** — 타입 필터 + max-items만 | 중간 | 낮음 | `emacs-anki-ir.el:246-288` |
| Due 이전 항목 앞당기기(ahead) | org-inc `ahead` 전략 | **없음** | 중간 | 낮음 | 브리지가 `is:due` 고정 (`scripts/emacs_anki_bridge.py:1968`); 오늘 할 게 없으면 세션이 그냥 끝남 |
| 임포트 당일 노출 금지 | mir `default-topic-interval` 1 | **있음(동등)** | — | — | `initial-interval 1.0` (`-state.el:30`) |
| Dismiss = 먼 미래 timestamp | org-inc `2999-12-31` | **있음(다른 구현)** — suspend + 상태 필드 | 낮음 | — | `emacs-anki-ir.el:631`; Anki에서는 suspend가 더 자연스러움 |

### B. Extract → Cloze → Card 파이프라인

| 기능 | 출처 | 현재 상태 | 흡수 가치 | 난이도 | 근거 |
|---|---|---|---|---|---|
| 영역 선택 → 자식 extract | mir, org-inc, tvhong | **있음** | — | — | `emacs-anki-ir.el:683` |
| 중첩 extract(extract of extract) | org-inc, mir(denote-sequence) | **있음** | — | — | org heading 계층 (`:713-718`) |
| Ref 정보 자식 상속 | 자체 v1 스펙 | **있음** | — | — | `emacs-anki-ir.el:733-735` |
| 원문에 추출 위치 인라인 마커 | org-inc `@@inc:[[id][...]]@@` | **부분** — overlay + 앵커 직렬화(취약) | 중간 | 중간 | `-backend-org.el:122-158`; 앵커 못 찾으면 경고만 내고 소실 |
| 추출 마커에서 자식으로 점프 | org-inc `org-inc-extract` (non-region) | **부분** — `C-c i t` 트리 버퍼 경유 | 낮음 | 낮음 | `emacs-anki-ir.el:966` |
| 기존 형제 topic으로 추출 대상 선택 | org-inc (completing-read "New"/기존) | **없음** — 항상 현재 heading의 자식 | 중간 | 중간 | 병렬 읽기에서 "같은 주제 노트로 모으기"에 직결 |
| topic → item 제자리 변환 | org-inc `org-inc-transform` | **없음** — cloze는 항상 새 자식 | 중간 | 중간 | 추출문이 그대로 카드가 되어야 할 때 중복 heading 생성 |
| cloze 마커 감지 시 변환 제안 | org-inc (리뷰 훅) | **없음** | 중간 | 낮음 | 파이프라인 전진을 리마인드하는 저렴한 넛지 |
| Quick Keys(사용자 정의 카드 생성) | tvhong v4 | **없음** — cloze/QA 2종 하드코딩 | 중간 | 낮음 | `emacs-anki-ir.el:824`, `:866`; emacs-anki가 mchoice/IO/OVCloze를 이미 보유하므로 연결 이득 큼 |
| 다중 c1/c2 cloze | — | **없음** — 키워드 1개 → `{{c1::}}` 단일 치환 | 중간 | 낮음 | `emacs-anki-ir.el:838-842`; `emacs-anki-ovcloze.el`/`-cloze-overlapper.el`이 이미 존재 |
| 텍스트 제거 + 다중 undo | tvhong v3 (`z`,`u`) | **부분** — ignore는 취소선 표시만 | 중간 | 낮음 | `emacs-anki-ir.el:914`; org에선 undo가 기본 제공이라 z만 있으면 됨 |
| 읽는 중 리치 텍스트 서식 | tvhong v4 | **해당 없음** | 낮음 | — | org 마크업이 담당 |

### C. 세션·큐 운영

| 기능 | 출처 | 현재 상태 | 흡수 가치 | 난이도 | 근거 |
|---|---|---|---|---|---|
| Topic ↔ 일반 카드 인터리브 | org-inc `rotate 4:1`, Incremento "balance", aleksejrs(덱 배치) | **없음** — content 카드를 전부 skip | **높음** | 중간 | `emacs-anki-ir.el:301-311`; 만든 cloze를 IR 세션이 절대 보여주지 않아 파이프라인 마지막 고리가 끊김 |
| Later today 지연 | SuperMemo | **있음** | — | — | `emacs-anki-ir.el:610` |
| 세션 항목 수 제한 | — | **있음** | — | — | `emacs-anki-ir.el:54` |
| 세션 통계 | — | **있음** | — | — | `emacs-anki-ir.el:430-477` |
| 큐 tabulated-list 뷰(A-Factor/Interval/Due 컬럼) | mir `mir-show-queue` | **부분** — 대시보드 ewoc + 통계 | 낮음 | 낮음 | `-dashboard.el:262`, `:368` |
| 전체 topic 목록 뷰 | mir `mir-show-all-topics` | **있음** | — | — | Contents 뷰 (`-dashboard.el:439`) |
| 표시 훅 | mir `mir-show-topic-hook` | **없음** | 낮음 | 낮음 | 확장점 부재 |
| 최근 추가 항목 ring 점프 | mir `navigate-to-last-added` | **없음** | 낮음 | 낮음 | 사이드바가 부분 대체 |
| Split(구분점에서 문서 분할) | SuperMemo | **미배선** — 스텁 | **높음** | 낮음 | `emacs-anki-ir.el:926` 스텁 vs `split-points` 4개 백엔드 전부 구현 |

### D. 소스·읽기 지점

| 기능 | 출처 | 현재 상태 | 흡수 가치 | 난이도 | 근거 |
|---|---|---|---|---|---|
| 읽기 지점 저장/복원 | Incremento | **있음** (4 백엔드) | — | — | `emacs-anki-ir.el:931`, 각 백엔드 `set/get-read-point` |
| PDF 페이지 내 세로 위치 | Incremento | **부분** — y-ratio가 항상 `0.0` | 중간 | 낮음 | `-backend-pdf.el:38-42`: `(format "%d|0.0" ...)` |
| EPUB/EWW 하이라이트 영속화 | tvhong, Incremento | **없음** — 세션 한정 overlay | 중간 | 중간 | `-backend-epub.el:66-78`, `-backend-eww.el:66-78` (org만 직렬화) |
| PDF 주석을 파일에 저장 | 자체 v2 스펙 | **있음** | — | — | `-backend-pdf.el:52-60` (pdf-tools 주석) |
| 웹페이지 임포트 | mir, tvhong | **있음** — `shr` 렌더 | — | — | `emacs-anki-ir.el:1408` |
| 웹페이지 완전 보존(single-file) | mir `mir-save-webpage-as 'singlefile` | **없음** | 낮음 | 낮음 | 터미널 우선 철학상 텍스트 추출로 충분 |
| RSS/Atom 피드 임포트 | tvhong v4 | **없음** | 중간 | 중간 | 큐를 마르지 않게 하는 공급원. Emacs `elfeed` 연동이 자연스러움 |
| Pocket 임포트 | tvhong v4 | **없음** | 낮음 | 중간 | 외부 서비스 의존, 대체재(elfeed/org-capture) 존재 |
| 비디오(YouTube/Vimeo/로컬) + 재생 위치 | Incremento | **없음** | 중간 | **높음** | 백엔드 인터페이스에는 맞지만 터미널 우선 UX와 충돌 |
| 소스 무결성 해시 | 자체 | **있음** | — | — | `emacs-anki-ir.el:1192`, `:1379` |

### E. 병렬 읽기(별도 절에서 상술)

| 기능 | 출처 | 현재 상태 | 흡수 가치 | 난이도 | 근거 |
|---|---|---|---|---|---|
| 여러 자료를 한 세션에서 순회 | wikidocs, invisible mentor | **부분** — 큐에 여러 article이 섞이지만 순서는 priority 단독 | **높음** | 중간 | `emacs-anki-ir.el:201-215`; 한 article의 extract들이 priority 인접값이라 연속 배치되기 쉬움 |
| 읽기 프로젝트(목적·질문 목록) | invisible mentor | **없음** | 중간 | 중간 | 질문이 세션의 축이 되는 구조 |
| 자료별 일일 쿼터/라운드로빈 | invisible mentor("5~6권 중 고르기") | **없음** | **높음** | 중간 | 한 자료 독점 방지 |
| 교차 읽기(같은 개념을 여러 소스에서 대조) | wikidocs | **없음** | 중간 | **높음** | 같은 태그/개념의 extract를 나란히 제시하는 뷰가 필요 |
| 상반된 자료 짝짓기 | wikidocs("의견이 전혀 다른 책") | **없음** | 낮음 | 높음 | 자동 판정이 어려움. 수동 페어링이면 중간 |

### F. 프로젝트 위생 (외부 무관, 조사 중 발견)

| 항목 | 현재 상태 | 흡수 가치 | 난이도 | 근거 |
|---|---|---|---|---|
| README에 IR 문서 | **없음** | **높음** | 낮음 | `README.md` 203줄에 IR 서술 0건 |
| `emacs-anki-ir-migrate.el` | **없음** (v2 스펙에 명시) | 중간 | 중간 | v2 스펙 모듈 목록 vs `lisp/` 실제 |
| 채점 알고리즘 단위 테스트 | **없음** | **높음** | 낮음 | `test/emacs-anki-ir-test.el`에 good/again interval 검증 없음 |
| PDF/EPUB 백엔드 동작 테스트 | **로드 여부만** | 중간 | 중간 | `test/emacs-anki-ir-backend-test.el:81-92` |

### 흡수 가치 "낮음"으로 판정한 항목과 이유

| 항목 | 낮은 이유 |
|---|---|
| Denote 파일명/시퀀스 기반 계층 (mir) | org-id + org heading 계층이 이미 같은 역할을 하고, denote 도입은 순수 의존성 증가. 철학 불일치 |
| 별도 SQLite DB (mir) | Anki를 스케줄링 SSOT로 두는 v2 아키텍처와 정면 충돌. 이중 진실 원천이 생김 |
| Dismiss를 먼 미래 timestamp로 (org-inc) | Anki의 suspend가 같은 효과를 더 자연스럽게 제공. 이미 구현됨 |
| 읽는 중 리치 텍스트 서식 (tvhong) | Anki HTML 편집기 전용 문제. org 마크업이 대체 |
| 카드 최대 폭 제한 (tvhong) | Anki 웹뷰 전용 문제. Emacs는 `visual-fill-column` 등 기존 수단 존재 |
| Pocket 임포트 (tvhong) | 외부 SaaS 의존. elfeed/org-capture로 대체 가능하고 인증 관리 부담 |
| single-file 웹 보존 (mir) | 터미널 우선 UX에서 CSS/이미지 보존의 실익이 낮고 외부 CLI 의존 |
| aleksejrs 리포 대부분 | 2020-06-16 아카이브, Anki 2.0/Qt4 전용. 저자 스스로 후속 버전을 안내 |
| `mir-show-topic-hook` | 확장점 자체는 좋으나 Emacs에서는 `emacs-anki-ir-reading-mode-hook`이 minor mode 정의로 이미 자동 생성됨(`emacs-anki-ir.el:534`) |
| 최근 추가 ring (mir) | 세션 사이드바(`-dashboard.el:824`)와 대시보드가 같은 필요를 더 잘 충족 |
| 비디오 지원 (Incremento) | 백엔드 인터페이스에는 맞지만 "Terminal-first UX가 기본"(`AGENTS.md`)과 충돌. GUI 전용 기능이 되어 유지비 대비 효용이 낮음 |

---

## Parallel Reading 통합 제안

### 현재 구조가 병렬 읽기를 방해하는 지점

1. **정렬이 priority 단독** (`emacs-anki-ir.el:201-215`): 한 article의 extract는 `parent - 5`로 생성되므로(`-state.el:24`) 부모와 자식이 priority 근처값을 갖고, 정렬 결과에서 **같은 자료의 항목이 뭉쳐 나옵니다.** 여러 책을 섞어 읽는 게 아니라 한 책을 몰아 읽는 형태가 됩니다.
2. **자료 단위 개념이 없음**: 큐는 카드의 평평한 리스트이고, "이 세션에서 A책 3개·B책 3개" 같은 배분을 표현할 자리가 없습니다.
3. **읽기 목적/질문을 담을 필드가 없음**: `IR Meta`의 17개 필드 어디에도 "왜 읽는가"가 없습니다. invisible mentor의 핵심 주장("초점은 책이 아니라 질문")을 표현할 수 없습니다.
4. **미완결 리스크가 보이지 않음**: Avil Beckford가 고백한 실패 모드(여러 권을 오가다 아무것도 못 끝냄)를 감지할 지표가 없습니다. 대시보드 통계(`-dashboard.el:368-406`)는 전체 집계만 보여줍니다.

### 제안 1 — `IRProject` 필드 추가 (최소 침습)

`IR Meta` 노트 타입에 필드 2개를 추가합니다 (`emacs-anki-ir.el:72-75` 필드 목록).

- `IRProject` — 프로젝트 slug (예: `leadership-2026`). 빈 값이면 무소속
- `IRQuestions` — 개행 구분 질문 목록 (article 레벨에만 기록, extract는 상속)

`note_type_ensure`가 이미 스펙 기반 프로비저닝이므로 (`emacs-anki-ir.el:94-103`) 필드 추가는 기존 노트를 깨지 않습니다. 다만 **관측 가능한 동작 변경이므로 Allium 계약 + TDD가 선행돼야 합니다.**

대안으로 Anki 태그(`ir::project::leadership-2026`)를 쓸 수도 있습니다. 브리지가 `tags`를 이미 반환하므로(`scripts/emacs_anki_bridge.py:1985`) 스키마 변경 없이 가능하고, 되돌리기도 쉽습니다. **먼저 태그 방식으로 시작하는 것을 권장합니다.**

### 제안 2 — 라운드로빈 인터리브 정렬

`emacs-anki-ir--sort-queue` (`emacs-anki-ir.el:201`) 뒤에 재배열 단계를 하나 넣습니다. 정렬 자체는 건드리지 않아 기존 테스트(`test/emacs-anki-ir-test.el:66`)가 유지됩니다.

```
1. 기존대로 priority 정렬
2. 루트 article(= ParentOrgID 없는 조상)별로 버킷 분리
3. 버킷을 "각 버킷의 최상위 항목 priority" 순으로 나열
4. 라운드로빈으로 뽑되, 각 버킷에서 연속 N개(emacs-anki-ir-parallel-chunk, 기본 1)까지 허용
5. 버킷이 마르면 제외하고 계속
```

org-inc의 `rotate`가 "각 그룹의 오늘 처리 수를 repeat로 나눠 가장 뒤처진 그룹을 선택"하는 것과 같은 원리이되, 여기서는 그룹 = 자료입니다. 새 defcustom 2개:

- `emacs-anki-ir-parallel-chunk` (기본 1) — 한 자료에서 연속으로 볼 항목 수
- `emacs-anki-ir-parallel-max-sources` (기본 nil=무제한) — 한 세션에 등장할 자료 수 상한. invisible mentor의 "5~6권" 조언을 그대로 옮기면 5~7

`emacs-anki-ir-session-max-items`(`:54`)와 조합하면 "오늘 5개 자료에서 15개 항목"이 표현됩니다.

### 제안 3 — 자료별 일일 쿼터

`emacs-anki-ir-parallel-source-quota` (기본 nil). 값이 있으면 한 자료에서 하루에 처리할 항목 수를 제한하고 초과분은 큐에서 제외합니다. 한 자료가 세션을 독점하는 것을 막습니다. 세션 로컬 카운터로 충분하므로 Anki 스키마 변경이 필요 없습니다.

### 제안 4 — 대시보드 "Projects" 뷰 (키 `5`)

`-dashboard.el:439-457`의 뷰 전환 패턴을 그대로 따라 다섯 번째 뷰를 추가합니다.

```
── IR Dashboard: Projects ──

▼ ◆ leadership-2026            5 sources · 23 items · due 7
    Q: 오늘 리더가 된다는 건 무엇인가?
    Q: 변화의 시기에 어떻게 이끄는가?
    ● The Score Takes Care of Itself   P:30  ↻8.0d  due:2  ▓▓▓▓▓░░░ 62%
    ● Self-Leadership                  P:35  ↻4.0d  due:3  ▓▓░░░░░░ 25%
    ● The Leadership Gap               P:40  ↻2.0d  due:2  ▓░░░░░░░ 12%

▼ ◆ (no project)               3 sources · 8 items · due 1
```

- 진행률은 **자료당 `IRStatus=done` 자식 비율**로 계산합니다. 이미 트리(`-dashboard.el:112`)와 status(`:77`)가 있으므로 새 RPC 없이 산출됩니다.
- 이 진행률 막대가 곧 "미완결 리스크" 지표입니다. 모든 자료가 10~20%에 정체돼 있으면 병렬 폭이 과한 것입니다.
- `L` 키를 프로젝트 노드에 누르면 해당 프로젝트로 필터된 세션을 시작합니다 (`-dashboard.el:568`의 `--start-session` 확장).

### 제안 5 — 교차 읽기(cross-source) 뷰

wikidocs의 "교차 읽기"에 대응합니다. 같은 태그를 가진 extract를 **소스별로 나란히** 보여주는 버퍼입니다.

```
M-x emacs-anki-ir-cross-read RET 동기부여 RET

── Cross-read: #동기부여 (3 sources) ──

[The Score Takes Care of Itself]
  "기준은 결과가 아니라 행동에 둔다"

[Self-Leadership]
  "외적 보상은 내적 동기를 밀어낸다"

[Love Leadership]
  "두려움 기반 리더십은 단기에만 작동한다"

[C-c i e] 이 화면에서 비교 extract 생성 → 새 topic
```

여기서 만든 extract는 어느 한 소스의 자식이 아니라 **프로젝트 레벨의 새 topic**이 되어야 합니다. 이것이 제안 1의 `IRProject`(또는 프로젝트 태그)가 필요한 진짜 이유이고, org-inc가 추출 대상을 "New 또는 기존 형제 topic"으로 고르게 한 것과 같은 필요입니다.

구현상으로는 `browser_search`로 `"deck:IR" tag:동기부여`를 질의하고 `RefTitle`/루트 article로 그룹핑하면 되므로 새 브리지 API가 필요 없습니다.

### 단계별 적용 순서

| 단계 | 내용 | 새 스키마 | 위험 |
|---|---|---|---|
| P1 | 라운드로빈 정렬 + `parallel-chunk` | 없음 | 낮음 (정렬 뒤 재배열, 순수 함수) |
| P2 | 자료별 일일 쿼터 | 없음 | 낮음 (세션 로컬) |
| P3 | 프로젝트 태그(`ir::project::<slug>`) + Projects 뷰 | 없음 (Anki 태그) | 낮음 |
| P4 | 교차 읽기 뷰 + 프로젝트 레벨 extract | 없음 | 중간 (extract 부모 결정 로직 변경) |
| P5 | `IRProject`/`IRQuestions` 정식 필드 승격 | **있음** | 중간 (노트 타입 변경 + 마이그레이션) |

P1~P4까지는 Anki 스키마를 건드리지 않으므로 되돌리기가 쉽습니다. P5는 태그 방식이 실사용에서 한계를 보인 뒤에만 착수할 것을 권합니다.

---

## 권장 흡수 순서

### 1. A-Factor를 실제로 작동시키기 (가치 높음 / 난이도 낮음)

`IRAFactor` 필드는 존재하고 읽히지만 (`emacs-anki-ir.el:156-161`) 어디서도 기록되지 않아 모든 항목의 interval이 정확히 2배씩만 자랍니다. 우선순위가 30이든 80이든 성장률이 같으므로 **우선순위가 "오늘 순서"에만 영향을 주고 "빈도"에는 전혀 영향을 주지 않습니다.** 이것이 현재 스케줄러의 가장 큰 구멍입니다.

mir와 org-inc가 독립적으로 같은 범위(1.2~6.9)에 도달했다는 점이 근거의 강도를 높입니다.

- `emacs-anki-ir-good` (`:552`)에서 `IRAFactor`를 갱신
- 공식은 mir 방식(`1.2 + priority/17.543859`, priority 연동)을 기본, org-inc 방식(`-0.20 + 1.18a`, 단조 성장)을 옵션으로
- `(min (max x 1.2) 6.9)` 클램프 필수
- `emacs-anki-ir-set-a-factor` 수동 명령 추가
- **먼저 실패하는 테스트**: priority 20인 카드와 80인 카드가 같은 횟수 Good 후 서로 다른 interval을 갖는지

부수적으로 `-again`의 interval 축소도 같은 슬라이스에서 처리하는 것이 자연스럽습니다 (`:584`).

### 2. Topic ↔ Item 인터리브 (가치 높음 / 난이도 중간)

현재 `--advance`는 content 카드를 만나면 메시지만 남기고 건너뜁니다 (`emacs-anki-ir.el:303-311`). 그 결과 **IR 세션에서 만든 cloze/QA를 IR 세션이 영원히 보여주지 않습니다.** 사용자는 `M-x emacs-anki-study`를 따로 돌려야 하고, extract → cloze → card 파이프라인의 마지막 고리가 워크플로 밖에 있습니다.

org-inc는 이것을 명시적 전략(`rotate 4:1`)으로 풀었고, Incremento는 "원하는 비율로 조합"을 1급 기능으로 광고하며, aleksejrs조차 덱 배치로 우회하고 있었습니다. **세 레퍼런스가 모두 같은 문제를 인식했다는 것이 근거입니다.**

- `emacs-anki-ir-interleave-ratio` (기본 `'(4 . 1)` — item 4 : topic 1)
- 큐에서 이미 가져오는 content 카드(`--classify-card`, `:195`)를 skip 대신 `emacs-anki-study` 리뷰 경로로 위임
- 현행 동작(전부 skip)을 `nil` 설정으로 보존해 회귀 방지

### 3. 추출 후 부모 강등 + 우선순위 재배분 (가치 높음 / 난이도 낮음)

현재는 자식이 `parent - 5`를 받을 뿐(`-state.el:24`) 부모는 그대로입니다. 원문에서 계속 추출해도 원문의 큐 위치가 변하지 않아, **추출을 끝낸 긴 원문이 계속 큐 앞을 차지합니다.** mir는 이를 `+delta*4`(4자리 뒤로) 강등으로 해결합니다.

여기에 컬렉션 전역 정규화(mir `rescale` / org-inc `priority-balance`)를 `M-x emacs-anki-ir-balance-priorities` 수동 명령으로 얹으면, 절대 ±10 조정만으로 값이 50 근처에 뭉치는 현상도 해소됩니다. 전역 재배분은 되돌리기 어려우므로 자동 호출이 아니라 **명시적 명령 + 확인 프롬프트**여야 합니다.

### 4. `split` 배선 (가치 높음 / 난이도 낮음)

`emacs-anki-ir-split`은 `user-error` 스텁인데 (`emacs-anki-ir.el:926-928`) `split-points`는 org(자식 heading)·pdf(페이지)·epub(챕터)·eww(수평선) **네 백엔드 모두 이미 구현돼 있습니다.** 키맵에도 이미 `C-c i s`로 바인딩돼 있습니다(`:515`). 즉 데이터와 진입점이 다 있고 연결만 빠진 전형적인 missing wiring입니다.

긴 PDF/EPUB 한 권을 챕터 단위 자식 topic으로 쪼개는 것은 병렬 읽기의 실질적 전제조건이기도 합니다(한 권이 한 칸을 차지하면 라운드로빈이 무의미해지므로).

- `split-points`를 후보로 제시 → 선택한 구간을 자식 extract로 일괄 생성
- 부모는 `IRStatus=done` 제안

### 5. 병렬 읽기 P1~P3 (가치 높음 / 난이도 중간)

위 "Parallel Reading 통합 제안"의 P1(라운드로빈 정렬), P2(자료별 쿼터), P3(프로젝트 태그 + Projects 뷰). Anki 스키마를 건드리지 않고, 정렬 재배열은 순수 함수라 테스트가 쉽습니다.

**단, 4번(split)보다 뒤에 두는 이유**는 한 자료가 통째로 하나의 topic인 상태에서는 라운드로빈의 효과가 제한적이기 때문입니다. split으로 자료가 잘게 쪼개진 뒤라야 "여러 자료를 번갈아" 가 의미를 갖습니다.

### 순위에 넣지 않았지만 같이 처리할 것

- **README IR 섹션** — 1500줄 넘는 기능이 문서화 0건입니다. 위 1~5 중 어느 것을 하든 같은 커밋에 포함돼야 합니다.
- **채점 알고리즘 테스트** — 1번 작업의 RED 단계가 곧 이 테스트입니다.

---

## 불명 / 추가 조사 필요

1. **Incremento의 실제 알고리즘** — AnkiWeb 1013949798은 소스 비공개이고 페이지는 SvelteKit SPA라 일반 fetch가 빈 셸을 반환합니다(`curl`로 확인). tavily advanced 추출로 확보한 것은 저자 설명문뿐이며, 우선순위 공식·인터리브 비율·"randomness"의 구체적 구현은 확인하지 못했습니다. 저자가 안내하는 Discord/YouTube 채널이 유일한 추가 경로로 보입니다.
2. **SuperMemo A-Factor의 정본 공식** — mir(`1.2 + p/17.543859`)와 org-inc(시그모이드 `a_child`, 선형 `a_review`)는 서로 다르고, 둘 다 SuperMemo 문서를 인용하지 않고 경험적 상수를 씁니다. supermemo.guru의 SM-17/incremental learning 문서를 직접 확인하지 않았으므로, 흡수 시 **"SuperMemo 공식"이 아니라 "mir/org-inc가 쓰는 근사"로 표기해야 합니다.**
3. **org-srs 의존 구조** — org-inc는 `org-srs-algorithm`, `-item`, `-review-strategy`, `-embed`, `-table` 위에 얹혀 있습니다. `rotate` 전략의 실제 스케줄링 품질은 org-srs 내부 동작에 좌우되는데 org-srs 자체는 조사하지 않았습니다. 인터리브를 흡수할 때 org-inc의 전략 표현을 그대로 베끼기보다 개념(그룹별 처리량 비율 균형)만 가져와야 하는 이유입니다.
4. **theinvisiblementor 실험의 결말** — 해당 글은 저자가 "7권 동시 읽기를 시도해 보겠다"는 선언에서 끝나고, 후속 결과 글은 확인하지 않았습니다. 병렬 읽기의 실패율/성공 조건에 대한 1차 근거가 부족합니다.
5. **`ir_due_cards`의 `is:due` 고정** (`scripts/emacs_anki_bridge.py:1968`) — org-inc의 `ahead` 전략(due 이전 항목 앞당김)을 흡수하려면 브리지 API에 파라미터 추가가 필요한데, 이 변경이 `ir_all_cards`(같은 함수 재사용, `:2096-2098`)와 대시보드 캐시에 미치는 영향은 평가하지 않았습니다.
6. **PDF/EPUB 백엔드의 실제 동작** — 테스트는 `require` 성공 여부만 검증합니다 (`test/emacs-anki-ir-backend-test.el:81-92`). pdf-tools/nov.el이 설치된 환경에서 read-point 왕복·하이라이트 영속화가 실제로 동작하는지는 확인하지 않았습니다. 특히 `-backend-pdf.el:38-42`의 y-ratio 하드코딩(`"%d|0.0"`)은 긴 페이지에서 읽기 지점이 항상 페이지 상단으로 복원됨을 뜻하는데, 의도된 축약인지 미완성인지 판단할 근거가 없습니다.
7. **v1 → v2 마이그레이션 실태** — v2 스펙은 `emacs-anki-ir-migrate.el`과 `M-x emacs-anki-ir-migrate`를 명시하지만 둘 다 존재하지 않습니다. v1 데이터를 가진 사용자가 실제로 있는지, 있다면 어떻게 이행했는지 확인이 필요합니다(없다면 스펙에서 해당 절을 삭제하는 것이 정직합니다).
8. **`ANKI_IR_*` 잔존 프로퍼티** — v2 목표는 "zero ANKI_IR_*"이지만 `ANKI_IR_READ_POINT`, `ANKI_IR_HIGHLIGHTS`, `ANKI_IR_IGNORES`, `ANKI_IR_TYPE`이 남아 있습니다(위치는 본문 참조). 이것이 의도된 예외(org 백엔드의 로컬 상태)인지 미완 정리인지는 스펙과 코드 어디에도 명시돼 있지 않습니다.
