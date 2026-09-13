# Anki 애드온 흡수 후보 조사 (2026-09-13)

조사 대상 목록 2종을 훑어 `emacs-anki`가 흡수할 가치가 있는 애드온을 골라 순위를 매긴 문서입니다.
판정 기준은 "많이 찾기"가 아니라 **이미 있는 것을 걸러내고, 터미널 Emacs에서 성립하는 것만 남기기**입니다.

조사 소스:

- `https://zhighley.com/article/anki-addons/` (2020-11-05, 의대생 대상 8종) — 본문 전체 확보
- `https://www.theanking.com/best-add-ons` — **본문 열거 실패** (Wix 동적 렌더링). 아래 "불명" 절 참조
- 위 실패를 메우기 위한 교차 출처: TheMDJourney YouTube 설명란(BWYGGi2FdJ8), drgore.substack.com,
  ayoungdoctorsjourney.com, facedragons.com, gridfiti.com, slidetoanki.com, studycardsai.com
  (Tavily advanced search 결과에서 AnkiWeb ID 62개 추출, 이름 매핑 62/62)

---

## 현재 기능 인벤토리

`README.md` 전문 + `lisp/*.el` 인터랙티브 커맨드 실측 + `scripts/emacs_anki_bridge.py` API 47종으로 작성했습니다.
README에는 IR·Image Occlusion·MChoice 서술이 빠져 있어 코드에서 직접 보강했습니다.

### 덱 / 학습 / 스케줄링

- 덱 트리 테이블, **계층 보존 정렬**(부모-자식 서브트리 연속성 유지), 접기/펼치기, 덱 생성
- 덱 상세(Anki 유사 pre-study 화면), 커스텀 스터디, 필터드 덱 생성/rebuild/empty/order-label
- 학습: `SPC` 공개, `1..4`/`A H G E` 평가, type-answer 입력, 레이아웃 4종(auto/fullscreen/좌우/상하),
  질문·정답 오디오 자동 재생, 플래그 0–7, `marked`/`leech` 태그 토글, 태그 추가/제거, undo
- 카드 액션(학습·브라우저·카드 3면 공통): suspend/unsuspend/bury/bury-note/unbury/forget,
  `D` 기한 지정, `K` 간격 범위 재스케줄
- 클로즈: `Question (Cloze N)` 인덱스 표시, 타입드 클로즈(`[[type:cloze:...]]`) 지원

### 브라우저 / 편집

- Anki 쿼리 검색(`/`, `Q`), 쿼리 예시 도움말(`h`), 선택 행 → 필터드 덱 생성(`P`)
- 브라우저 컬럼은 **고정 5종** — `Card / Deck / Front / Queue / Due` (`emacs-anki.el:5911`)
- 카드 상세 → `e` 하이브리드 편집 세션(오버뷰 버퍼 + 필드별 편집 버퍼), `C-c C-c`/`C-c C-k`/`C-c C-m`
- Media v1: 추가·임포트·필드 참조 삽입 (**컬렉션 미디어 물리 삭제는 의도적 미지원**)

### Org 양방향

- push/sync (subtree·buffer·async 배치), `ANKI_NOTE_ID` 기반 upsert, `ANKI_CONTENT_HASH` 변경분만 동기화
- Anki → Org 임포트(async, 스타일 선택, noteId 중복 제거, 기존 subtree in-place 갱신)
- HTML 변환(기본 on), `htmlize` src 블록 채색, 로컬 미디어·`attachment:` 링크 자동 임포트/치환
- 카드 → Org 점프(`o`): ripgrep → grep → 직접 스캔 폴백
- 노트 스타일 7종: `field-headings`, `heading-body`, `remnote`, `ovcloze`, `overlapper`, `lpcg`, `mchoice`
- 클로즈 저작: 네이티브 `{{c1::...}}` + 축약형, emphasis 모드(`*text*`), 힌트(`::hint`) 지원
- 인라인 Basic 카드 구분자: `>>` `<<` `<>` `==` 및 멀티라인/리스트 변형

### 전용 노트타입 (자체 구현 모듈)

- `emacs-anki-ovcloze.el` — OVCloze 세그먼트 분할, 슬라이딩 윈도우 렌더, 노트타입 자동 프로비저닝
- `emacs-anki-cloze-overlapper.el` — Cloze Overlapper 모델 (Apache-2.0 스크립트 차용)
- `emacs-anki-lpcg.el` — LPCG(시·암송) 모델
- `emacs-anki-mchoice.el` — 객관식 모델 + 클릭/포인트 토글 + 채점

