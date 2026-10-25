# Memory Palace / Learn Texts / Enhanced Cloze / MindMap / 컨트롤러 연동 조사

- 작성일: 2026-09-13
- 대상: `/home/gglee/emacs-anki` (터미널 우선 Emacs Anki 프론트엔드)
- 범위: 5개 기능의 실체 파악 + 터미널 우선 Emacs 환경에서의 실현 가능성 판정
- 원칙: 프로젝트 코드는 수정하지 않았습니다. 외부 소스는 모두 `wiki_fetch` / 추출 도구로 수집해 위키에 저장했습니다.

> **조사 중 확인된 전제 오류 2건** (상세는 각 절 및 마지막 절 참조)
> 1. `ankiweb.net/shared/info/907186589`은 "Learn Texts"가 아니라 **Yomisama (Japanese/Chinese)** 라는 Yomichan 계열 애드온입니다.
> 2. `ankiweb.net/shared/info/817937364`은 Memory Palace 계열이 아니라 **AnkiMaps: Mind Maps inside Anki** 입니다. 즉 과제에서 "MindMap 애드온을 검색으로 특정하라"고 한 항목이 이미 제시된 URL 안에 들어 있었습니다.

---

## 기존 자산 목록

### 텍스트 암기 / cloze 계열 (3종, 서로 다른 노트타입)

| 파일 | 줄 수 | 역할 | 노트타입 필드 |
|---|---|---|---|
| `lisp/emacs-anki-ovcloze.el` | 875 | 세그먼트 분할 + 슬라이딩 윈도우 렌더링 + 노트타입 스펙 | `emacs-anki-ovcloze-note-type-spec` (`lisp/emacs-anki-ovcloze.el:292`), 기본 이름 `Cloze (ovcloze)`. README 기준 `Title`, `Front`, `Original`, `Sequence`, `Q1..Qn`, `Full`, `Sources`, `Remarks`, `Settings`, `Extra` (`README.md:69`) |
| `lisp/emacs-anki-cloze-overlapper.el` | 217 | Cloze Overlapper 내보내기 + 노트타입 스펙 | `("Original" "Settings" "TextN" "Full" "Back Extra")` (`lisp/emacs-anki-cloze-overlapper.el:175` 부근 `emacs-anki-cloze-overlapper-note-type-spec`) |
| `lisp/emacs-anki-lpcg.el` | 120 | LPCG 내보내기 + 노트타입 스펙 | `("Line" "Context" "Title" "Author" "Sequence" "Prompt")` (`lisp/emacs-anki-lpcg.el:74` 부근 `emacs-anki-lpcg-note-type-spec`) |

세 스타일 모두 **동일한 세그먼트 분할 엔진**을 공유합니다. `emacs-anki--org-ovcloze-segments` (`lisp/emacs-anki-ovcloze.el:639`)를 overlapper(`lisp/emacs-anki-cloze-overlapper.el:210` 부근)와 lpcg(`lisp/emacs-anki-lpcg.el:108` 부근)가 모두 `declare-function`으로 끌어다 씁니다. 분할/옵션 키도 공통(`ANKI_OVERLAP_MODE` / `ANKI_OVERLAP_LINE_END` / `ANKI_OVERLAP_CONTEXT` / `ANKI_OVERLAP_TEMPLATE_STYLE`)입니다(`README.md:74`).

핵심 차이:

- **ovcloze**: `emacs-anki--org-ovcloze-window-range` (`lisp/emacs-anki-ovcloze.el:669`)로 `+1` 슬라이딩 윈도우(최대 20행)를 계산합니다. `[Beginning]` / `[End]` 마커가 원문 경계에서 나타납니다(`README.md:70` 이하).
- **overlapper**: `emacs-anki--org-overlap-settings-overlapper-config` (`lisp/emacs-anki-cloze-overlapper.el:195` 부근)에서 `leading|following|onlyContext|revealAll|inactiveHints|noHintBrackets` 6-필드 문자열을 만듭니다. 현재 `leading = context`, `following = 0` 고정입니다.
- **lpcg**: `emacs-anki--org-ovcloze-lpcg-fields` (`lisp/emacs-anki-lpcg.el:93`)가 줄마다 노트 하나를 만듭니다(`242e8c1` 이후). `Line`은 그 줄 하나, `Context`는 앞 N개 세그먼트, `Prompt`는 `"<context>\n[...]"` 형태입니다. `Sequence`는 1부터 센 위치를 세 자리로 0 채움한 값(`%03d`)입니다. 줄 단위 노트의 id는 `ANKI_LPCG_NOTE_IDS`에 한 줄씩 저장됩니다. (이 문서의 초기 기술은 `Line`을 전체 시 본문, `Sequence`를 `"001"` 고정으로 적었으나 현재 코드와 맞지 않아 정정했습니다.)

렌더링 스크립트의 출처도 명시되어 있습니다 — overlapper는 `michalrus/anki-simple-cloze-overlapper` (Apache-2.0) 기반입니다(`lisp/emacs-anki-cloze-overlapper.el:5-7`).

### 카드 렌더링 파이프라인 (판정에 결정적)

`lisp/emacs-anki.el`(7437줄)에는 **Anki 카드 템플릿의 JavaScript를 Emacs Lisp로 네이티브 재구현하는 확립된 패턴**이 이미 존재합니다. 이것이 이 문서의 여러 판정 근거입니다.

- 렌더 백엔드 선택: `shr`(터미널+GUI) / `xwidget`(GUI 전용) (`lisp/emacs-anki.el:160-172`)
- JS 템플릿 탐지: `emacs-anki--script-template-html-p` (`lisp/emacs-anki.el:2730`) — `<script>` 또는 알려진 helper `id`(`cloze-original`, `cloze-js-rendered`, `cloze-is-back`, `btn-reveal`, `typeans` 등)를 보고 판정
- helper 요소 제거 목록: `emacs-anki--script-template-hidden-element-ids` (`lisp/emacs-anki.el:649-651`), `emacs-anki--simple-cloze-overlapper-hidden-element-ids` (`lisp/emacs-anki.el:654` 부근)
- **네이티브 재구현 실체**: `emacs-anki--simple-overlapper-template-p` (`:2794`) → `emacs-anki--simple-overlapper-parse-config` (`:2814`) → `emacs-anki--simple-overlapper-collect-tokens` (`:2862`) → `emacs-anki--simple-overlapper-render-original` (`:2883`). 즉 overlapper 카드는 **JS를 실행하지 않고 Elisp가 직접 cloze 상태를 계산해 그립니다.**

### IR (Incremental Reading) 계열

| 파일 | 줄 수 | 비고 |
|---|---|---|
| `lisp/emacs-anki-ir.el` | 1560 | 큐 빌드, 카드 제시, 등급(`good`/`again`/`later-today`/`done`/`dismiss`/`postpone`/`reactivate`), `extract` / `cloze` / `qa` 생성 |
| `lisp/emacs-anki-ir-dashboard.el` | 925 | ewoc 기반 트리 뷰 |
| `lisp/emacs-anki-ir-backend{,-org,-eww,-epub,-pdf}.el` | 68/181/115/109/86 | 소스별 백엔드 |
| `lisp/emacs-anki-ir-state.el` | 60 | 세션 상태 |

IR Meta 노트타입 필드(`lisp/emacs-anki-ir.el:67-92`):

```
IRType Title OrgID SourcePath SourceHash ParentOrgID RefTitle RefAuthor RefSource
Content IRPriority IRInterval IRAFactor IRReviewCount IRStatus IRReadPoint IRCreated
```

여기서 `ParentOrgID`가 계층 구조의 유일한 축입니다.

### IR 대시보드의 트리 렌더링 (MindMap 판정에 필요)

- 아이템 구조체에 `expanded-p`(폴드 상태)와 `depth`(0=article, 1=extract, 2=cloze/qa)가 있습니다 (`lisp/emacs-anki-ir-dashboard.el:14-26`)
- 트리 조립은 3-pass: 인덱싱 → `ParentOrgID`로 부모 연결 → 루트에서 재귀적으로 depth 보정 (`lisp/emacs-anki-ir-dashboard.el:112-142`)
- 아이콘: 타입 `● ◐ ◻`, 폴드 `▼ ▶`, 상태 `✓ ✗` (`lisp/emacs-anki-ir-dashboard.el:237-258`)
- Pretty-printer는 `(make-string (* depth 2) ?\s)` 들여쓰기 + 제목 40자 절단 + `P:{priority} ↻{interval}d ★{reviews}` 메타 라인 (`lisp/emacs-anki-ir-dashboard.el:262-316`)
- 통계 박스는 `│ └ ─` 박스 드로잉 문자로 그립니다 (`lisp/emacs-anki-ir-dashboard.el:397-406`)
- ewoc 채우기: `emacs-anki-ir-dashboard--populate-ewoc` (`:319`), 필터 뷰 3종(`outstanding`/`pending`/`dismissed`, `:182-201`)