### Image Occlusion (자체 구현)

- `emacs-anki-image-occlusion.el` (54KB) + `emacs-anki-io-editor.el` (61KB)
- SVG 마스크 에디터: rect / ellipse / path 도구, 선택·이동·그룹/언그룹, 순서 지정, 라벨,
  줌 in/out/reset, undo/redo, 반투명 토글, `ao`/`oa` 모드, 마우스 드래그
- 즉 **Image Occlusion Enhanced의 핵심 기능을 이미 자체 보유**

### Incremental Reading (자체 구현, 프로젝트 최대 자산)

- `emacs-anki-ir.el` (73KB) + 대시보드(44KB) + 백엔드 5종
- SuperMemo급 2계층 구조: 콘텐츠=Org 헤딩, 스케줄링=Anki IR Meta 카드 (org 속성 오염 0)
- extract / cloze / qa 생성, priority up/down, postpone, later-today, dismiss/reactivate/done,
  A-factor, split, highlight, ignore, goto-parent, locate-children, check-integrity, repair
- 백엔드: org / pdf(pdf-tools+org-noter) / epub(nov.el) / eww — read-point 동기화, 하이라이트 영속화
- 임포트: file / url / region / buffer / org-noter
- 대시보드: ewoc 기반 트리(article→extract→cloze/qa), 뷰 필터 4종, 접기, 통계 토글

### 동기화 / 입출력 / 기타

- 비동기 sync + 모드라인 진행률, `auth-source` 통합(기본 on), 자동 동기화 정책 5종
  (startup / interval / idle / quiet-debounce / exit)
- 임포트: `.apkg/.colpkg` + CSV/텍스트, 고급 옵션(업데이트 정책·스케줄링·덱 설정·구분자·중복), CSV 미리보기
- 익스포트(async): `apkg` / `colpkg` / `notes_txt` / `cards_txt` + 고급 옵션
- 통계: `M-x emacs-anki-stats` → 브리지의 `col.stats().report(period)` (**레거시 Anki 통계 HTML**)를 `shr`로 렌더,
  GUI에서 xwidget 선택 가능
- 플러그인 목록(`addons21` 디렉터리 열거만), 설정 화면, `?` transient 메뉴, `mouse-3` 팝업

### 실측으로 확인한 부재 기능 (grep 결과 0건)

`fsrs` / `heatmap` / `retention` / `tts` / `dictionary` / `countdown` / `leaderboard` /
`sticky`·`frozen`(고정 필드) / 태그 사이드바 / 학습 타이머 / 브라우저 컬럼 구성

또한 학습 화면 키맵에 **노트 편집 바인딩이 없습니다** (`e`는 filtered-empty). Org 점프(`o`)가 사실상의 대체 경로입니다.

---

## 수집한 애드온 전체 목록

필터 결과 범례: **① 중복** / **② 환경 부적합** / **③ Emacs 네이티브 대체** / **④ 생존**

### A. zhighley 목록 (원본 8종, 1차 출처 확보)

| # | 애드온 | 하는 일 | 링크 | 필터 | 판정 근거 |
|---|---|---|---|---|---|
| 1 | Advanced Browser | 브라우저에 컬럼 추가(Time Total, Lapses 등) | `ankiweb.net/shared/info/874215009` | ④ | 현재 브라우저 컬럼은 고정 5종(`emacs-anki.el:5911`). 실질 부재 |
| 2 | Image Occlusion | 이미지 가림 카드 생성 | `1374772155` | ① | `emacs-anki-image-occlusion.el` + `io-editor.el`가 마스크 에디터까지 자체 구현 |
| 3 | Hierarchical Tags | 태그를 계층 트리로 표시 | `594329229` (교차출처 `829533913`) | ①+④ | 계층 태그 자체는 Anki 네이티브 + `ANKI_TAGS`의 `::` 정규화로 이미 지원. **사이드바 트리 UI만 부재** → 그 부분만 생존 |
| 4 | Customize Sidebar | 사이드바 노트타입/덱 정리 | `1988760596` | ②+④ | Qt 사이드바 위젯 자체는 부적합. "탐색용 트리" 가치만 ④로 승계(위 3과 병합) |
| 5 | Review Heatmap | 복습 기록 달력 히트맵, 스트릭 | `1771074083` | ④ | 부재. 터미널에서 문자 그리드로 성립 |
| 6 | True Retention | 성숙 카드(간격≥21일) 기준 실제 유지율 | `613684242` | ④ | 부재. 현재 통계는 레거시 HTML이라 이 질문에 답하지 못함 |
| 7 | Pop-up Dictionary | 단어 더블클릭 시 컬렉션 내 관련 노트 팝업 | `153625306` | ④ | 부재. `browser_search`만으로 구현 가능하고 IR과 시너지 |
| 8 | Customize Background | 배경 이미지로 꾸미기 | (애드온 링크 없음) | ② | WebView/Qt CSS 장식. 터미널에서 의미 없음 |

### B. 교차 출처로 확보한 확장 풀 (AnKing 목록 대체)

| 애드온 | 하는 일 | ID | 필터 | 판정 근거 |
|---|---|---|---|---|
| Speed Focus Mode | N초 후 경고 → 자동 정답 공개 → 자동 다음 카드 | `1046608507` | ④ | 순수 Emacs 타이머로 구현 가능. 부재 |
| FSRS Helper | FSRS 보조(재스케줄, 부하분산, easy days, 형제 분산) | `759844606` | ④ | `fsrs` grep 0건. FSRS 표면 자체가 통째로 부재 |
| More Deck Stats | 덱 단위 추가 통계 | `1556734708` | ④→병합 | 네이티브 통계 계층(후보 1)에 흡수 |
| More overview stats | 학습/미학습/성숙/young 카드 수 | `738807903` | ④→병합 | 동상 |
| New Cards Counter | 신규 카드 카운터 | `635082046` | ④→병합 | 동상 |
| Search Stats Extended | 검색 결과에 대한 통계 | `1613056169` | ④→병합 | 동상 |
| Remaining time for Anki 2.1 | 남은 예상 시간 | `1508357010` | ④→병합 | 동상 |
| Calculate New Cards To Do | 시험일 기준 일일 신규 카드 상한 역산 | `2014569756` | ④ | 부재. 덱 카운트만으로 계산 가능 |
| Event Countdown | 시험일까지 D-day 표시 | `1143540799` | ④ | 부재. 위와 묶어 "시험 역산 플래너"로 |
| BetterSearch | 검색 필터를 UI로 조립 | `1052724801` | ④ | 현재는 `h` 쿼리 예시 도움말뿐. transient 쿼리 빌더 여지 |
| TagSelectorV2 | 자주 쓰는 태그 빠른 선택 | `1022577188` | ④ | 태그 트리 후보와 병합 |
| AnkiConnect | HTTP API로 외부 앱이 Anki 조작 | `2055492159` | ④ | **역방향 흡수 후보** — emacs-anki가 AnkiConnect 호환 서버를 *제공* |
| HyperTTS | AI 음성으로 노트에 오디오 생성 | `111623432` | ④ | 부재. 외부 CLI + `media_write_batch`로 가능 |
| AwesomeTTS | TTS 오디오 생성(구형) | `1436550454` | ④→병합 | HyperTTS와 동일 범주 |
| Anki-Forvo-DL | Forvo 원어민 발음 다운로드 | `858591644` | ④(낮음) | 가능하나 외부 API 키 의존. 우선순위 낮음 |
| Play Audio in Browser | 브라우저에서 오디오 미리듣기 | `388541036` | ④(소) | `emacs-anki-play-media-file`이 있어 바인딩 추가 수준 |
| Edit Cloze during Review | 복습 중 클로즈 편집 | `385888438` | ④(소) | 학습 키맵에 편집 없음(실측). `o` org 점프가 부분 대체 |
| Special Fields / 보호 필드 | 공유 덱 갱신 시 특정 필드 덮어쓰기 방지 | `1102281552`(신뢰도 낮음) | ④ | org upsert에 필드 단위 보호 개념 부재 |
| Frozen Fields | 노트 추가 시 필드 값 고정 | `516643804` | ③ | 저작은 Org에서 일어남. yasnippet/캡처 템플릿이 상위 호환 |
| Customize Keyboard Shortcuts | 단축키 재정의 | `24411424` | ③ | Emacs 키맵이 이미 전면 재정의 가능 |
| Right-hand Reviews | `jkl;`로 정답 평가 | `850294128` | ③ | `define-key` 한 줄 |
| Symbols As You Type | 입력 중 기호 자동 변환 | `2040501954` | ③ | `abbrev-mode` / `electric`가 상위 호환 |
| Spelling police | 맞춤법 검사 | `1410276506` | ③ | `flyspell` |
| Mini Format Pack | 불릿·상/하첨자·정렬 서식 | `295889520` | ③ | Org 마크업이 상위 호환 |
| ImageResizer | 이미지 크기 조정 | `1214357311` | ③ | 외부 도구 + Org 링크 속성 |
| Resize images in editor | 에디터 내 드래그 리사이즈 | `1103084694` | ② | WYSIWYG WebView 편집 전제 |
| Enhanced Cloze | 클로즈 표시/공개 방식 확장 | `1990296174` | ① | ovcloze / cloze-overlapper / LPCG로 이미 초과 달성 |
| Beautify Anki 2.0 | UI 테마/미화 | `1116770498` | ② | Qt/WebView CSS |
| Anki Redesign | UI 전면 개편 | `1959668791` | ② | 동상 |
| Custom Background & Image Icon | 배경/아이콘 교체 | `1210908941` | ② | 동상 |
| Enhance Main Window | 메인 창 개선 | `877182321` | ② | 동상 |
| The King of Button Add Ons | 버튼 커스터마이즈 | `374005964` | ② | 동상 |
| Fastbar | 툴바 추가 | `46611790` | ②+③ | Qt 툴바. Emacs는 키맵/transient가 대체 |
| Advanced Review Bottom Bar | 복습 하단바 강화 | `1136455830` | ②+③ | 모드라인이 대체 |
| Quick Note and Deck Buttons | 빠른 노트/덱 버튼 | `1331140127` | ②+③ | 동상 |
| Anki Progress Bar | 세션 진행률 바 | `2091361802` | ④(소) | 모드라인 진행률로 성립. 저비용 |
| Puppy Reinforcement | 정답 시 강아지 GIF 보상 | `1722658993` | ② | GIF 애니메이션. 터미널 렌더 불가 |
| Ankimon | 포켓몬식 게이미피케이션 | `1908235722` | ② | 스프라이트/애니메이션 의존 |
| Life Drain | 오답 시 체력바 감소 | `715575551` | ② | 실시간 게이지 연출 전제(모드라인 축소판은 가치 낮음) |
| Visual, Text & Auditory Reinforcement | 정오답 애니메이션·효과음 | `976516370` | ② | 시각 효과 중심 |
| Straight Reward | 연속 정답 시 간격 보너스 | `957961234` | ② | FSRS와 병용 비권장(출처 명시). 스케줄러 간섭 |
| Touch Screen | 복습 중 필기(AnkiDroid 방식) | `1631622775` | ② | 포인팅 드로잉 전제 |
| Always on Top | 창을 항상 위에 | `1045980020` | ② | 창 관리자 기능 |
| Ankimote | 폰을 리모컨으로 사용 | `149004221` | ② | Qt 앱 원격 제어 |
| Anki Leaderboard | 사용자 간 순위 경쟁 | `175794613` | ② | 외부 서비스 + 소셜 |
| AnkiHub | 구독 기반 공유 덱 허브 | `1322529746` | ② | 유료 외부 서비스 |
| AnkiCollab | 실시간 공동 덱 편집 | `1957538407` | ② | 외부 서비스 |
| AnkiBrain | AI 요약/질의응답 | `1915225457` | ③ | `gptel` 등 Emacs LLM 클라이언트가 상위 호환 |
| Butler Add-on | 50+ 애드온 일괄 설치 | `1439937507` | ② | Qt 애드온 런타임 전제. emacs-anki는 목록 열거만 |
| Yomichan | 웹 단어 → 카드 생성 | `934748696` | ② | 브라우저 확장. 단 AnkiConnect 후보의 *수혜자*가 됨 |
| Quick Color Changing | 단축키로 글자색 변경 | `2491935955` | ③ | Org 마크업 / face |
| Special Fields Organizer | (설명 불명확) | `5566778890` | — | **ID 형식 이상, 출처 신뢰도 낮음.** 아래 "불명" 참조 |