**즉 "계층 구조를 터미널에서 접었다 폈다 하며 탐색하는 UI"는 이미 완성되어 있습니다.** 다만 이것은 **단일 부모 트리**이지 임의 간선을 가진 **그래프**가 아닙니다.

### 기타

- `lisp/emacs-anki-mchoice.el` (840줄): 객관식. 노트타입 필드 `("Question" "Choices" "Answers" "Settings" "Sources" "Remarks" "Extra")` (`lisp/emacs-anki-mchoice.el:466`)
- `lisp/emacs-anki-image-occlusion.el` (1130줄), `lisp/emacs-anki-io-editor.el` (1301줄): 이미지 오클루전
- Python 브리지: `scripts/emacs_anki_bridge.py` (79KB, JSON-lines stdin/stdout 영속 프로세스)
- 파일별 역할 요약은 `README.md:140-142`에 이미 정리되어 있습니다

---

## Memory Palace

### 핵심 아이디어

기억의 궁전(method of loci)은 **이미 견고하게 저장된 공간 기억에 새 정보를 얹는** 기법입니다. 사람은 "내 집 현관 → 거실 → 부엌" 같은 익숙한 경로를 순서째로 이미 알고 있고, 이 경로는 노력 없이 인출됩니다. 여기에 학습 항목을 하나씩 배치하면, 인출할 때 **순서가 보장된 경로를 따라 걷는 것만으로 항목 목록 전체를 빠짐없이 되짚을 수 있습니다.** 플래시카드가 잘 못 하는 두 가지 — (a) 항목 간 순서·집합 완결성("빠뜨린 게 있나?"를 알 수 없음), (b) 고립된 사실들의 상호 연결 — 을 공간 구조가 대신 떠받칩니다. Cranky의 README도 정확히 이 지점을 문제로 지목합니다: "반복만으로는 충분하지 않다 … 단절된 카드들을 공간 표현으로 바꾼다"(<https://github.com/GitCrush/cranky>).

**이미지는 이 메커니즘의 필수 요소가 아닙니다.** 필수인 것은 (1) 순서가 있는 장소 목록(loci), (2) 각 장소와 항목의 1:1 결합, (3) 그 결합을 기괴하고 구체적으로 만든 *언어적* 매개(mnemonic). NihongoShark의 한자용 기억의 궁전 가이드는 이 점을 직접 보여줍니다 — 궁전은 **학습자의 머릿속에** 있고, Anki의 역할은 그 니모닉 텍스트와 장소 라벨을 저장·재확인하는 것뿐입니다(<https://www.nihongoshark.com/post/memory-palace-for-kanji>). 그림을 생성하는 순간 오히려 "남이 만든 이미지"가 되어 개인적 기괴함이라는 핵심 자산을 잃습니다.

### 조사한 구현체 3종

**1) Cranky** (<https://github.com/GitCrush/cranky>, Star 6, 21 커밋)
- Anki 애드온 + **원격 웹 대시보드** 구조. 덱/태그/학습통계(최다 lapse·repetition)로 카드를 골라 서버로 내보냅니다.
- 심볼릭 장면 이미지를 LLM으로 생성. **카드 앞/뒤/미디어 전체가 원격 서버 및 OpenAI·Replicate 등 제3자 API로 전송**됩니다. README가 이를 명시적으로 경고합니다.
- 주당 10회 생성 제한. 로그인 필요.
- 파일 구성: `bottle.py`(내장 웹서버), `auth.py`, `cards.py`, `ui.py`, `core.py`.

**2) Pictorial Mnemonic Generator** (<https://ankiweb.net/shared/info/1224275789>, 0.02MB, 2025-08-22 갱신)
- **이쪽이 이 프로젝트에 훨씬 중요한 참조입니다.** 로컬 Qt 다이얼로그(`Tools → Memory Palace Manager`)로 동작하고, 데이터는 애드온 폴더의 `Memory Palace Data`에 저장됩니다.
- 워크플로: 복습 중 어려운 카드를 `Ctrl+Alt+Q`(뇌 아이콘)로 **Quick Stack**에 넣음 → 궁전 만들기(`name` + `setting`) → Quick Stack에서 드래그&드롭으로 배정 → 항목마다 symbol/icon 입력 → 저장 시 **카드에 궁전 이름으로 태그가 붙음**.
- 복습 중 해당 카드가 나오면 매니저에서 그 궁전이 **하이라이트**되고, 궁전을 열면 해당 항목이 **볼드**로 표시됩니다.
- AI는 전부 **선택적**입니다. 저자 주석: "대부분의 기능은 API 키 없이 쓸 수 있도록 프롬프트를 복사해 주는 형태를 제공한다. 자동 심볼 생성만 예외."
- 즉 **이 애드온의 골격은 순수 텍스트 데이터 모델**이고, 이미지는 그 위에 얹힌 옵션입니다.

**3) AnkiWeb 817937364** — Memory Palace가 아니라 AnkiMaps입니다. MindMap 절에서 다룹니다.

### 필요한 데이터 모델

Pictorial Mnemonic Generator의 모델을 Anki 노트타입으로 정규화하면 다음과 같습니다. 이 프로젝트의 기존 관례(`emacs-anki-ir--meta-model-spec`, `lisp/emacs-anki-ir.el:67`)와 동일한 형태로 맞출 수 있습니다.

```
노트타입: "Memory Palace" (type: basic)
  PalaceID     ; org-id (IR의 OrgID와 동일 규약)
  PalaceName   ; "T-cell Lymphomas"
  Setting      ; "우리 집 1층" — 궁전의 물리적 배경
  LocusIndex   ; 정수. 경로상의 순서. **이것이 궁전의 핵심 축**
  LocusName    ; "현관 신발장"
  Concept      ; 학습 항목 (원 카드의 요약)
  Symbol       ; 언어적 니모닉. "신발장에 T자 모양 칼이 꽂혀 있다"
  LinkedCardID ; 원본 카드 참조 (역방향 연결)
  ImagePath    ; 선택. 비어 있어도 성립
  PalaceTag    ; 원본 카드에 붙일 태그 이름
```

주의: **`LocusIndex`가 있느냐 없느냐가 "기억의 궁전"과 "그냥 태그 묶음"을 가릅니다.** 순서 없는 집합은 loci가 아닙니다.

Org 측 표현은 기존 스타일 규약(`ANKI_STYLE`, `README.md:45`)에 `palace`를 추가하고, 궁전 = 상위 subtree, locus = 자식 heading, `LocusIndex` = 문서 순서로 두면 별도 구조를 만들 필요가 없습니다.

### 터미널 우선 Emacs에서의 실현 가능성: **축소 가능**

**성립하는 것** (터미널에서 손실 없음):
- 궁전 CRUD, locus 순서 편집 — org subtree 이동(`org-move-subtree-up/down`)이 그대로 `LocusIndex` 재정렬입니다. Qt 드래그&드롭보다 오히려 빠릅니다.
- Concept ↔ Symbol 결합, 그 텍스트 니모닉의 저장·복습
- 복습 중 "이 카드가 속한 궁전"을 헤더라인에 표시하고 해당 locus를 하이라이트 — Pictorial Mnemonic Generator의 하이라이트/볼드 기능과 **동등**합니다. 기존 스터디 헤더라인(`lisp/emacs-anki.el:673`)에 한 필드 추가로 끝납니다.
- **경로 순회(palace walk)** — 궁전 하나를 열어 locus 1→N을 순서대로 훑으며 각 항목을 인출하는 모드. 텍스트가 오히려 유리합니다.
- 원본 카드 ↔ 궁전 양방향 점프 — 이미 `o` 키로 카드→org 점프가 구현되어 있습니다(`README.md:47` 부근).
- 태그 부착 — 기존 `ANKI_TAGS` 처리에 편승.

**포기해야 하는 것** (솔직하게):
- **생성된 궁전 장면 이미지를 터미널에서 볼 수 없습니다.** `shr`은 터미널에서 이미지를 alt 텍스트로 대체합니다. GUI에서는 `shr` 인라인 이미지 또는 `xwidget`(`lisp/emacs-anki.el:160-172`)으로 볼 수 있으므로, 이미지는 **GUI 한정 부가 기능**으로 격하됩니다.
- **공간 배치의 시각적 "한눈에 보기"** — 궁전을 평면도처럼 조망하는 경험. 터미널에서는 순서 있는 리스트가 최선입니다.
- AI 심볼 자동 생성 — 이 프로젝트에 LLM 호출 경로가 없습니다. Pictorial Mnemonic Generator와 같은 타협(프롬프트를 클립보드에 넣어 주고 사용자가 외부 도구에 붙여넣기)이 현실적이며, 실제로 그 애드온도 그렇게 합니다.

**"이미지 없이 위치-항목 연결만으로 성립하는가?" → 예, 성립합니다.** 근거는 셋입니다. (a) 고전적 loci법은 인쇄술 이전부터 순수 심상만으로 운용됐고, 심상은 **학습자가 스스로 만들 때** 효과가 큽니다. (b) NihongoShark 가이드는 Anki에 이미지를 넣지 않고 니모닉 텍스트만으로 궁전을 운용하는 방법을 설명합니다. (c) Pictorial Mnemonic Generator 자체가 API 키 없는 사용을 1급 시나리오로 지원하며, 그 경우 남는 것은 정확히 `Concept + Symbol + Locus` 텍스트 트리플입니다.

다만 한 가지는 분명히 해 둬야 합니다 — **이미지를 포기하는 대가로 사용자에게 "심상을 직접 떠올리는 노동"이 넘어갑니다.** 이건 기능 손실이 아니라 책임 이전이고, 기억술 관점에서는 오히려 정석입니다. 그러나 "AI가 그림을 그려 준다"를 기대하고 온 사용자에게는 명백한 후퇴로 느껴질 것이므로, 기능 설명에서 이 입장을 먼저 밝혀야 합니다.

### 기존 자산과의 중복

- **중복 없음.** cloze/텍스트 암기 3종과 축이 다릅니다(그쪽은 "연속 텍스트의 부분 은닉", 이쪽은 "항목 집합의 공간 인덱싱").
- **재사용해야 할 것**:
  - 노트타입 프로비저닝 패턴 — `*-note-type-spec` + `note_type_ensure` RPC (`lisp/emacs-anki-ir.el:94-104`)
  - 카드↔org 왕복 규약 — `OrgID` / `ANKI_NOTE_ID` (`lisp/emacs-anki-ir.el:67`, `README.md:47`)
  - `ANKI_STYLE` 디스패치 — 새 스타일 `palace` 추가 (`README.md:45`)
  - IR 대시보드의 ewoc 트리 — 궁전 목록/locus 목록 뷰에 그대로 재사용 가능

### 구현 규모 추정

| 항목 | 규모 |
|---|---|
| `lisp/emacs-anki-palace.el` (노트타입 스펙 + org subtree → 필드 변환 + locus 정렬) | 신규 1파일, 약 350–450줄 |
| `lisp/emacs-anki-palace-walk.el` (경로 순회 모드) | 신규 1파일, 약 200–300줄 |
| `lisp/emacs-anki.el` 훅 (스타일 디스패치, 스터디 헤더라인에 궁전 표시) | 기존 파일 수정 약 60–100줄 |
| 테스트 | 약 200–300줄 |

합계 대략 **800–1150줄, 신규 파일 2개**. ovcloze(875줄) 한 개 규모와 비슷합니다.

---

## Learn Texts (vs 기존 LPCG)

### 먼저: 전제 정정

과제에 제시된 `https://ankiweb.net/shared/info/907186589`은 **"Learn Texts"라는 이름의 애드온이 아닙니다.** 실제 페이지 제목은 **"Yomisama (Japanese/Chinese)"**, 35.07MB, 2024-07-02 갱신, 저자 dayjaby(<https://github.com/dayjaby/yomisama>)입니다. Alex Yatskov의 Yomichan을 Anki 애드온으로 포크한 것입니다.

"Learn Texts"라는 표현이 어디서 왔는지는 추적했습니다 — r/LearnJapanese의 **"Learning Texts with Anki instead of Vocabulary"** 스레드(<https://www.reddit.com/r/LearnJapanese/comments/3b1wnw/learning_texts_with_anki_instead_of_vocabulary>)가 정확히 `id:907186589`을 설치하라고 안내합니다. 즉 **"Learn Texts"는 애드온 이름이 아니라 이 애드온으로 하는 워크플로의 별칭**입니다.

### 핵심 아이디어

Yomisama가 내세우는 기능은 저자 블로그에서 **"Spaced Repetition Reading"**이라고 부릅니다(<https://dayjaby.wordpress.com/2017/03/09/spaced-repetition-reading/>). 애드온 설명의 표현을 그대로 옮기면:

> "지루한 플래시카드 수백 장을 매일 복습하는" 것을, **"텍스트를 읽고, 단어 뜻을 찾아봐야 했는지 여부에 따라 그 단어의 플래시카드가 자동으로 good/bad 채점되게 하는"** 더 몰입적인 방식으로 대체한다.
> "읽을 수 있는 텍스트를 나타내는 Anki 덱을 만든다."

메커니즘의 요점: **복습 단위가 단어가 아니라 텍스트**입니다. 학습자는 카드를 넘기는 대신 글을 읽고, 읽다가 모르는 단어에 마우스를 올려 사전을 띄웁니다. **"조회했다"는 행위 자체가 실패 신호**가 되어 해당 어휘 카드의 스케줄을 깎습니다. 이건 능동 인출을 수동 인식으로 바꾸는 대신, 문맥 속 처리를 얻는 거래입니다.

### 기존 LPCG와의 차이 — 같은 범주가 아닙니다

| | **LPCG** (프로젝트 기존 자산) | **Learn Texts / Yomisama** |
|---|---|---|
| 목표 | **축자(verbatim) 암기** — 시·가사·경전을 토씨 하나까지 | **독해 + 어휘 습득** — 의미 이해가 목표, 축자 아님 |
| 복습 단위 | 한 줄(line), 앞 N줄이 문맥 큐 | 텍스트 전체 |
| 채점 신호 | 사용자가 그 줄을 외웠는가 | **사전을 조회했는가** (간접 신호) |
| 텍스트 길이 | 짧고 고정, 반복 재생산 | 길고 일회성, 계속 새 텍스트 |
| 산출 카드 | 텍스트에서 기계적으로 생성 | 텍스트에서 **선별적으로 채굴**(sentence mining) |
| 원 구현 | `sobjornstad/AnkiLPCG` (<https://ankiweb.net/shared/info/2084557901>) | `dayjaby/yomisama` (Yomichan 포크) |

**결론: Learn Texts는 LPCG의 상위/하위 호환이 아니라 전혀 다른 기능이며, 이 프로젝트에서 겹치는 상대는 LPCG가 아니라 IR(Incremental Reading) 모듈입니다.**

### 필요한 데이터 모델

Yomisama는 별도 노트타입을 강제하지 않습니다 — 사용자 정의 프로필로 임의 필드에 매핑합니다. Anki 측에 실제로 필요한 것은 두 층입니다.

```
층 1: 텍스트 카드 (= 읽기 세션의 스케줄 단위)
  → 이 프로젝트에는 이미 있습니다. IR Meta 노트타입의 IRType="article"
    (SourcePath / IRReadPoint / IRInterval / IRAFactor 포함)
    — lisp/emacs-anki-ir.el:67-76

층 2: 어휘 카드 (= 텍스트에서 채굴된 항목)
  Expression   ; 표제어
  Reading      ; 읽기 (일본어/중국어)
  Glossary     ; 사전 정의
  Sentence     ; 채굴한 원문 문장
  SourceOrgID  ; 어느 텍스트에서 나왔는가 → IR article로 역참조
```

층 2의 `SourceOrgID`는 IR의 `ParentOrgID` 규약(`lisp/emacs-anki-ir.el:67`)을 그대로 쓰면 되고, 그러면 IR 대시보드 트리에 **텍스트 아래 어휘가 자식으로 붙어** 바로 보입니다.

### 터미널 우선 Emacs에서의 실현 가능성: **축소 가능**

두 반쪽을 나눠 판정해야 정확합니다.

**(a) 스케줄링/읽기 반쪽 → 완전 가능, 사실상 이미 있음**
텍스트를 카드로 삼아 읽고, 읽은 위치를 저장하고, 등급을 매겨 다음 노출을 잡는 것 — 이건 `lisp/emacs-anki-ir.el`의 `emacs-anki-ir-read` (`:246`), `emacs-anki-ir-good` (`:552`), `IRReadPoint` 필드가 이미 하는 일입니다. EPUB/EWW 백엔드도 있습니다(`lisp/emacs-anki-ir-backend-epub.el`, `-eww.el`). 최근 커밋 `3eb080e`가 EPUB/EWW read-point 동기화를 넣었습니다.

**(b) 사전 팝업 + 자동 채점 반쪽 → 축소 가능, 그러나 사전 자산이 외부 의존**
- 팝업 UI 자체는 Emacs가 잘하는 일입니다 — `posframe`, 또는 의존성 없이 하려면 echo-area / 별도 윈도우로 충분합니다. 터미널에서 전혀 문제되지 않습니다.
- 문제는 **형태소 분석 + 사전**입니다. Yomisama는 35MB 애드온에 일본어/중국어 사전 DB를 내장하고 활용형 역추적(deinflection)을 합니다. 이 프로젝트에는 그런 자산이 없고, 표준 라이브러리로 표현할 수 있는 종류의 로직도 아닙니다.
- 현실적 축소안 두 가지:
  1. **외부 사전 위임** — 기존 Emacs 생태계(`sdcv`/StarDict, `dictionary.el`의 DICT 프로토콜)에 조회를 넘기고, "조회했다"는 이벤트만 이 프로젝트가 가로채 채점에 씁니다. 언어 중립적이고 코드가 얇습니다.
  2. **수동 마킹** — 읽다가 모르는 단어에 키 한 번 눌러 표시. 자동은 아니지만 신호는 동일하게 얻습니다. 사실 이건 **기존 `emacs-anki-ir-extract` (`lisp/emacs-anki-ir.el:683`)가 이미 하는 일과 거의 같습니다.**
- 애드온 리뷰에 "한국어 활용형을 처리하지 못한다"(2016-10-08)는 지적이 있습니다. 원본조차 언어별 편차가 큽니다.

**부적합한 부분**: Yomisama 자체의 이식은 의미가 없습니다. 리뷰란이 인코딩 크래시(`cp932`/`ascii` UnicodeDecodeError)로 도배되어 있고, "Anki Qt5만 지원"이라고 명시돼 있습니다. 참조할 것은 코드가 아니라 **아이디어**입니다.

### 기존 자산과의 중복

- **LPCG와는 중복 없음** (목표가 다름). LPCG는 그대로 두면 됩니다.
- **IR과 심하게 중복** — 새 모듈을 만들지 말고 IR을 확장해야 합니다. 구체적으로:
  - `IRType`에 `vocab` 추가 (현재 `article`/`extract`/`cloze`/`qa`)
  - `emacs-anki-ir-extract` (`:683`)를 이웃하는 `emacs-anki-ir-mine-vocab` 명령으로 확장 — 선택 영역을 어휘 카드로 만들고 `ParentOrgID`로 원문에 매답
  - 대시보드 `--type-icon` (`lisp/emacs-anki-ir-dashboard.el:237`)에 아이콘 1개 추가
- 사전 조회는 **새 의존성을 만들지 말고** 외부 도구 위임이 맞습니다.

### 구현 규모 추정

| 항목 | 규모 |
|---|---|
| IR 확장: `vocab` 타입 + 채굴 명령 (`lisp/emacs-anki-ir.el` 수정) | 약 150–250줄 |
| 사전 조회 위임 레이어 (`sdcv`/`dictionary.el` 어댑터, 선택적) | 신규 1파일 약 120–200줄 |
| 대시보드 아이콘/필터 | 약 20–40줄 |
| 테스트 | 약 150줄 |

합계 대략 **440–640줄, 신규 파일 0–1개**. 다섯 기능 중 가장 저렴합니다.

---

## Enhanced Cloze (vs 기존 ovcloze/overlapper)

### 어느 "Enhanced Cloze"인가 — 계보 확정

이름이 여럿이라 과제에서 특정을 요구했습니다. 추적 결과는 다음과 같습니다.

| 이름 | AnkiWeb ID | 저장소 | 상태 |
|---|---|---|---|
| Enhanced Cloze (원본, 2.0) | **873439973** | `luzhe610/anki-enhanced-cloze` (<https://github.com/luzhe610/anki-enhanced-cloze>) | 원조. Anki 2.0 시절, JSBooster 의존 |
| Enhanced cloze 2.1 (포크) | **2062736101** | `Arthur-Milchior/anki-enhanced-cloze` (<https://github.com/Arthur-Milchior/anki-enhanced-cloze>) | luzhe610에서 포크. "JSbooster가 더 이상 필요 없게 한 것만 달라짐". Star 3 |
| **Enhanced Cloze (for Anki 2.1)** | **1990296174** | — | **현재 살아 있는 버전.** Anki 포럼이 "새 버전은 여기"라며 지목(<https://forums.ankiweb.net/t/cloze-one-by-one-uncovering/12584>) |

**이 프로젝트가 참조해야 할 것은 1990296174**입니다. 873439973은 기능 설명이 가장 상세하므로 사양 문서로 쓰고, Arthur-Milchior 포크는 계보 확인용입니다.

### 핵심 아이디어

Enhanced Cloze가 바꾸는 것은 **카드 한 장 안에서의 정보 노출 순서**입니다. Anki 기본 cloze는 c1 카드에서 c1만 가리고 c2·c3는 **정답이 보인 채로** 둡니다. 뒤 문장이 앞 문장의 답을 흘리는 구조입니다. Enhanced Cloze는 873439973 설명에 따르면:

- 카드 1을 볼 때 **c1은 "genuine cloze"(빨강), c2·c3 등은 "pseudo cloze"(파랑)** 로 구분
- **앞면에서 genuine·pseudo 구분 없이 모든 cloze를 가림** — 힌트가 있으면 힌트, 없으면 빈칸
- 아무 cloze나 **클릭하면 그것만** 정답이 드러남
- 키보드 단축키로 genuine cloze를 **하나씩 순차 공개**(`i`, 그리고 1990296174에서는 `n`=다음 파랑, `j`=다음 빨강)
- **관련 cloze로 자동 스크롤** — 다음 cloze가 화면 밖이면 자동으로 이동
- cloze 없이 basic 모드로도 쓸 수 있음 (`Content`=질문, `Note`=답)

저자의 표현이 정확합니다: *"뒤에 오는 pseudo cloze와 genuine cloze로부터 힌트를 받지 않은 채로, genuine cloze를 하나씩 생각하고 답을 확인할 수 있다."*

### 기존 ovcloze / overlapper와의 차이 — 직교하는 축입니다

| | **ovcloze** (기존) | **overlapper** (기존) | **Enhanced Cloze** |
|---|---|---|---|
| 해결하려는 문제 | 긴 텍스트에서 **어디를 보여줄지** | 순서 있는 목록의 **연쇄 학습** | 한 화면 안에서 **언제 보여줄지** |
| 축 | **공간**(어느 세그먼트) | **공간**(앞뒤 몇 개) | **시간**(공개 순서) |
| 메커니즘 | ±1 슬라이딩 윈도우, 최대 20행 (`lisp/emacs-anki-ovcloze.el:669-679`) | leading/following 개수 (`lisp/emacs-anki-cloze-overlapper.el:195` 부근) | 전체 표시 + 점진적 공개 |
| 다른 cloze 처리 | 윈도우 밖은 **아예 안 보임** | 범위 밖은 **아예 안 보임** | **다 보이되 전부 가려져 있음** |
| 상호작용 | 없음 (카드 넘김만) | 없음 | **클릭/키로 하나씩 공개** |

**즉 중복이 아니라 보완입니다.** ovcloze는 "화면에 뭘 올릴까"를 풀고 Enhanced Cloze는 "올린 것 중 뭘 먼저 걷어낼까"를 풉니다. 실제로 두 개를 합치는 것도 논리적으로 가능합니다 — ovcloze 윈도우 안에서 점진적 공개.

### 알려진 결함 (채택 전 반드시 고려)

Anki 포럼에서 이 애드온의 구조적 문제가 지적됐습니다(<https://forums.ankiweb.net/t/cloze-one-by-one-uncovering/12584>), 애드온 설명 인용:

> "cloze를 추가할 때마다 이 애드온은 **텍스트 전체를 복사한다.** 1000단어를 첫 필드에 붙여넣고 cloze를 20개 만들면 노트는 최종적으로 21000단어가 된다. 이걸 자주 하면 DB 크기가 상당히 늘어난다."

포럼 참여자의 평가: *"그것만으로도 큰 no-go."*

**이 프로젝트가 이 애드온을 그대로 이식하면 안 되는 이유입니다.** 현재 ovcloze는 `Original`에 네이티브 `{{cN::...}}` 스트림 하나만 두고 카드를 무제한 생성합니다(`README.md:69` 이하). 이쪽이 구조적으로 우월합니다. **차용해야 할 것은 상호작용 모델이지 필드 레이아웃이 아닙니다.**

또 하나: 리뷰에 "AnkiMobile/iOS에서 하나씩 공개하기가 극도로 불편하다"(2024-01-28)는 불만이 반복됩니다. 클릭 타겟 기반 UI의 한계입니다.

### 필요한 데이터 모델

**새 노트타입이 필요하지 않습니다.** 기존 ovcloze의 `Original` 필드(네이티브 `{{cN::...}}`)만 있으면 genuine/pseudo 구분과 순차 공개에 필요한 정보가 전부 들어 있습니다 — 현재 카드 번호는 Anki가 `card{N}` 클래스로 알려주고, 이 프로젝트는 이미 그것을 파싱합니다.

추가로 필요한 것은 **버퍼 로컬 런타임 상태**뿐입니다(노트에 저장할 필요 없음):

```
emacs-anki--cloze-reveal-state
  :segments      ; 파싱된 cloze 토큰 목록 (이미 collect-tokens가 만듦)
  :current-index ; 현재 카드의 genuine cloze 번호
  :revealed      ; 공개된 인덱스 집합
```

### 터미널 우선 Emacs에서의 실현 가능성: **완전 가능** (오히려 Emacs가 유리)

이 판정의 근거는 추측이 아니라 **이 저장소 안에 이미 있는 코드**입니다.

1. **JS 템플릿을 Elisp로 네이티브 재구현하는 경로가 확립돼 있습니다.** overlapper 카드는 이미 JS를 실행하지 않고 Elisp가 직접 그립니다:
   `emacs-anki--simple-overlapper-template-p` (`lisp/emacs-anki.el:2794`) → `--parse-config` (`:2814`) → `--collect-tokens` (`:2862`) → `--render-original` (`:2883`). `reveal-all` / `reveal-all-placeholders` 같은 플래그까지 Elisp가 해석합니다(`:2830-2858`, `:2888`).
2. **탐지 인프라도 있습니다.** `emacs-anki--script-template-html-p` (`:2730`)가 이미 `btn-reveal`, `cloze-original`, `cloze-js-rendered` 같은 helper id를 알아봅니다. Enhanced Cloze의 helper id를 목록(`:649-651`)에 추가하는 것으로 탐지가 끝납니다.
3. **점진적 공개는 Emacs 오버레이의 본업입니다.** `{{cN::...}}` 토큰마다 오버레이를 걸고 `display` 속성으로 `[...]`를 보여주다가, 키 입력에 따라 오버레이를 하나씩 제거하면 됩니다. 웹뷰의 클릭 타겟보다 정확하고, **iOS 리뷰에서 문제된 "클릭이 어렵다"는 문제가 애초에 발생하지 않습니다.**
4. **자동 스크롤도 Elisp 한 줄**입니다 — 원 구현이 `scrollIntoView({block:'center'})`로 하는 것을 `recenter`가 대신합니다.
5. 키 바인딩도 기존 스터디 모드 맵(`emacs-anki-study-mode-map`, `lisp/emacs-anki.el:625`)에 얹으면 됩니다. 현재 힌트 라인(`:673`)에 `[n] next cloze` 정도만 추가.

**GUI 전용이 되는 부분은 없습니다.** 이 기능은 5개 중 터미널 적합도가 가장 높습니다.

### 기존 자산과의 중복

- **새 모듈을 만들면 안 됩니다.** `lisp/emacs-anki.el`의 네이티브 렌더러 구역(`:2794-2946`)을 확장하는 것이 맞습니다.
- ovcloze 노트타입은 **손대지 않습니다.** 공개 동작은 순수하게 표시 계층 기능입니다.
- 정확히 말하면 이건 "Enhanced Cloze 애드온 지원"이 아니라 **"기존 ovcloze/overlapper 카드에 점진적 공개 상호작용을 추가"** 로 규정하는 것이 옳습니다. 그러면 기존 사용자가 노트를 마이그레이션할 필요가 없습니다.
- 부수 효과: 이렇게 만들면 **외부 Enhanced Cloze 애드온으로 만든 카드를 읽어 들이는 것도** 같은 렌더러로 자연히 처리됩니다(필드 이름만 매핑).

### 구현 규모 추정

| 항목 | 규모 |
|---|---|
| 점진적 공개 렌더러 + 오버레이 상태 (`lisp/emacs-anki.el` 확장) | 약 250–350줄 |
| 키 바인딩 · 힌트 라인 · 메뉴 항목 | 약 40–60줄 |
| Enhanced Cloze 외부 노트타입 필드 매핑 (선택) | 약 60–100줄 |
| 테스트 | 약 150–250줄 |

합계 대략 **500–760줄, 신규 파일 0개**. 기존 파일 확장이라 규모 대비 위험이 낮습니다.

---

## MindMap

### 어느 애드온인가

과제에서 "검색으로 특정하라"고 했는데, **이미 제시된 `https://ankiweb.net/shared/info/817937364`이 그것**입니다 — **AnkiMaps: Mind Maps inside Anki**, 0.82MB, **2026-07-13 갱신(v2.7.0)**, 저자 AloisTh1, 저장소 <https://github.com/AloisTh1/AnkiMaps>. 현재 활발히 유지보수 중입니다(2026-03 리뷰 2건 모두 긍정).

다른 후보도 확인했습니다 — r/Anki의 "Mindmap from tag hierarchy"(<https://www.reddit.com/r/Anki/comments/lqkxu9/new_addon_mindmap_from_tag_hierarchy>)는 태그 계층을 마인드맵으로 그리는 별개 애드온입니다. **이쪽이 오히려 터미널 친화적**이라 아래에서 다시 언급합니다.

### 핵심 아이디어

플래시카드는 지식을 **원자화**합니다. 원자화는 인출 효율을 높이지만, 원자들 사이의 관계 — "A가 B의 원인", "C와 D는 대립", "E는 F의 특수 사례" — 를 버립니다. 시험에서 막히는 지점은 대개 원자 자체가 아니라 **어느 원자를 꺼낼지 판단하는 상위 구조**입니다. 마인드맵은 그 구조를 명시적 객체로 만들어, 복습을 "카드 한 장"이 아니라 **"맵 위의 한 지점 + 그 이웃"** 으로 바꿉니다. AnkiMaps의 표현: *"관련 아이디어를 연결하고, 배우는 것 뒤의 구조를 보고, 맵의 문맥에서 직접 카드를 복습한다."*

AnkiMaps의 가장 흥미로운 기능은 **review in context**입니다 — 맵에서 복습 세션을 시작하면 현재 카드가 하이라이트되고 **주변 노트는 부드럽게 블러 처리**되며, **Peek을 누르고 있는 동안만 주변 문맥이 드러납니다.** 문맥을 "기본 제공"이 아니라 "비용을 지불하고 얻는 힌트"로 만든 설계입니다. 이건 이 프로젝트의 ovcloze 윈도우 철학과 통합니다.

### AnkiMaps가 실제로 하는 일 (v2.7.0 기준)

- 노트를 노드로 하는 2D 캔버스. 드래그/팬/줌/선택 맞춤/전체 맞춤
- 간선: 실선/점선, 무방향/유방향/양방향 화살표, 색·굵기·라벨 지정
- 맵 라이브러리(여러 맵 생성·열기·이름변경·검색·정렬), 맵 통계(노드·연결·파일크기·타임스탬프·백업)
- 표시 필드 선택, 노트 카드 크기/폰트 조절, 맵 내 검색 후 점프
- MathJax 렌더링, 노트 스타일·이미지·미디어·표 표시
- **Blur Clozes** 토글로 맵 위 cloze 정답 가리기
- Undo/Redo (이동·연결·해제·노드 제거)
- PNG/JPEG/PDF 내보내기, `.ankimapsbundle`로 다른 기기/사용자에게 이전
- 단축키: `A` 추가, `D` 삭제, `E` 편집, `C` 연결, `S` 복습, `B` 블러, `H` 맞춤, `X` 내보내기
- **데스크톱 전용, Anki 24.06+ 필요**
- **맵과 백업은 애드온 `user_files`에 로컬 저장되며 AnkiWeb으로 동기화되지 않습니다** (중요한 제약)

### 필요한 데이터 모델

여기서 이 프로젝트의 현재 모델과 **근본적 불일치**가 드러납니다.

```
AnkiMaps가 요구하는 것:
  Node  = (note_id, x, y, width, font_size, visible_fields)
  Edge  = (from_node, to_node, style, arrow_direction, color, width, label)
  Map   = (name, nodes[], edges[], created_at, updated_at)

이 프로젝트가 현재 가진 것 (lisp/emacs-anki-ir.el:67):
  ParentOrgID  ← 단일 부모. 그게 전부.
```

즉 **현재 모델은 트리(단일 부모, 무라벨 간선)이고 마인드맵은 그래프(다중 간선, 방향·라벨 있음)입니다.** 마인드맵을 제대로 하려면 간선을 1급 객체로 승격해야 합니다:

```
노트타입: "Map Edge" (type: basic)
  MapID        ; 어느 맵에 속하는가
  FromOrgID
  ToOrgID
  EdgeLabel    ; "~의 원인", "~와 대립"
  EdgeKind     ; solid | dashed
  EdgeArrow    ; none | forward | both
```

좌표(`x`, `y`)는 **터미널에서 의미가 없으므로 저장하지 않는 것이 정직합니다.** GUI 내보내기를 할 때만 레이아웃 엔진이 계산하게 두면 됩니다.

### 터미널 우선 Emacs에서의 실현 가능성: **축소 가능** (단, 축소폭이 큽니다)

**성립하는 것**:
- **그래프 구조의 저작·탐색** — Emacs가 잘하는 일입니다. 실제로 이 저장소에 이미 있습니다:
  - 계층 조립 3-pass (`lisp/emacs-anki-ir-dashboard.el:112-142`)
  - 폴드 가능한 ewoc 트리 + `▼ ▶` 아이콘 (`:244-251`, `:319`)
  - depth 들여쓰기 pretty-printer (`:262-316`)
  - 필터 뷰 (`:182-201`)
  즉 **한 노드를 루트로 잡고 이웃을 접었다 폈다 하며 걷는 UI는 재작성이 아니라 확장입니다.**
- **review in context** — 현재 노드를 헤더라인에 표시하고 이웃 N개를 목록으로 보여주며, Peek 키를 누를 때만 이웃 내용을 펼치는 방식. AnkiMaps의 블러/Peek 의미를 **텍스트로 온전히 보존합니다.** 시각 효과만 다르고 인지적 계약은 동일합니다.
- **Blur Clozes** — 위의 Enhanced Cloze 절에서 만들 오버레이 기반 공개 로직을 그대로 재사용합니다.
- 맵 내 검색·점프, 맵 목록·통계 — 전부 텍스트 UI로 손실 없음.
- **태그 계층 → 맵 자동 생성** — 위에 언급한 "Mindmap from tag hierarchy" 접근. 이 프로젝트는 이미 `ANKI_TAGS`에서 `::` 계층을 정규화합니다(`README.md:46` 부근). 태그 계층은 **이미 트리이므로 추가 데이터 모델 없이 즉시 맵이 됩니다.** 가장 저렴한 진입점입니다.

**포기해야 하는 것**:
- **자유 2D 배치.** 마인드맵의 정체성 절반이 "내가 이 노드를 여기 뒀다"는 공간 기억입니다. 터미널에는 이 축이 없습니다. 트리 들여쓰기는 **대체재이지 등가물이 아닙니다.**
- **한눈에 보는 전체 조망.** `H`(fit map)에 해당하는 것이 터미널에 없습니다. 큰 맵은 스크롤로만 접근합니다.
- **교차 간선의 시각화.** 트리 들여쓰기는 정의상 한 부모만 그립니다. 나머지 간선은 `→ [노드명]` 같은 참조 목록으로 떨어뜨려야 하고, 이때 "그래프처럼 보이는 성질"이 사라집니다.

**터미널에서 마인드맵을 표현하는 실현 가능한 안 3가지** (과제 요청 사항):

| 안 | 방법 | 평가 |
|---|---|---|
| **A. ewoc 트리 (권장)** | 한 노드를 루트로 잡고 이웃을 depth로 펼침. 트리 밖 간선은 `↔ 라벨 → 대상` 줄로 병기. 기존 `lisp/emacs-anki-ir-dashboard.el` 확장 | **가장 현실적.** 새 의존성 0, 기존 코드 재사용 최대, 터미널·GUI 동일. 조망은 포기 |
| **B. ASCII 다이어그램** | `graph-easy`(Perl) 등 외부 CLI에 DOT를 넘겨 ASCII 아트를 받아 버퍼에 삽입 | 진짜 그래프 모양이 나옴. 그러나 **외부 CLI 의존이 추가**되고, 노드 10개를 넘으면 폭이 터미널을 벗어나며 편집이 불가능(읽기 전용). 부가 뷰로만 |
| **C. graphviz → 이미지 → `shr`** | DOT → SVG/PNG 렌더 후 표시 | **터미널에서는 성립하지 않습니다.** `shr`은 터미널에서 이미지를 alt 텍스트로 대체합니다. GUI 전용 부가 기능(`lisp/emacs-anki.el:160-172`의 `shr`/`xwidget` 선택과 같은 취급). AnkiMaps의 PNG/PDF 내보내기에 대응하는 "내보내기 전용" 기능으로 두는 것이 정직합니다 |

권장: **A를 본체로, C를 GUI 전용 내보내기로, B는 만들지 않음**(외부 의존 대비 효용이 낮음).

### 기존 자산과의 중복

- **IR 대시보드와 강하게 중복.** 새 대시보드를 만들면 안 됩니다. `lisp/emacs-anki-ir-dashboard.el`에 "맵 뷰"를 추가하는 형태여야 합니다. 구체적으로:
  - `emacs-anki-ir-dashboard-item` 구조체(`:14-26`)에 이웃 목록 슬롯 추가
  - `--build-tree` (`:112`)를 "단일 루트 기준 BFS 전개"로 일반화 (현재는 `ParentOrgID` 고정)
  - `--type-icon` (`:237`)에 맵/간선 아이콘 추가
  - 뷰 필터(`:182-201`)에 맵 뷰 추가
- **중복이 아닌 신규**: 간선 노트타입(`Map Edge`)과 그 CRUD. 이것만이 진짜 새 코드입니다.
- 주의: AnkiMaps는 맵을 **AnkiWeb 동기화 대상이 아닌 로컬 `.db`** 에 둡니다. 이 프로젝트가 간선을 **Anki 노트로** 저장하면 **동기화되는** 장점이 생깁니다 — AnkiMaps 대비 실질적 우위입니다.

### 구현 규모 추정

| 항목 | 규모 |
|---|---|
| `lisp/emacs-anki-map.el` (간선 노트타입 + CRUD + 그래프 조립) | 신규 1파일, 약 400–550줄 |
| 대시보드 맵 뷰 확장 (`lisp/emacs-anki-ir-dashboard.el` 수정) | 약 250–350줄 |
| review-in-context 모드 (Peek 포함) | 약 150–250줄 |
| 태그 계층 → 맵 자동 생성 | 약 80–120줄 |
| GUI 전용 graphviz 내보내기 (선택) | 약 100줄 |
| 테스트 | 약 250–350줄 |

합계 대략 **1230–1720줄, 신규 파일 1개 + 대시보드 대폭 수정**. **다섯 기능 중 가장 큽니다.**

---

## 컨트롤러 연동

### 대상 애드온

**Contanki — Controller Support for Anki (beta)**, <https://ankiweb.net/shared/info/1898790263>, 4.29MB, 2024-03-01 갱신, 저장소 <https://github.com/roxgib/anki-contanki> (AGPL-3.0, Star 71, 375 커밋). 추정이 맞았습니다 — 게임패드로 Anki를 조작하는 애드온입니다.

인기가 매우 높지만(👍225 / 👎86) **2024-03 이후 갱신이 없고**, 리뷰란에 최신 Anki에서 깨진다는 보고가 누적돼 있습니다. 저자 Shige가 별도 패치 애드온(<https://ankiweb.net/shared/info/704628562>)을 내놓았고, upstream Anki PR(<https://github.com/ankitects/anki/pull/3933>)로 해결을 시도한 흔적이 있습니다.

### 핵심 아이디어

메모리에 도움이 되는 메커니즘은 **간접적**입니다. Contanki의 첫 번째 셀링 포인트가 그대로 답입니다:

> "게임패드로 편하게 복습하세요 — 손·등·눈이 아프지 않습니다."

복습의 최대 적은 망각 곡선이 아니라 **중단**입니다. 키보드 앞에 똑바로 앉아야만 복습할 수 있으면 하루 분량을 밀리고, 밀린 분량은 복리로 불어나 결국 이탈합니다. 컨트롤러는 자세를 해방해(소파에 기대서, 누워서) **세션을 시작하는 마찰을 낮춥니다.** 인체공학적 접근성이 곧 지속성이고, 간격 반복에서 지속성은 알고리즘보다 중요합니다. 리뷰에서 반복적으로 언급되는 것도 편의가 아니라 신체적 부담입니다.

### 어떻게 입력을 받는가 — 소스로 확인

이 부분은 추측하지 않고 소스를 확인했습니다. `contanki/controller.js`(126줄)를 받아 검사한 결과:

```
15:   window.addEventListener("gamepadconnected", on_controller_connect);
22:   let controllers = window.navigator.getGamepads();
45:   let con = window.navigator.getGamepads()[i];
60:   let controllers = window.navigator.getGamepads();
75:   let con = window.navigator.getGamepads()[connected_index];
117:  let controllers = window.navigator.getGamepads();
```

**Contanki는 W3C Gamepad API(`navigator.getGamepads()`)를 Anki의 Qt WebEngine 웹뷰 안에서 폴링하고, 그 결과를 Python 쪽으로 브리지합니다.**

**이것이 Emacs에서 이식이 불가능한 이유입니다.** Emacs에는 웹뷰가 없고(GUI에서 `xwidget`을 띄워도 그건 카드 표시용이지 전역 입력 경로가 아님), `navigator` 객체도 없습니다. **Contanki의 코드는 한 줄도 재사용할 수 없습니다.** 재사용할 것은 **컨트롤 매핑 설계**(컨텍스트별 바인딩, quick-select 메뉴, 오버레이 힌트)뿐입니다.

### Emacs 환경에서 입력 장치를 받는 3가지 경로

Linux는 게임패드에 두 가지 인터페이스를 제공합니다 — 구형 Joystick API(`/dev/input/jsX`)와 신형 evdev(`/dev/input/eventX`). `/dev/input/by-id/`에 심볼릭 링크가 있으며 각각 `-joystick` / `-event-joystick`으로 끝납니다(ArchWiki, <https://wiki.archlinux.org/title/Gamepad>).

**경로 1: 사용자 공간 리매퍼로 가상 키보드 생성 — 코드 0줄 (권장)**

게임패드 버튼을 커널 `uinput` 레벨에서 **가상 키보드 키**로 바꿔 주는 도구들이 있습니다. ArchWiki가 나열하는 것: `input-remapper`, `antimicrox`, `qjoypad`, `sc-controller`, Steam Input. 별도로 `evsieve`(<https://github.com/KarsMulder/evsieve>)는 컨트롤러를 가상 키보드로 바꾸는 예제 스크립트를 직접 제공합니다.

결정적인 성질은 `input-remapper` 문서가 설명합니다(<https://github.com/sezanzeb/input-remapper/blob/main/readme/usage.md>):

> "input-remapper는 새 가상 키보드를 만들어 숫자 keycode를 주입한다. … **이는 모든 디스플레이 서버와 호환된다**는 장점이 있다."

**즉 X11·Wayland·순수 TTY를 가리지 않으며, 터미널 Emacs와 GUI Emacs 모두에서 그냥 동작합니다.** 이 프로젝트의 스터디 모드는 이미 `SPC`(공개) / `1-4`(등급) / `o`(org 점프) 등 단일 키 바인딩을 갖고 있습니다(`lisp/emacs-anki.el:673`, `:1079`). 게임패드 A→`SPC`, 십자키→`1-4` 매핑 프리셋 하나면 **기능이 완성됩니다.**

**경로 2: 헬퍼 프로세스 → Emacs 프로세스 필터**

Emacs에 내장 조이스틱 지원은 없지만 전례가 있습니다 — EmacsWiki의 `joystick.el`(<https://www.emacswiki.org/emacs/joystick.el>)과 2007년 gnu-emacs-sources 게시물(<https://lists.gnu.org/archive/html/gnu-emacs-sources/2007-09/msg00031.html>)이 "Linux Joystick Driver를 쓰는 C 자식 프로세스 + 그것과 대화하는 Elisp" 구성을 보여줍니다. `joystick-start` / `joystick-stop`으로 제어합니다.

**단 이것은 2007년 코드이며 현행성을 검증하지 못했습니다.** 현대적으로는 `jstest`(joyutils) / `evtest` 출력을 파싱하거나 작은 헬퍼를 직접 쓰는 편이 낫습니다.

**경로 3: 기존 Python 브리지에 편승 (이 프로젝트 고유의 기회)**

이 프로젝트는 **이미 영속 Python 프로세스**를 JSON-lines로 붙들고 있습니다(`scripts/emacs_anki_bridge.py`, 79KB). 여기에 evdev 리더 스레드를 하나 붙이면 **새 프로세스·새 IPC 채널 없이** 컨트롤러 이벤트를 Emacs로 밀어 넣을 수 있습니다. 브리지는 이미 `threading`을 임포트하고 있습니다.

다만 `python-evdev` 의존성이 추가되고, 이 프로젝트의 "표준 라이브러리로 표현 가능한 로직에 새 의존성을 들이지 않는다"는 원칙과 충돌합니다. **경로 1이 가능한 한 경로 3은 과잉입니다.**

### 필요한 데이터 모델

**없습니다.** Anki 노트타입 변경이 전혀 필요 없습니다. 필요한 것은 설정뿐입니다:

```elisp
;; 경로 1을 택하면 이것조차 불필요하고, 문서와 프리셋 파일만 있으면 됩니다.
emacs-anki-controller-keymap-preset  ; 리매퍼 프리셋 파일 경로 (문서용)
```

### 터미널 우선 Emacs에서의 실현 가능성: **완전 가능** (단, 코드가 아니라 설정으로)

이 판정에는 단서가 필요합니다.

- **동작 자체는 완전 가능합니다.** 경로 1은 커널 레벨에서 가상 키보드를 만들므로 터미널 Emacs에서 아무 문제 없이 동작하며, 이 프로젝트가 이미 단일 키 바인딩 UI라서 매핑이 자연스럽습니다.
- **그러나 "Emacs Lisp 기능"으로 구현할 것은 거의 없습니다.** 정직한 산출물은 **문서 + 프리셋 파일**이고, 코드는 기껏해야 "현재 모드의 키 바인딩을 리매퍼 프리셋 형식으로 내보내는" 보조 명령 정도입니다.
- **제약**: 리매퍼는 `/dev/input/` 읽기 권한이 필요해 보통 `input` 그룹 가입 또는 `sudo`가 필요합니다(input-remapper 문서가 sudo 프롬프트를 명시). 환경 설정 부담이 사용자에게 넘어갑니다.
- **아날로그 스틱 → 마우스 커서**는 터미널에서 의미가 없습니다. Contanki 기능 중 이 부분만 버려집니다. 대신 스틱을 `button mode`로 두고 방향에 액션을 할당하는 것은 가능합니다(Contanki도 같은 옵션을 제공).
- **오버레이(컨트롤 매핑 힌트)**는 이 프로젝트의 기존 힌트 라인(`lisp/emacs-anki.el:673`)과 메뉴(`:982`, `:1079`)로 이미 자리가 있습니다.

### 기존 자산과의 중복

- **중복 없음** — 입력 계층은 이 프로젝트에 존재하지 않는 축입니다.
- **재사용할 것**: 기존 단일 키 바인딩 체계 전체. 이것이 잘 설계돼 있어서 컨트롤러 연동이 거의 공짜가 됩니다.

### 구현 규모 추정

| 항목 | 규모 |
|---|---|
| 문서 (`docs/` 또는 `README.md` 절): 리매퍼 설치·권한·매핑표 | 약 80–150줄 (문서) |
| 리매퍼 프리셋 예제 파일 (input-remapper / antimicrox 각 1개) | 약 100–200줄 (JSON/XML) |
| 선택: 현재 키맵 → 프리셋 내보내기 명령 | 약 100–150줄 (Elisp) |
| 선택: Python 브리지 evdev 리더 (경로 3) | 약 200–300줄 (Python) + Elisp 필터 약 100줄 |

**권장 범위(문서 + 프리셋 + 내보내기 명령)만 하면 약 280–500줄, 신규 Elisp 파일 0–1개.** 경로 3까지 가면 **+300–400줄**이지만 권장하지 않습니다.

---

## 종합 판정표

| 기능 | 실현가능성 | 기존 자산과의 중복 | 규모 (줄 / 신규파일) | 우선순위 |
|---|---|---|---|---|
| **Enhanced Cloze** (점진적 공개) | **완전 가능** — JS→Elisp 네이티브 재구현 경로가 `lisp/emacs-anki.el:2794-2946`에 이미 확립 | **표시 계층만 확장.** ovcloze/overlapper 노트타입 불변. 새 파일 0 | 500–760 / **0** | **1 (최우선)** |
| **Learn Texts** (텍스트 단위 SRS) | **축소 가능** — 스케줄링 반쪽은 IR로 이미 존재. 사전 팝업은 외부 도구 위임으로 축소 | **IR과 강하게 중복.** 새 모듈 금지, `IRType`에 `vocab` 추가 | 440–640 / **0–1** | **2** |
| **컨트롤러 연동** | **완전 가능** — 단 코드가 아니라 설정. uinput 가상 키보드는 디스플레이 서버 무관 | 중복 없음. 기존 단일 키 바인딩을 그대로 활용 | 280–500 / **0–1** | **3** |
| **Memory Palace** | **축소 가능** — 텍스트 loci 모델은 완전 성립. 생성 이미지·공간 조망은 GUI 전용으로 격하 | 중복 없음. 노트타입·`ANKI_STYLE`·대시보드 패턴만 재사용 | 800–1150 / **2** | **4** |
| **MindMap** | **축소 가능 (축소폭 큼)** — 그래프 저작·문맥 복습은 성립. **자유 2D 배치는 포기** | **IR 대시보드와 강하게 중복.** 새 대시보드 금지, 맵 뷰로 확장 | 1230–1720 / **1 + 대폭수정** | **5** |

**우선순위 근거**: (1) Enhanced Cloze는 기존 코드 확장만으로 되고 신규 파일이 0이며 노트 마이그레이션이 필요 없어 위험이 가장 낮습니다. (2) Learn Texts는 절반이 이미 IR에 있어 투자 대비 회수가 큽니다. (3) 컨트롤러는 실질적으로 문서 작업이라 언제든 끼워 넣을 수 있습니다. (4) Memory Palace는 새 개념 축이지만 자립적이라 독립 진행이 가능합니다. (5) MindMap은 가장 크고, IR 대시보드를 건드려야 해서 회귀 위험이 가장 큽니다 — 대시보드가 최근 커밋 3건(`1a0737a`, `97a4482`, `3eb080e`)으로 막 안정화된 참이라 더욱 그렇습니다.

**참고 — 참조 애드온의 건강 상태** (채택 판단 시 고려):

| 애드온 | 최종 갱신 | 상태 |
|---|---|---|
| AnkiMaps (817937364) | 2026-07-13 (v2.7.0) | 활발 |
| Pictorial Mnemonic Generator (1224275789) | 2025-08-22 | 신생, 👍1 |
| Contanki (1898790263) | **2024-03-01** | **사실상 정체.** 최신 Anki에서 깨짐 보고 다수, 서드파티 패치 유통 중 |
| Enhanced Cloze (1990296174) | 미확인 | iOS UX 불만 누적, **노트 크기 N배 팽창 구조 결함** |
| Yomisama (907186589) | 2024-07-02 | **Anki Qt5 전용**, 인코딩 크래시 리뷰 다수 |
| Cranky | 21 커밋, 👍6 | 실험적. 클라우드 의존 |

---

## 불명 / 추가 조사 필요

1. **Reddit "A mind palace tool for Anki" (`/r/Anki/comments/1rzsai9/`) 내용을 확보하지 못했습니다.**
   Reddit이 로그인 벽으로 차단했고(`old.reddit.com` 302, `.json` 엔드포인트도 HTML 반환), `wiki_fetch`는 "Welcome to Reddit"만 받아 왔습니다. 검색 결과 사이드바 인용으로 **"176 upvotes, 33 comments, 약 6개월 전(2026-03 무렵)"** 이라는 메타데이터만 확인됐습니다. 이 스레드가 소개하는 도구가 Pictorial Mnemonic Generator인지 제3의 도구인지 **미확인**입니다. 33개 댓글에 터미널/프라이버시 관련 논의가 있을 가능성이 있어 Memory Palace 설계 전에 확인할 가치가 있습니다. → 로그인된 브라우저 또는 Reddit API 자격증명 필요.

2. **Medium "Practical Guide to Building a Memory Palace Using Anki" 본문을 읽지 못했습니다.**
   Cloudflare 챌린지("Just a moment...")로 차단됐습니다. 위키에는 챌린지 페이지만 저장됐습니다(`captures/urls/20260913T072057--practical-guide-to-building-a-memory-palace-using-anki...`). **따라서 이 문서의 Memory Palace 절은 NihongoShark + Pictorial Mnemonic Generator + Cranky 3개 소스에만 근거합니다.** Medium 글이 구체적인 노트타입 필드 구성을 제시했다면 위의 데이터 모델 제안이 바뀔 수 있습니다.

3. **Enhanced Cloze 1990296174의 노트타입 필드 목록을 확정하지 못했습니다.**
   추출 결과가 리뷰란 위주로 돌아왔고 Description 상단의 필드 표를 얻지 못했습니다. 873439973(원본) 설명에서 `Content`, `Note` 두 필드는 확인했지만 **전체 필드 집합은 미확인**입니다. 위 판정은 "기존 ovcloze 필드로 충분하므로 새 노트타입이 불필요하다"는 전제에 서 있어서 판정 자체는 흔들리지 않지만, **외부 Enhanced Cloze 노트를 import하는 기능을 만들 경우** 정확한 필드 목록이 필요합니다.

4. **Contanki가 현재(2026-09) Anki 26.x에서 동작하는지 미확인.**
   저장소 최종 릴리스 노트가 v1.0.2이고 AnkiWeb 갱신이 2024-03입니다. 리뷰에 "Anki 25.02.1에서 발생 … 25.02로 다운그레이드하면 동작"이라는 저자 Shige의 안내가 있습니다. 이 프로젝트는 `refs/anki-26.08.1-linux-x86_64`를 번들하고 있으므로 **버전 격차가 큽니다.** 다만 위 판정(경로 1: 리매퍼)은 Contanki를 전혀 쓰지 않으므로 이 불확실성의 영향을 받지 않습니다.

5. **EmacsWiki `joystick.el`의 현행성 미검증.**
   2007년 코드이며 실제로 현대 Emacs(29/30)에서 빌드·동작하는지 확인하지 않았습니다. 위 판정에서 이 경로는 "전례가 있다"는 정도로만 인용했고 권장안(경로 1)에 포함되지 않습니다.

6. **`shr`의 터미널 이미지 처리 동작을 코드로 검증하지 않았습니다.**
   "터미널 `shr`은 이미지를 alt 텍스트로 대체한다"는 서술은 일반적으로 알려진 동작에 근거한 것이며, 이 저장소의 `emacs-anki--render-stats-shr` (`lisp/emacs-anki.el:2711`) 경로에서 실제로 확인하지는 않았습니다. **Memory Palace 이미지와 MindMap graphviz 안(案 C)의 "GUI 전용" 판정이 이 전제에 의존**하므로, 해당 기능을 실제로 만들기 전에 터미널에서 한 번 확인해야 합니다. (`kitty`/`sixel` 지원 터미널에서는 결론이 달라질 수 있습니다.)

7. **AnkiMaps의 실제 저장 스키마 미확인.**
   `user_files`의 SQLite `.db` 구조를 열어 보지 않았습니다. 위 데이터 모델 제안은 기능 설명에서 역산한 것입니다. `.ankimapsbundle` 포맷을 읽어 들여 **기존 AnkiMaps 맵을 가져오는** 기능을 만들 계획이라면 스키마 확인이 필요합니다.

8. **"Learn Texts"가 사용자가 의도한 대상이 맞는지 확인 필요.**
   907186589 = Yomisama임은 확정했지만, 요청자가 실제로 원한 것이 (a) Yomisama의 Spaced Repetition Reading 워크플로인지, (b) 다른 이름의 별도 애드온인지는 **본인 확인이 필요합니다.** 조사 중 발견한 인접 후보로 **Memory Steps: Line-by-Line Memorizer**(<https://ankiweb.net/shared/info/1296821445>, 성경·시·연설을 중·일·한·영으로 한 줄씩 축자 암기)가 있으며, **이쪽이라면 판정이 완전히 달라집니다** — LPCG와 직접 경쟁하는 기능이 되어 "기존 lpcg 확장"으로 분류될 것입니다.