---

## 생존 후보 평가표

백엔드 열 판정 기준: 이 프로젝트는 `anki-native`(파이썬 `anki` 패키지) 백엔드와 별개로 **순수 Emacs 백엔드**를
만들려 하므로, Anki 내부 API에 강하게 묶인 기능을 표시합니다.

| 애드온 | 하는 일 | emacs-anki에서의 형태 | 사용자 가치 | 구현 난이도 | 백엔드 의존 | 우선순위 |
|---|---|---|---|---|---|---|
| True Retention + More Deck Stats + overview stats + Search Stats Extended | revlog 기반 유지율/덱 통계 | `col.stats().report()` 레거시 HTML을 버리고 revlog를 Emacs가 직접 집계해 `tabulated-list`/텍스트 그래프로 렌더 | 상 | 중 | **조건부 무관** — revlog(복습 이력) 스키마만 있으면 됨. 순수 Emacs 백엔드도 어차피 필요 | 1 |
| Advanced Browser | 브라우저 컬럼 추가/구성 | `tabulated-list-format`를 defcustom으로 개방 + `browser_search` 응답 필드 확장 | 상 | 하 | 무관 (백엔드가 카드 필드를 노출하기만 하면 됨) | 2 |
| Review Heatmap | 복습 달력 히트맵 + 스트릭 | 문자 그리드(`▁▃▅▇`/블록) + face 농도. 홈 화면 하단 삽입 | 상 | 중하 | 조건부 무관 (revlog) | 3 |
| Speed Focus Mode | 경고/자동공개/자동넘김 타이머 | `run-at-time` 3단 타이머 + defcustom 3개. 학습 버퍼 로컬 | 중상 | 하 | **완전 무관** (순수 Emacs UI) | 4 |
| FSRS Helper | FSRS 설정·최적화·부하분산 | 설정 화면에 FSRS 파라미터/desired retention 노출 + 최적화 실행 + 부하분산 재스케줄 | 상 | 상 | **anki-native 전용** — FSRS 최적화는 Anki Rust 백엔드 소유 | 5 |
| BetterSearch | 검색 쿼리를 UI로 조립 | transient 기반 Anki 쿼리 빌더 (deck/tag/prop/is/flag 절 조립, 미리보기 카운트) | 중상 | 중 | 무관 (쿼리 문자열 생성만) | 6 |
| AnkiConnect | HTTP API 제공 | **역방향**: emacs-anki가 AnkiConnect 호환 엔드포인트를 열어 Yomichan/브라우저 확장/외부 스크립트를 수용 | 상 | 중상 | 무관 (브리지 API 위의 프로토콜 shim) | 7 |
| Hierarchical Tags + TagSelectorV2 + Customize Sidebar | 태그/덱 트리 탐색 | 태그 트리 사이드바 버퍼(카운트 포함) → 선택 시 브라우저 쿼리 주입. 덱 트리 접기 로직 재사용 | 중상 | 중 | 무관 (태그 목록 + 카운트) | 8 |
| Pop-up Dictionary | 단어 → 컬렉션 내 관련 노트 | `thing-at-point` → `browser_search` → 별도 창/`posframe` 대신 임시 버퍼. IR 읽기 중에도 동작 | 중상 | 중하 | 무관 | 9 |
| HyperTTS / AwesomeTTS | 노트에 TTS 오디오 생성 | 외부 CLI(piper/edge-tts/espeak) → `media_write_batch` → `[sound:...]` 필드 주입. Org push 파이프라인에 훅 | 중상 | 중 | 무관 (미디어 쓰기 API만) | 10 |
| Event Countdown + Calculate New Cards To Do | 시험일 역산 플래너 | 홈 화면에 D-day + 잔여 카드/일 필요 신규 수 계산 | 중 | 하 | 무관 (덱 카운트) | 11 |
| Special Fields (보호 필드) | 특정 필드 덮어쓰기 방지 | `ANKI_PROTECTED_FIELDS` 속성 → org upsert 시 해당 필드 제외 | 중 | 하 | 무관 | 12 |
| Edit Cloze during Review | 복습 중 노트 편집 | 학습 키맵에 편집 바인딩 추가(카드 편집 세션 재사용). 현재 `e`는 filtered-empty라 키 충돌 해소 필요 | 중 | 하 | 무관 | 13 |
| Anki Progress Bar | 세션 진행률 | 모드라인에 `남은/전체` 진행률 (sync 모드라인 패턴 재사용) | 중하 | 하 | 무관 | 14 |
| Play Audio in Browser | 브라우저 오디오 미리듣기 | 브라우저 행에서 `emacs-anki-play-media-file` 호출 바인딩 | 하 | 하 | 무관 | 15 |
| Anki-Forvo-DL | 원어민 발음 수집 | 외부 API 키 + 네트워크. TTS 후보(10)의 하위 옵션 | 하 | 중 | 무관 | 16 |

---

## 상위 10 흡수 권장

### 1. 네이티브 통계 계층 (True Retention 외 4종 통합)

현재 `M-x emacs-anki-stats`는 브리지가 `col.stats().report(period)`로 뽑은 **레거시 Anki 통계 HTML**을
`shr`로 그릴 뿐이라, "성숙 카드 유지율이 몇 %인가" 같은 실제 의사결정 질문에 답하지 못합니다.
revlog를 Emacs가 직접 집계하면 True Retention·More Deck Stats·overview stats·Search Stats Extended가
한 번에 해결되고, HTML→shr 왕복도 사라집니다.
결정적으로 **순수 Emacs 백엔드는 어차피 자체 통계가 필요**하므로, 이 작업은 백엔드 분리의 선행 투자이기도 합니다.

### 2. Advanced Browser (브라우저 컬럼 구성)

브라우저 컬럼이 `Card / Deck / Front / Queue / Due` 5종으로 하드코딩돼 있습니다(`emacs-anki.el:5911`).
`tabulated-list-format`을 defcustom으로 열고 `browser_search` 응답에 lapses·interval·ease·reps·총소요시간을
추가하면 끝나는, 난이도 대비 가치가 가장 높은 항목입니다.
원본 애드온이 Qt 테이블에 하려던 일을 Emacs `tabulated-list-mode`는 구조적으로 더 잘합니다.

### 3. Review Heatmap (터미널 문자 히트맵)

zhighley 저자가 "순전히 미적인 게 아니다"라고 못 박은 항목이고, 실제로 스트릭 가시성은 습관 유지의 핵심 장치입니다.
Qt 위젯이 필요해 보이지만 실제로는 **날짜×카운트 2차원 배열의 렌더링 문제**이므로,
블록 문자 + face 농도로 터미널에서 온전히 성립합니다. 데이터 소스는 후보 1과 동일한 revlog라 함께 구현하면 한계비용이 낮습니다.

### 4. Speed Focus Mode (학습 타이머)

`run-at-time` 3단(경고 → 자동 공개 → 자동 넘김)과 defcustom 3개면 되는데, 현재 `timer` grep 결과는 전부
sync/export 폴링용이고 학습 타이머는 없습니다. 순수 Emacs UI라 **백엔드 의존이 0**이며,
"카드당 집중 시간을 균등하게 만든다"는 원본의 문제의식이 터미널에서도 그대로 유효합니다.

### 5. FSRS 표면 노출

`fsrs` grep이 lisp·python 양쪽에서 0건입니다. Anki가 FSRS를 네이티브로 흡수한 이후 스케줄링 품질의
상당 부분이 여기서 갈리는데, emacs-anki 사용자는 이 설정에 접근할 통로가 없습니다.
다만 파라미터 최적화는 Anki Rust 백엔드 소유라 **`anki-native` 전용으로 명확히 선을 그어야** 하며,
순수 Emacs 백엔드에서는 "FSRS 미지원"을 정직하게 노출하는 설계가 필요합니다.

### 6. BetterSearch (transient 쿼리 빌더)

Anki 쿼리 문법(`prop:lapses>7`, `-is:buried`, `tag:*foo*`)은 진입 장벽이 높은데 현재 지원은 `h`의 예시 목록뿐입니다.
emacs-anki는 브라우저·필터드 덱·IR까지 **모든 경로가 쿼리 문자열로 수렴**하는 구조라, 빌더 하나가 세 화면을 동시에 개선합니다.
이미 `?` transient 메뉴 인프라가 있어 추가 의존성이 없습니다.

### 7. AnkiConnect 호환 서버 (역방향 흡수)

이건 애드온을 베끼는 게 아니라 **방향을 뒤집는** 항목입니다. AnkiConnect는 Yomichan을 비롯한 수많은 도구의
사실상 표준 인터페이스인데, emacs-anki가 그 엔드포인트를 제공하면 "Anki GUI가 떠 있어야 한다"는 전제를 없애고
터미널 세션이 그 생태계를 그대로 수혜합니다. 기존 브리지 API 47종 위의 프로토콜 shim이라 백엔드에도 중립적입니다.

### 8. 태그 트리 사이드바 (Hierarchical Tags + TagSelectorV2 + Customize Sidebar 통합)

세 애드온이 각자 조금씩 건드리던 문제는 하나입니다 — **태그·덱 계층을 탐색 가능한 트리로 보여주기**.
계층 태그 자체는 Anki 네이티브 + `ANKI_TAGS`의 `::` 정규화로 이미 되지만, emacs-anki에는 태그를 훑을 UI가 전혀 없습니다.
덱 테이블의 접기/펼치기와 계층 보존 정렬 로직이 이미 있어 재사용 여지가 큽니다.

### 9. Pop-up Dictionary (컬렉션 내 관련 노트 조회)

원본의 한계는 "컬렉션에 없는 단어는 못 찾는다"였는데, IR을 갖춘 이 프로젝트에서는 오히려 그게 **장점**이 됩니다 —
읽는 중에 "이 개념, 내가 전에 카드로 만들었나"를 즉시 확인하는 용도이기 때문입니다.
`thing-at-point` + `browser_search` + 임시 버퍼면 되고, EPUB/PDF/EWW IR 백엔드 위에서 그대로 동작합니다.

### 10. TTS 오디오 생성 (HyperTTS / AwesomeTTS)

언어 학습 사용자층에게는 가치가 큰데 `tts` grep 0건으로 완전히 비어 있습니다.
emacs-anki는 이미 오디오 **재생**(학습 중 자동 재생, `emacs-anki-play-media-file`)과
미디어 **쓰기**(`media_write_batch`)를 다 갖추고 있어서, 빠진 조각은 외부 CLI 호출부 하나뿐입니다.
Org push 파이프라인에 훅으로 붙이면 저작 흐름을 깨지 않습니다.

---

## 흡수하지 말 것 (상위 5)

매력적으로 보이지만 이 프로젝트에는 맞지 않는 것들입니다.

### 1. Butler Add-on (50+ 애드온 일괄 설치)

"한 번에 다 가져온다"는 서사가 흡수 프로젝트에 가장 유혹적이지만, 이건 **Qt 애드온 런타임을 지원하겠다는 선언**과 같습니다.
emacs-anki의 `emacs-anki-plugins`는 `addons21` 디렉터리를 *열거*만 하고 실행하지 않으며, 그게 옳은 경계입니다.
Butler를 흡수하면 Anki GUI 프로세스 의존을 되살리게 되어 터미널-우선 전제가 무너집니다.

### 2. Beautify Anki / Anki Redesign / Custom Background / Enhance Main Window (미화 계열)

zhighley 저자가 "하루 3–5시간 쓰니까 예쁘게"라고 한 동기는 진짜지만, 전부 WebView/Qt CSS를 다시 칠하는 작업입니다.
터미널에는 칠할 대상이 없고, GUI 폴백(xwidget)은 스크립트 템플릿 렌더링용 보조 경로이지 테마 캔버스가 아닙니다.
Emacs에서 시각적 일관성은 face/theme이 담당하며, 그건 사용자 설정 영역이지 이 패키지가 소유할 것이 아닙니다.

### 3. Puppy Reinforcement / Ankimon / Life Drain / Visual·Auditory Reinforcement (게이미피케이션)

전부 GIF·스프라이트·실시간 게이지 같은 **애니메이션 연출**이 본체입니다. 터미널에서 렌더 불가이고,
모드라인 축소판으로 흉내 내면 원본의 동기부여 효과는 사라지고 코드만 남습니다.
진행률 표시라는 실용적 알맹이만 후보 14(Anki Progress Bar)로 따로 분리해 두었습니다.

### 4. AnkiHub / AnkiCollab / Anki Leaderboard (외부 서비스 협업·소셜)

구독 결제와 외부 서버가 전제이며, 흡수해도 이 프로젝트가 통제할 수 없는 의존이 생깁니다.
더 중요한 건 emacs-anki의 협업 표면이 이미 **Org 파일 + git**이라는 점입니다 —
텍스트 기반 사용자층에게는 실시간 공동 덱 편집보다 브랜치/머지/리뷰가 구조적으로 우월합니다.

### 5. Customize Keyboard Shortcuts / Right-hand Reviews / Fastbar / Advanced Review Bottom Bar (입력·툴바 계열)

Anki에서는 애드온이 필요한 일이지만 Emacs에서는 `define-key` 한 줄, 또는 이미 있는 `?` transient·모드라인이 답입니다.
흡수하면 Emacs 사용자가 기대하는 표준 커스터마이즈 경로 위에 **중복 설정 레이어**를 얹게 되어 순가치가 음수입니다.
Straight Reward도 여기 준하는 이유(FSRS와 병용 비권장, 스케줄러 간섭)로 제외했습니다.

---

## 불명 / 추가 조사 필요

1. **`theanking.com/best-add-ons` 실제 목록 미확보 (최우선 재조사)**
   Wix Studio 동적 렌더링이라 애드온 카드가 정적 HTML에 없습니다. 다음을 모두 시도했고 전부 실패했습니다:
   `wiki_fetch`(헤딩만), Tavily advanced extract(헤딩만), 일반 UA curl(ankiweb 링크 0건),
   **Googlebot UA로 SSR 유도**(0건), Playwright(`Chromium distribution 'chrome' is not found`),
   Wayback Machine(`Internet Archive services are temporarily offline`).
   → 재시도 경로: 크로미움 설치 후 헤드리스 렌더, 또는 Wayback 복구 후 CDX 조회,
   또는 페이지가 참조하는 Notion 트래커(`notion.so/ankipalace/322a9c869fa1401894338ca65a565c42`) 직접 파싱.
   현재 문서의 B절은 **AnKing 목록의 대체물이지 AnKing 목록 그 자체가 아닙니다.**

2. **AnKing VIP 프리미엄 애드온 (목록 비공개)**
   페이지에 "PREMIUM ADD-ONS … exclusive to AnKing VIP" 섹션이 존재함은 확인했으나 구성은 유료 구독 뒤에 있습니다.
   흡수 후보에 들어갈지 판단 불가.

3. **교차 출처 중 AI 생성 SEO 문서 의심 3건의 ID 신뢰도**
   `slidetoanki.com`, `studycardsai.com`, `medankigen.com`에서 온 매핑은 검증이 필요합니다. 구체적 이상 징후:
   - `5566778890` — AnkiWeb ID 형식에서 벗어난 10자리, "Special Fields Organizer"라는 미확인 애드온명
   - `1102281552` — 문서상 제목은 "13. Advanced Browser"인데 본문 설명은 "공유 덱 필드 보호"로 불일치
   - 같은 문서 안에서 AnkiConnect가 3번과 11번에 중복 등재
   → 후보 12(보호 필드)는 아이디어 자체는 타당하나 **출처 애드온 실재 여부가 미확인**입니다.

4. **Hierarchical Tags ID 불일치**
   zhighley는 `594329229`, TheMDJourney는 `829533913`을 제시합니다. 어느 쪽이 현행인지, 혹은 둘 다 폐기되고
   Anki 네이티브 계층 태그로 흡수됐는지 미확인. 중복 판정(①)의 근거 강도에 영향을 줍니다.

5. **Anki 네이티브 True Retention 표의 존재 범위**
   최신 Anki 통계에 True Retention 표가 포함됐다면 후보 1의 성격이 "신규 구현"에서 "기존 데이터 노출"로 바뀝니다.
   그런데 브리지가 쓰는 `col.stats().report(period)`는 **레거시 통계 경로**라 신형 그래프를 포함하지 않을 가능성이 큽니다.
   → 설치된 `anki` 패키지 버전에서 `report()` 출력에 retention 항목이 있는지 실측 필요.

6. **순수 Emacs 백엔드의 복습 이력(revlog) 스키마 미정**
   후보 1·3(통계·히트맵)의 "백엔드 무관"은 **revlog 상당 데이터가 있다는 전제**에서만 성립합니다.
   백엔드 설계가 확정되기 전에는 조건부로 읽어야 합니다.

7. **Image Occlusion 노트타입 호환성**
   Anki가 IO를 네이티브 흡수한 이후, `emacs-anki-image-occlusion.el`이 만드는 노트가
   Anki 네이티브 IO 노트타입과 상호 호환되는지(양쪽에서 같은 카드로 보이는지) 미확인.
   중복 판정(①)은 "기능이 있다"에 근거한 것이지 "포맷이 같다"에 근거한 것이 아닙니다.

8. **Pop-up Dictionary의 외부 사전 연동 범위**
   원본이 컬렉션 내부 검색만 하는지, 외부 사전/Amboss 연동이 별도 경로인지 1차 출처에서 명확히 구분되지 않습니다.
   후보 9의 범위 확정 전 확인 필요.
