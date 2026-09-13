# Image Occlusion LLM 자동 마스킹 설계

- 작성일: 2026-09-13
- 대상 저장소: `/home/gglee/emacs-anki`
- 요청 원문: "ImageEnhanced 마스킹을 LLM으로 통해서 처리할수 있도록."
- 성격: 설계 문서(ADR). 코드 변경 없음.
- 검증 환경: Emacs 29.4, Anki 26.8.1 번들(`refs/anki-linux`), tesseract 5.3.4 설치됨, ImageMagick 미설치.

---

## 현재 구현 분석

### 모듈 구성

| 파일 | 줄 수 | 책임 |
|---|---|---|
| `lisp/emacs-anki-image-occlusion.el` | 1130 | 데이터 모델, 포맷 변환(내장 IO / IOE), 노트타입 스펙, 학습 렌더링, org 통합, 카드 생성 |
| `lisp/emacs-anki-io-editor.el` | 1301 | SVG 캔버스 마스크 에디터(마우스 도구, 언두/리두, 좌표 변환) |
| `scripts/emacs_anki_bridge.py` | - | `media_write_batch` 등 미디어 RPC |

두 모듈 모두 `lisp/emacs-anki.el:7433`에서 로드됩니다.

### 마스크 데이터 모델

내부 표현은 plist 리스트이며 **절대 픽셀 좌표**입니다
(`emacs-anki-image-occlusion.el:95-103`, 스펙 `docs/superpowers/specs/2026-03-26-image-occlusion-design.md:20-30`).

```elisp
(:id 1 :type rect    :x 240 :y 14 :width 217 :height 123 :label nil :fill nil)
(:id 2 :type ellipse :cx 500 :cy 400 :rx 80 :ry 40 :label "hint")
(:id 3 :type path    :d "M10,20 L30,40 L50,20 Z" :points ((10 . 20) ...))
(:id 4 :type group   :children (...))
```

도형 종류는 `rect` / `ellipse` / `path` / `group` 네 가지이고,
경계상자 계산은 `emacs-anki-io--mask-bounding-box`(`:119-138`)가 단일 진입점입니다.
면적이 캔버스의 0.01% 미만인 마스크는 `emacs-anki-io--mask-significant-p`(`:105-117`)에서 걸러집니다.

org 영속화는 `#+begin_io_masks` 블록에 s-expression을 그대로 적는 방식이며
(`emacs-anki-io--parse-org-masks-block`, `:832-834`), `read-from-string`으로 읽으므로
**plist에 새 키를 추가해도 기존 파서가 그대로 통과시킵니다.** 확장 시 중요한 성질입니다.

### Anki 노트타입과의 매핑

**IOE 경로** (`emacs-anki-io-note-type-spec`, `:486-565`): 11개 필드
(`ID (hidden)`, `Header`, `Image`, `Question Mask`, `Footer`, `Remarks`, `Sources`,
`Extra 1`, `Extra 2`, `Answer Mask`, `Original Mask`)를 직접 프로비저닝하고,
마스크마다 `_O.svg` / `_Q.svg` / `_A.svg`를 생성해 `media_write_batch`로 쓴 뒤
N개 노트를 만듭니다(`:1037-1075`). 도형 ID 규칙은 `{uuid}-{mode}-{ordinal}`입니다(`:337`).

**내장 IO 경로** (`emacs-anki-io--generate-builtin-cloze`, `:462-482`):
`Occlusion` 필드에 cloze 텍스트를 넣고 노트 1개만 만듭니다. 좌표는
`(/ (float (nth 0 bounds)) w)` 식으로 **0~1 정규화**해서 씁니다(`:475-477`).

### 사용자가 마스크를 만드는 방법

현재 경로는 **단 하나, 마우스 드래그 기반 SVG 에디터**입니다.

1. `M-x emacs-anki-image-occlusion-create` (`:954-980`) → 이미지 파일 선택
2. `emacs-anki-io-editor-open` (`io-editor.el:1215-1297`)이 SVG 오버레이 버퍼를 띄움
3. `r`/`e`/`p`/`s` 도구로 드래그해 도형 생성 — 좌표는 전부
   `posn-x-y` → `emacs-anki-io-editor--pixel-to-svg` (`io-editor.el:61-72`) 경로
4. `C-c C-c` → 콜백으로 마스크 리스트 전달

즉 **마우스 없이는 마스크를 하나도 만들 수 없습니다.** 좌표를 직접 입력하는 명령도,
숫자를 읽어 마스크를 만드는 명령도 존재하지 않습니다. 유일한 비마우스 경로는
`#+begin_io_masks` 블록에 사람이 s-expression을 손으로 적는 것입니다.

### 터미널 / GUI 가용성 — 프로젝트 원칙과의 어긋남

`AGENTS.md`는 "Terminal-first UX is the default"를 아키텍처 규칙으로 명시합니다.
그런데 IO 모듈 두 곳은 그래픽 디스플레이 여부를 확인하지 않습니다.

| 위치 | 가드 | 문제 |
|---|---|---|
| `io-editor.el:1224` | `(unless (image-type-available-p 'svg) (user-error ...))` | 빌드가 SVG를 지원하는지만 봄 |
| `image-occlusion.el:742` | `(unless (image-type-available-p 'svg) ...텍스트 폴백...)` | 같음 |

반면 `emacs-anki.el`은 이미지 처리에 `display-graphic-p`를 씁니다
(`:1352`, `:1394`, `:3366`, `:4152`). `image-type-available-p`는 **빌드 능력**을,
`display-graphic-p`는 **현재 프레임의 표시 능력**을 봅니다. GUI 지원으로 빌드된 Emacs를
tty에서 실행하면 두 IO 가드는 모두 통과하지만 이미지는 렌더되지 않습니다.
결과적으로 터미널에서 에디터는 빈 버퍼로 열리고, 학습 렌더링의 텍스트 폴백은 발동하지 않습니다.

**정리: Image Occlusion은 현재 사실상 GUI 전용 기능이며, 그 사실이 코드에 정직하게 표현돼 있지 않습니다.**
이것은 뒤에서 다룰 LLM 자동 마스킹의 가장 큰 실질적 정당화 근거이기도 합니다 —
자동 제안 + 텍스트 검수는 터미널에서 IO 카드를 만들 수 있는 **첫 번째 경로**가 됩니다.

### 문서화 공백

`README.md`(203줄), `docs/architecture.md`, `docs/research.md` 어디에도
"occlusion" 문자열이 없습니다. 1130 + 1301줄 기능이 사용자 문서에 전혀 없습니다.
`AGENTS.md`의 실행 순서 2번("Keep architecture/docs up to date in `docs/` and `README.md`")
위반입니다. LLM 기능을 얹기 전에 메울 항목으로 기록합니다.

### 발견한 결함 2건 (LLM 작업 전 선행 수정 권고)

아래 두 건은 LLM 기능과 직접 관련은 없지만, **LLM이 생성한 마스크도 같은 경로를 타므로**
고치지 않으면 자동 마스킹의 결과가 똑같이 깨집니다.

#### 결함 1 — 내장 IO cloze 파싱 시 역정규화 누락

- 생성부 `emacs-anki-io--generate-builtin-cloze` (`:475-477`)는 좌표를 0~1로 나눠서 씁니다.
- 파싱부 `emacs-anki-io--parse-builtin-cloze` (`:298-301`)는 `string-to-number` 결과를
  그대로 `:x` / `:y` / `:width` / `:height`에 넣습니다. 역정규화가 없습니다.
- 이후 `emacs-anki-io--render-card` (`:728-740`)는 이미지 원본 픽셀 크기로 viewBox를 잡고
  그 마스크를 그립니다.

결과: 내장 IO 카드를 emacs-anki에서 복습하면 모든 마스크가 좌상단 1픽셀 부근에 뭉칩니다.
왕복(생성→파싱) 경로와 Anki가 만든 노트를 읽는 경로 모두 해당합니다.

**Anki 측 정본 확인**: Anki 26.8.1 번들 `reviewer.js`에서 좌표 변환 함수를 직접 확인했습니다.

```js
function Xt(i,e){return e/i.width}            // normalize x
function $t(i,e){return e/i.height}           // normalize y
function Kt(i,e){return Math.round(e*i.width)}   // absolute x
function Jt(i,e){return Math.round(e*i.height)}  // absolute y
function at(i){return Number.isNaN(i)||i==0?".0000":i.toFixed(4).replace(/^0+|0+$/g,"")}
```

(`refs/anki-linux/app_packages/_aqt/data/web/js/reviewer.js`)

파싱 기본값이 문자열 `".0000"`인 점(`e.left=parseFloat(Number.isNaN(Number(e.left))?".0000":e.left)`)까지
정규화 전제를 코드가 명시합니다. **즉 생성부가 맞고 파싱부가 틀렸습니다.**

#### 결함 2 — `oa`(Hide One) 모드가 내장 IO에서 동작하지 않음

`emacs-anki-io--generate-builtin-cloze`(`:478-481`)는 이렇게 씁니다.

```elisp
(hideinactive-part (if oa-p ":hideinactive=0" ""))
...
(format "{{c%d::image-occlusion:rect:left=%s:top=%s:width=%s:height=%s:oi=1%s}}" ...)
```

- `oi=1`이 **모드와 무관하게 항상** 붙습니다.
- `hideinactive`라는 문자열은 Anki 26.8.1 전체 트리(`app_packages`, 번들 웹 자산, `_rsbridge.so`)에서
  **단 한 건도 발견되지 않습니다.** Anki가 인식하는 키가 아닙니다.
- Anki가 쓰는 개념은 `occludeInactive`입니다. `_rsbridge.so` 문자열 테이블에
  `data-occludeInactive="`가 있고, `reviewer.js`는
  `occludeInactive: i.dataset.occludeinactive==="1"`로 읽어 Hide All 여부를 판정합니다.

따라서 `oa` 모드로 만든 내장 IO 노트도 Anki에서는 `oi=1`(= inactive를 가림 = Hide All)로 동작합니다.
파서 쪽(`:291-292`)도 `hideinactive=0`을 찾아 oa를 판정하므로, Anki가 만든 노트에서는 절대 매칭되지 않습니다.

**Anki 원본 소스로 확정**: `ts/routes/image-occlusion/shapes/to-cloze.ts`의 `shapeOrShapesToCloze()`가
`if (occludeInactive) addKeyValue("oi", "1")`로 **노트 안의 모든 도형에 일괄** `oi=1`을 붙입니다.
`add-or-update-note.svelte.ts`는 사용자가 고른 모드를 `occludeInactive: boolean` 하나로 받아 넘깁니다.
즉 **`oi=1` = Hide All, Guess One(ao)**, **`oi` 없음 = Hide One, Guess One(oa)** 입니다.
값 `0`은 기록하지 않고 키 자체를 생략합니다.

따라서 `oa` 모드의 올바른 인코딩은 `oi=0`이 아니라 **`oi` 키를 아예 빼는 것**입니다.

#### 부수 관찰 — 내장 IO는 `rect`로만 내려감

`--generate-builtin-cloze`는 마스크 종류와 무관하게 경계상자를 뽑아 `rect`로 직렬화합니다(`:472-481`).
Anki 26.8.1은 `rect` / `ellipse` / `polygon` / `text`를 지원하므로
(`reviewer.js`의 `Qd` 함수 switch), ellipse와 path 마스크는 내장 포맷으로 내보낼 때 사각형으로 열화됩니다.

---

## 내장 IO vs Enhanced vs emacs-anki 비교표

### 좌표·도형 계약

| 항목 | Anki 내장 IO (26.8.1) | IOE 애드온 | emacs-anki 내부 모델 |
|---|---|---|---|
| 저장 위치 | `Occlusion` 필드 cloze 텍스트 | 미디어의 SVG 파일 3종(O/Q/A) | org `#+begin_io_masks` s-expression |
| 좌표계 | **0~1 정규화, 좌상단 원점** (근거: `reviewer.js` `Xt`/`$t`/`Kt`/`Jt`) | SVG 사용자 좌표 = 이미지 절대 픽셀 (`<svg width=... height=...>` 기준) | **절대 픽셀** |
| 직렬화 형식 | `.toFixed(4)` 후 앞뒤 0 제거 (`.1663`) | SVG 속성 문자열 | Lisp float `%S` |
| 도형 | `rect`, `ellipse`, `polygon`, `text` | `rect`, `ellipse`, `path`, `g`(그룹) | `rect`, `ellipse`, `path`, `group` |
| 회전 | `angle` 키 (26.8.1 번들은 0~10000 정수 인코딩 — 아래 주 참조) | SVG `transform` | 미지원 |
| 그룹 | **지원** — 여러 도형이 같은 ordinal(`{{cN::}}`)을 공유하면 1카드 (`to-cloze.ts`) | `<g>` 요소 | `:type group` + `:children` |
| 라벨/힌트 | `text` 도형으로 별도 표현 | Labels 레이어 `<text>` | `:label` → SVG `<text>` |
| 기본 마스크 색 | `#ffeba2` (기본값이면 생략) | `#FFEBA2` | `emacs-anki-io-mask-fill` 기본 `#FFEBA2` |
| 노트 수 | 마스크 N개 → **노트 1개**, 카드 N장 | 마스크 N개 → **노트 N개** | 포맷에 따라 분기 |
| Hide One 표현 | cloze 키 `oi` (Hide All일 때만 `oi=1`, Hide One은 키 생략) | ID의 `ao`·`oa` 토큰 | `ao`/`oa` 문자열 |
| 텍스트 도형 키 | `text`(`\:`·`\\` 이스케이프), `scale`, `fs` | Labels 레이어 `<text>` | `:label` |
| `fill` | 기본색과 다를 때만 기록 | 항상 기록 | 항상 기록 |

> **`angle` 인코딩 불일치 주의.** 저장소에 동봉된 Anki 26.8.1 번들(`reviewer.js`)은
> `kc(i)=Math.round(i%360/360*10000)` / `bc(i)=i%10000/10000*360`으로 **0~10000 정수**를 직렬화합니다.
> 반면 상류 `main` 브랜치 TS 소스 조사에서는 `angle`을 도(degree)로 기술한 서술이 나왔습니다.
> 회전 도형은 본 설계의 자동 생성 대상이 아니므로 당장 문제는 없지만,
> 향후 회전을 다룬다면 **대상 Anki 버전에서 직접 확인**해야 합니다.

### 기능 지원

| 기능 | 내장 IO | IOE | emacs-anki |
|---|---|---|---|
| 마스크 편집 UI | Anki GUI(fabric.js 캔버스) | Anki GUI(SVG-edit) | Emacs SVG 오버레이 에디터(GUI 전용, 위 분석 참조) |
| 터미널에서 생성 | 불가 | 불가 | **불가** (현재) |
| 자동 마스킹 | 없음 | 없음 | 없음 (본 문서의 대상) |
| 노트 재편집 | Anki 에디터 | Anki 에디터 | `emacs-anki-image-occlusion-edit` (`:1078-1126`) |
| 회전 도형 | 지원 | `transform`으로 가능 | 미지원 |
| 다각형 | `polygon` | `path` | `path` |

### 노트타입 필드 (확정)

**내장 IO — 5개, 순서 고정** (`rslib/src/image_occlusion/notetype.rs`, `ftl/core/notetypes.ftl`):

| # | 필드 | 비고 |
|---|---|---|
| 1 | `Occlusion` | 숨은 필드, cloze 도형 데이터 (`{{cloze:Occlusion}}`). **단수형** |
| 2 | `Image` | |
| 3 | `Header` | |
| 4 | `Back Extra` | |
| 5 | `Comments` | 카드에 표시 안 됨. **삭제 가능한 유일한 필드** (나머지 4개는 `prevent_deletion=true`) |

> 스펙 문서(`docs/superpowers/specs/2026-03-26-image-occlusion-design.md:46`)의 5개 필드 서술과 일치합니다.
> 다만 emacs-anki가 실제로 쓰는 필드는 `Occlusion`과 `Image` 둘뿐이고
> `Header`/`Back Extra`는 org 하위 헤딩에서 옵션으로 채웁니다(`:872-876`).

**IOE — 11개** (`config.py`의 `IO_FLDS`): `ID (hidden)`, `Header`, `Image`, `Question Mask`,
`Footer`, `Remarks`, `Sources`, `Extra 1`, `Extra 2`, `Answer Mask`, `Original Mask`.
**emacs-anki의 `:496-498` 목록과 이름·순서가 정확히 일치합니다.**
`ID`와 3종 Mask 필드는 애드온 전용 비공개 필드입니다.

IOE의 파일명 규칙도 일치합니다: `occl_id = {uuid}-{ao|oa}`,
Original은 형제 노트가 공유하는 `{occl_id}-O.svg` 1개, Q/A는 도형마다 `{occl_id}-{N}-Q.svg` / `-A.svg`.
emacs-anki의 `:899-904` 생성 로직과 같은 규칙입니다.

### IOE의 모드는 2개 — 과거의 제3 모드는 폐지됨

| 코드 | 표시명 | 상태 |
|---|---|---|
| `ao` | Hide All, Guess One | 활성 |
| `oa` | Hide One, Guess One | 활성 |
| `aa` | Hide All, Reveal All | **v1.3.0-alpha1(2018-06)에서 제거** |

`aa`는 마스크 리빌 버튼 도입으로 용도가 중복되어 삭제됐습니다. `add.py`에 옛 `aa` 노트를 열 때
경고를 띄우는 하위호환 코드만 남아 있습니다. 내장 IO도 `Hide All, Guess One` / `Hide One, Guess One`
**2개뿐**입니다. 즉 **emacs-anki의 2-모드 구현은 양쪽 모두와 일치하며 부족한 것이 없습니다.**

> GitHub Wiki의 "Basic Use" 페이지는 v1.0.0 시점 문구가 남아 `aa`를 신규 기능으로 서술합니다.
> CHANGELOG·소스와 모순되는 오래된 문서이므로 근거로 쓰면 안 됩니다.

### 전략적 판단: 신규 기능은 내장 IO를 1급으로

IOE의 마지막 정식 릴리스는 **v1.4.0 (2022-04-09)** 이고 이후 커밋이 없습니다.
Anki 공식 포럼(2024-11 ~ 2025-09)에는 최신 Anki에서 미리보기 깨짐, 애드온 충돌 보고가 이어지고,
2025-08 스레드에서는 **Polygon 도구 버튼이 고장난 채 방치**된 것이 확인되며 답변자들이 내장 IO를 권합니다.
사실상 유지보수 중단 상태입니다.

따라서 **LLM 자동 마스킹은 내장 IO 포맷을 1급 대상으로 삼고, IOE는 기존 사용자를 위한 호환 경로로만 유지**합니다.
사용자 요청의 "ImageEnhanced"는 기능의 통칭으로 해석하고,
구현 대상은 포맷 중립인 **내부 마스크 모델**로 둡니다 — 그러면 어느 포맷으로 내보내든 같은 제안을 씁니다.

---

## LLM 자동 마스킹 설계

### 설계의 출발점: LLM에게 좌표를 만들게 하지 말 것

이 설계의 핵심 판단입니다.

Image Occlusion에서 필요한 작업은 두 가지로 분해됩니다.

1. **어디에 무엇이 있는가** (검출 / 위치 추정)
2. **그중 무엇을 가려야 학습에 쓸모 있는가** (선택 / 그룹 / 순서 / 라벨)

비전 LLM은 2번에 강하고 1번에 약합니다. 픽셀 좌표를 회귀시키는 것은 언어 모델의 자연스러운
출력 형태가 아니며, 몇 퍼센트의 오차가 일상적으로 발생합니다. 반면 OCR은 1번에 대해
**정확한 픽셀 박스와 신뢰도를 결정론적으로** 내놓습니다.

따라서 전략을 세 갈래로 나누되, **기본값은 하이브리드**로 둡니다.

| 전략 | 후보 박스 출처 | LLM 역할 | 좌표 환각 위험 | 적용 대상 |
|---|---|---|---|---|
| `ocr+llm` **(기본 권장)** | tesseract TSV 단어/행 박스 | 후보 중 **선택**, 라벨링, 그룹, 순서 | **구조적으로 없음** (좌표를 생성하지 않음) | 라벨 있는 해부도, 도표, 교재 스크린샷 — IO의 지배적 용도 |
| `llm` | LLM이 직접 생성 | 검출 + 선택 | 높음 | OCR이 실패하는 사진, 텍스트 없는 도형 |
| `ocr` | tesseract | 없음 | 없음 | 오프라인 / 프라이버시 / LLM 비용 회피 |

세 전략 모두 **동일한 내부 제안 구조체**를 내놓고 **동일한 검수 버퍼**로 수렴합니다.
이 통일이 이 설계의 뼈대입니다. LLM은 교체 가능한 한 부품이지 시스템의 중심이 아닙니다.

> 이 기계에서 tesseract 5.3.4가 이미 설치돼 있음을 확인했고 `tsv` 출력 설정도 존재합니다
> (`/usr/share/tesseract/tessdata/configs/tsv`). 다만 설치된 traineddata는 `eng` 하나뿐입니다.

### 1. 입력 — LLM에 무엇을 보내는가

| 전략 | 전송물 | 비전 모델 필수? |
|---|---|---|
| `ocr+llm` | (a) 다운스케일 이미지 + (b) OCR 후보 박스 목록(정규화 좌표 + 인식 텍스트) | **아니오.** OCR 텍스트와 박스만으로도 선택이 가능하므로 텍스트 전용 모델로 동작 가능. 이미지를 함께 주면 정확도가 올라가는 선택 사항. |
| `llm` | 다운스케일 이미지 | 예 |
| `ocr` | 없음 | - |

`ocr+llm`이 비전 모델을 요구하지 않는다는 점은 비용·가용성 면에서 큰 이점입니다.
저가 텍스트 모델이나 로컬 모델로도 성립합니다.

**해상도와 비용**

- 긴 변을 `emacs-anki-io-llm-max-image-dimension`(기본 1568px)으로 제한합니다.
  대부분의 비전 API가 내부적으로 타일링/리사이즈하므로 그 이상은 토큰만 늘어납니다.
  단, **구체적 상한값의 근거는 프로바이더 문서마다 다르므로 사용자가 조정 가능한 변수로 둡니다.**
- 다운스케일 수단이 문제입니다. 이 기계에 ImageMagick이 없습니다(`magick`/`convert`/`identify` 모두 없음).
  Anki 번들 파이썬에도 Pillow·numpy가 없습니다(`requests`, `urllib3`, `PyQt6`는 있음).
  → **다운스케일은 선택 기능**으로 두고, 도구가 없으면 원본을 전송하되 파일 크기를 경고합니다.
- **정규화 좌표를 쓰기 때문에 다운스케일 배율이 결과 좌표에 영향을 주지 않습니다.**
  이것이 절대 픽셀 대신 정규화를 와이어 포맷으로 고르는 결정적 이유입니다.

### 2. 출력 계약

#### 좌표계 정의 (명시적)

- **원점**: 이미지 좌상단 `(0, 0)`
- **축**: x는 오른쪽 증가, y는 **아래쪽** 증가
- **단위**: 이미지 폭/높이로 나눈 **0.0 ~ 1.0 정규화 실수**
- **`left`/`top`**: 도형 경계상자의 좌상단
- **`width`/`height`**: 경계상자 크기 (정규화)
- **EXIF 회전은 적용 후 기준.** 즉 사용자가 보는 방향의 이미지가 기준입니다.

이 정의를 **Anki 내장 IO의 저장 좌표계와 동일하게** 맞췄습니다(위에서 `reviewer.js`로 확정).
필드 이름도 Anki의 cloze 키(`left`, `top`, `width`, `height`, `rx`, `ry`, `points`)를 그대로 씁니다.
변환 단계를 하나 줄이면 그 단계에서 생길 버그도 같이 사라집니다.

#### JSON 스키마

```json
{
  "schema": "emacs-anki-io-llm/1",
  "coordinates": "normalized-topleft",
  "image": { "width": 1449, "height": 674 },
  "regions": [
    {
      "id": "r1",
      "shape": "rect",
      "left": 0.1663,
      "top": 0.0211,
      "width": 0.1502,
      "height": 0.1833,
      "label": "해마",
      "group": null,
      "confidence": 0.82,
      "reason": "다이어그램 라벨 텍스트"
    },
    {
      "id": "r2",
      "shape": "ellipse",
      "left": 0.3100, "top": 0.4000, "width": 0.1100, "height": 0.0900,
      "label": "편도체",
      "group": "medial-temporal",
      "confidence": 0.61,
      "reason": "지시선이 가리키는 구조"
    }
  ],
  "skipped": [
    { "reason": "축 눈금은 개별 카드로 쪼개면 학습 가치가 낮아 제외" }
  ]
}
```

- `shape` ∈ `rect` | `ellipse` | `polygon`. `polygon`일 때만 `points: [[x,y], ...]` 추가.
  (`text`는 마스크가 아니라 Anki의 주석 도형이므로 자동 생성 대상에서 제외합니다.)
- **`ellipse`도 경계상자로 표현합니다.** `rx`/`ry`/`cx`/`cy`를 모델에게 요구하지 않습니다.
  경계상자 → 중심·반지름 변환은 이미 `emacs-anki-io--parse-builtin-cloze`(`:308-323`)에
  같은 로직이 있습니다. 모델이 다룰 개념을 하나로 줄이는 쪽이 실패율이 낮습니다.
- `confidence`는 0.0~1.0. **모델이 스스로 매기는 값이므로 보정된 확률이 아닙니다.**
  정렬·사전선택의 힌트로만 쓰고, 임계값 통과를 승인으로 취급하지 않습니다.
- `group`은 같은 문자열을 가진 region들을 한 마스크(`:type group`)로 묶는 키입니다.
- `skipped`는 모델이 **일부러 뺀 것**을 적게 해서, 사용자가 "왜 이건 없지"를 판단할 수 있게 합니다.
- `ocr+llm` 전략에서는 모델이 좌표를 쓰지 않고 **후보 id만 고릅니다.**
  이때 응답은 `{"schema":..., "selected": [{"candidate_id":"c12","label":"해마","group":null,"confidence":0.8}], "skipped":[...]}`
  형태가 되고, 좌표는 Emacs 쪽이 OCR 결과에서 조회해 채웁니다.

#### 검증 파이프라인 (전부 순수 함수 — ERT 대상)

응답을 신뢰하지 않고 단계별로 걸러 내부 모델로 변환합니다.

1. `json-parse-string` 실패 → 거부, 원문을 로그 버퍼에 남김
2. `schema` 불일치 → 거부
3. `shape`가 허용 집합 밖 → 해당 region만 폐기
4. 수치가 유한수가 아니면 폐기. `left`/`top`을 `[0, 1)`로, `width`/`height`를 `(0, 1-left]` / `(0, 1-top]`으로 **클램프**
5. `confidence < emacs-anki-io-llm-min-confidence` → 목록에는 남기되 **미선택 상태**
6. 절대 픽셀로 환산 후 `emacs-anki-io--mask-significant-p`(기존 0.01% 규칙) 적용
7. IoU ≥ `emacs-anki-io-llm-dedupe-iou`(기본 0.8)인 쌍은 confidence 높은 쪽만 남김
8. `emacs-anki-io-llm-max-regions`(기본 20) 초과분 절단
9. **읽기 순서**(top → bottom, 같은 행이면 left → right)로 정렬.
   confidence 순이 아닙니다 — 정렬 순서가 곧 cloze ordinal이고, 카드 순서는 학습 흐름을 따라야 합니다.
10. 내부 plist로 변환하면서 `:source 'llm` / `:confidence f` / `:reason "..."` 부착

4단계의 클램프가 중요합니다. 모델이 `left: 1.2`를 주는 일은 실제로 일어나며,
클램프 없이 넘기면 화면 밖 마스크가 조용히 카드가 됩니다.

---

## 신뢰성/검수 전략

### 판정: 자동 생성 결과를 검수 없이 카드로 만드는 것에 반대합니다

요청받은 솔직한 판단을 먼저 적습니다. **반대하며, 그 이유는 정확도가 낮아서가 아니라
실패가 조용하고 되돌리기 비싸기 때문입니다.**

**근거 1 — 실패가 소리 없이 일어납니다.**
마스크가 3% 어긋나면 예외도, 경고도, 시각적 이상도 없습니다. 카드는 정상적으로 만들어지고
정상적으로 스케줄됩니다. 사용자는 며칠 뒤 복습 도중에야 "정답이 이미 보이는 카드"를 만납니다.
크래시하는 버그는 즉시 고쳐지지만, 조용히 틀리는 데이터는 축적됩니다.

**근거 2 — 실패 방향이 양쪽 다 치명적입니다.**
마스크가 작으면 답이 노출되어 카드가 무의미해지고(문제가 곧 정답),
크면 문제 자체를 못 읽어 답할 수 없습니다. 중간 지대가 좁습니다.

**근거 3 — 오류가 N배로 증폭됩니다.**
IO는 마스크 1개당 카드 1장입니다. 한 번의 나쁜 검출이 20장의 나쁜 카드와 20개의 스케줄링 레코드를 만듭니다.
게다가 내장 IO의 cloze ordinal은 **위치 기반**이라, 나중에 마스크 하나를 지우면 뒤의 ordinal이 밀리면서
기존 카드의 복습 이력이 엉뚱한 마스크에 붙습니다. 사후 수정 비용이 사전 검수 비용보다 훨씬 큽니다.

**근거 4 — 검수 비용이 애초에 낮습니다.**
마스크 20개를 눈으로 훑는 데 30초면 충분합니다. 자동화가 절약하는 것은 "드래그 20번"이지
"판단"이 아닙니다. 판단을 같이 없애면 절약분에 비해 잃는 것이 큽니다.

### 그래서 무엇을 강제하는가

- **검수 버퍼를 우회하는 명령을 만들지 않습니다.** "제안 → 검수 → 확정" 외의 경로 없음.
- LLM 제안 마스크는 승인 전까지 `:source 'llm` 플래그를 달고 **시각적으로 구분**됩니다
  (점선 stroke, 배지에 confidence 표시). 기존 수동 마스크와 섞이지 않습니다.
- 에디터에서 `C-c C-c`로 확정할 때 미승인 제안이 남아 있으면 `y-or-n-p`로 되묻습니다(기본 거부).
- `confidence`가 임계값을 넘어도 그것은 **체크박스 사전선택**일 뿐 승인이 아닙니다.

### 신뢰도를 실제로 올리는 수단 (표시보다 우선)

1. **후보를 LLM이 만들지 않게 하기** — `ocr+llm` 기본 전략. 가장 효과가 큽니다.
2. **박스 스냅** — OCR 단어 박스에 패딩(기본 2%)을 주고, 인접 단어를 같은 행으로 병합.
   LLM 단독 전략에서도 제안 박스를 근처 OCR 박스에 스냅할 수 있으면 스냅합니다
   (`emacs-anki-io-llm-snap-to-ocr`, 기본 `t`). 이러면 LLM의 러프한 위치가 정확한 박스로 교정됩니다.
3. **클램프와 면적 필터** — 위 검증 파이프라인 4·6단계.
4. **IoU 중복 제거** — 같은 대상에 겹쳐 붙은 제안 정리.

### 검수 UX — 터미널에서

프로젝트 규칙(`AGENTS.md`: 테이블 UI는 `tabulated-list-mode`)을 그대로 따릅니다.
이것이 터미널에서 IO 카드를 만들 수 있게 하는 실질적 장치입니다.

```
*IO 마스크 제안: brain-anatomy.png*   [ocr+llm · 12개 제안 · 9개 선택됨]

  #  ✓  신뢰  도형      라벨          위치(%)             근거
  1  ✓  0.91  rect      전두엽        16.6, 2.1  15×18   라벨 텍스트
  2  ✓  0.88  rect      두정엽        42.0, 3.4  13×17   라벨 텍스트
  3  ·  0.44  ellipse   (없음)        31.0,40.0  11× 9   지시선 끝 구조
  ...
```

| 키 | 동작 |
|---|---|
| `RET` / `SPC` | 선택 토글 |
| `d` / `u` | 거부 / 복구 |
| `l` | 라벨 편집 |
| `M-<up>` / `M-<down>` / `#` | 순서 변경 (= cloze ordinal) |
| `g` | 선택한 행들을 하나의 group 마스크로 묶기 |
| `a` | 전체 선택 / `z` 전체 해제 |
| `p` | 미리보기 (GUI: 합성 SVG 표시 / tty: "그래픽 프레임 필요" 안내) |
| `e` | GUI 에디터로 넘겨 세부 조정 (`display-graphic-p`일 때만) |
| `r` | 다른 전략/프롬프트로 재요청 |
| `C-c C-c` | 확정 → org heading 삽입 또는 카드 생성 |
| `C-c C-k` | 취소 |

**tty에서는 좌표를 눈으로 볼 수 없다**는 한계가 남습니다. 이것을 숨기지 않고 다루는 방법:

- 위치를 % 단위로 표시해 사람이 대략 판단할 수 있게 함
- `label`과 `reason`을 보여줌 — tty 사용자는 좌표가 아니라 **의미**로 검수함
  ("전두엽 라벨을 가린다"는 서술이 맞으면 박스도 대체로 맞습니다)
- OCR 전략에서는 **인식된 텍스트 자체**를 표시. 가려질 글자를 직접 읽고 판단할 수 있습니다.
  이것이 `ocr+llm`을 기본으로 두는 또 하나의 이유입니다.

### 배치(무인) 경로에 대해

대량 처리 요구가 나올 것은 예상됩니다. 그때도 Anki에 바로 쓰지 않습니다.
`emacs-anki-io-llm-batch`는 **org 파일에 `#+begin_io_masks` 블록만 생성**하고 멈춥니다.
org는 git으로 diff·revert가 되고, `org-push`라는 명시적 2단계가 남습니다.
되돌릴 수 있는 지점에서 멈추는 것이 무인 자동화의 최소 조건입니다.

---

## 프로바이더 선택안 비교

### 제약 조건

- 터미널 우선, 외부 의존 최소화 (`AGENTS.md`)
- 현재 elisp 외부 패키지 의존: `transient` 외에는 내장 라이브러리뿐. `lisp/vendor/`에 `enlight.el`, `grid.el` 두 개를 **동봉**하는 방식(외부 설치 요구 없음)
- 기존 HTTP 사용례: `emacs-anki-ir.el:1414`의 `url-retrieve-synchronously` 단 한 곳
- 기존 비밀 관리: `auth-source` 인프라가 이미 완비됨 (`emacs-anki.el:1627-1683`)
- 브리지 RPC는 **동기 블로킹**이며 기본 타임아웃 20초 (`emacs-anki.el:1604-1622`)

### 비교

| 안 | 장점 | 단점 | 판정 |
|---|---|---|---|
| **A. `url.el` + 사용자 설정 엔드포인트** | 외부 의존 0. 프로젝트의 기존 패턴과 일치. `auth-source`로 키 관리(이미 구축됨). `url-retrieve` 비동기 콜백으로 Emacs를 막지 않음. OpenAI 호환 `/chat/completions` 스키마 하나만 1급 지원하면 대부분의 상용·로컬 서버(llama.cpp, Ollama, vLLM)를 커버 | 프로바이더별 요청/응답 차이를 직접 다뤄야 함. multipart·이미지 인코딩을 직접 구현 | **기본값으로 채택** |
| **B. 외부 명령 (`'command`)** | 로컬 모델·자체 스크립트 경로. 이미지가 네트워크로 안 나감. `make-process` 비동기. 사용자가 파이썬으로 무엇이든 붙일 수 있음 | 사용자가 스크립트를 준비해야 함. 계약(stdin JSON → stdout JSON)을 문서화해야 함 | **프라이버시/로컬 경로로 함께 채택** |
| **C. `gptel` 의존** | 다수 백엔드·인증·스트리밍이 이미 해결됨. 사용자가 이미 설정해 뒀을 가능성 높음 | 프로젝트 최초의 **필수 외부 elisp 의존**이 됨. 이미지 첨부 API가 gptel 버전마다 변해 왔음 → 우리 코드가 남의 릴리스 주기에 묶임 | **선택적 어댑터로만.** `(featurep 'gptel)`일 때만 활성화, 없으면 조용히 미노출 |
| **D. Omnia MCP** | 개발 중 프로토타이핑에 편리 | 이 저장소는 Omnia에 의존하지 않으며 `README`/`AGENTS.md` 어디에도 없음. 최종 사용자 환경을 가정할 수 없음 | **런타임 경로로 부적합.** 개발자 실험용으로만 |
| **E. 파이썬 브리지 경유** | `requests` 번들에 이미 있음. base64·이미지 처리 편함 | **브리지 RPC가 동기 블로킹**이라 LLM 호출(5~60초) 동안 Emacs 전체가 멈춤. 타임아웃을 늘리는 것으로는 해결 안 됨. Anki 컬렉션 전용 프로세스에 네트워크 권한을 추가하는 것은 책임 경계 위반. 브리지가 죽으면 학습 세션도 같이 영향 | **채택하지 않음.** 단, tesseract 호출 같은 **비네트워크·단시간** 작업은 브리지 대신 Emacs의 `make-process`로 직접 실행 |

### 채택 구조

단일 백엔드 계약을 정의하고 구현을 갈아끼웁니다.

```elisp
;; 백엔드 계약: 요청을 보내고, 완료 시 콜백을 정확히 한 번 호출한다.
;;   (funcall backend REQUEST CALLBACK)
;;   REQUEST  : plist (:image-path :image-data-uri :candidates :prompt :strategy)
;;   CALLBACK : (lambda (result) ...) — result는
;;              (:ok RAW-STRING) 또는 (:error MESSAGE)
```

`emacs-anki-io-llm-backend`가 `builtin` / `command` / `gptel` / `function` 중 하나를 고릅니다.
`function`은 사용자가 자기 함수를 직접 꽂는 탈출구이며, 테스트에서 스텁 백엔드로도 씁니다
(네트워크 없이 파이프라인 전체를 ERT로 검증할 수 있게 하는 장치).

---

## 비용 / 프라이버시

이미지가 외부로 나가는 것은 사용자가 명시적으로 켜야만 일어납니다.

| 장치 | 동작 |
|---|---|
| 옵트인 | `emacs-anki-io-llm-enabled` 기본 `nil`. 켜지 않으면 관련 명령이 `user-error`로 안내하고 종료 |
| 전송 전 확인 | `emacs-anki-io-llm-confirm-each` 기본 `t`. "`brain.png` (1449×674, 412 KB)를 `api.example.com`으로 전송합니다. 계속?" — **호스트명과 파일 크기를 반드시 표시** |
| 로컬 경로 | `'command` 백엔드 또는 `builtin` + `localhost` 엔드포인트. 이 경우 확인 프롬프트를 `emacs-anki-io-llm-local-hosts`로 생략 가능 |
| LLM 없는 경로 | `'ocr` 전략은 네트워크를 전혀 쓰지 않음 |
| 키 보관 | 변수에 평문 저장 금지. `auth-source`에서 조회(`emacs-anki-io-llm-api-key-host`). 기존 `emacs-anki--auth-source-password` 패턴 재사용 |
| 로깅 | `emacs-anki-io-llm-log-buffer`에 요청/응답 기록. **API 키와 base64 이미지 본문은 마스킹**하고 길이만 남김 |
| 비용 가시성 | 응답의 usage 정보가 있으면 검수 버퍼 헤더에 토큰 수 표시. 없으면 표시하지 않음(추정치를 만들어내지 않음) |

---

## 폴백 — LLM 없는 자동 마스킹

| 방법 | 외부 의존 | 실현성 판정 |
|---|---|---|
| **tesseract TSV 텍스트 영역 검출** | `tesseract` 바이너리 (이 기계에 5.3.4 설치됨) | **실현 가능하며 권장.** `tesseract IMG out tsv`가 단어별 `left top width height conf text`를 냅니다. 같은 `block_num`/`line_num`끼리 병합해 행 단위 박스를 만들면 라벨 마스킹에 바로 쓸 수 있습니다. 좌표가 **정확**하고 환각이 없습니다 |
| 한국어/일본어 OCR | `tesseract-langpack-kor` 등 traineddata | 부분적. **이 기계에는 `eng`만 설치돼 있습니다.** 사용자가 언어팩을 설치해야 하며 `emacs-anki-io-llm-ocr-lang`으로 지정 |
| 기울어진/세로 텍스트 | - | 미지원. tesseract TSV는 축 정렬 사각형만 냅니다. 회전 라벨이 많은 이미지는 수동 보정 필요 |
| ImageMagick 기반 도형 검출 | `magick` | **비권장.** 이 기계에 미설치이며, ImageMagick만으로 의미 있는 도형 분할은 어렵습니다 |
| OpenCV 윤곽선 검출 | `opencv-python` | **비권장.** Anki 번들 파이썬에 없고(PIL·numpy조차 없음), 별도 설치는 "외부 의존 최소화" 원칙에 정면으로 어긋납니다. 얻는 것(도형 윤곽)에 비해 비용이 큽니다 |
| 격자/표 검출 | - | 후순위. 표 이미지 수요가 확인되면 재검토 |

**요약: 폴백은 tesseract 하나로 충분하고, 그것으로 충분한 이유는 IO의 주된 용도가 라벨 가리기이기 때문입니다.**
그리고 이 폴백은 폴백에 그치지 않고 기본 전략(`ocr+llm`)의 절반을 담당합니다.

---

## 통합 지점 및 설정 변수

### LLM 제안이 들어가는 지점

두 군데이며, 두 경로 모두 같은 검수 단계로 수렴합니다.

**경로 1 — 새 진입 명령 (터미널 포함 전 환경)**

```
M-x emacs-anki-image-occlusion-create-auto
  → 이미지 선택
  → 전략 확인 (ocr+llm / llm / ocr)
  → [전송 확인 프롬프트]
  → 제안 생성 (비동기, 진행 메시지)
  → *IO 마스크 제안* 검수 버퍼 (tabulated-list)
  → C-c C-c
      ├─ org-mode에서 호출됨 → #+begin_io_masks heading 삽입
      └─ 그 외 → 기존 emacs-anki-io--create-cards-direct 호출
```

`emacs-anki-image-occlusion-create`(`:954-980`)의 분기 로직을 그대로 재사용합니다.
새 카드 생성 경로를 만들지 않습니다.

**경로 2 — 기존 에디터 안의 액션 (GUI)**

`emacs-anki-io-editor-mode-map`(`io-editor.el:1146-1180`)에 3개 키 추가:

| 키 | 동작 |
|---|---|
| `a` | 현재 이미지에 대해 제안 요청 → 결과를 **기존 마스크에 추가**(덮어쓰지 않음), `:source 'llm` 플래그 |
| `A` | 제안 전체 승인 (`:source`를 `'manual`로) |
| `X` | 미승인 제안 전체 폐기 |

제안 마스크는 `emacs-anki-io-editor--mask-to-svg`(`io-editor.el:317-403`)에서
`:source`가 `llm`이면 `stroke-dasharray`와 별도 stroke 색을 적용해 구분합니다.
기존 `:label` / 서수 배지 렌더링 로직 옆에 한 갈래를 더하는 형태이므로 구조 변경이 없습니다.

**중요: `emacs-anki-io-editor-open`의 시그니처는 바꾸지 않습니다.**
제안 마스크는 그냥 `masks` 인자로 넘기면 됩니다 — 플래그가 붙은 plist일 뿐입니다.

### 하위 호환성 평가

| 변경 | 영향 | 평가 |
|---|---|---|
| plist에 `:source` / `:confidence` / `:reason` 추가 | `plist-get`은 모르는 키를 무시 | **안전.** 구버전이 새 org 블록을 읽어도 동작 |
| org `#+begin_io_masks`에 새 키 등장 | `read-from-string` 기반 파서 | **안전** (`:832-834`) |
| 카드 생성 경로 | `--generate-builtin-cloze` / `--generate-mask-svgs`는 `:type`과 좌표만 읽음 | **변경 불필요** |
| 에디터 키맵에 `a` / `A` / `X` 추가 | `a`·`A`·`X`는 현재 미바인딩 | **충돌 없음** (`io-editor.el:1148-1178` 확인) |
| 새 파일 2개 | `emacs-anki.el`에 `require` 2줄 | 기존 모듈 추가 패턴과 동일 (`:7429-7437`) |
| `emacs-anki-io-llm-enabled` 기본 `nil` | 켜지 않은 사용자에게 아무 변화 없음 | **안전** |

### 설정 변수

```elisp
;;; 활성화 · 전략
(defcustom emacs-anki-io-llm-enabled nil ...)            ; 명시적 옵트인
(defcustom emacs-anki-io-llm-strategy 'ocr+llm ...)      ; ocr+llm | llm | ocr
(defcustom emacs-anki-io-llm-require-review t ...)       ; nil로 내리면 경고 후에도 검수 버퍼는 표시

;;; 백엔드
(defcustom emacs-anki-io-llm-backend 'builtin ...)       ; builtin | command | gptel | function
(defcustom emacs-anki-io-llm-endpoint "http://localhost:11434/v1/chat/completions" ...)
(defcustom emacs-anki-io-llm-model "" ...)
(defcustom emacs-anki-io-llm-api-key-host "" ...)        ; auth-source host. 키 평문 금지
(defcustom emacs-anki-io-llm-command nil ...)            ; ("python3" "~/bin/io-detect.py")
(defcustom emacs-anki-io-llm-function nil ...)
(defcustom emacs-anki-io-llm-timeout 60 ...)
(defcustom emacs-anki-io-llm-extra-params nil ...)       ; temperature 등 alist

;;; 이미지 전송
(defcustom emacs-anki-io-llm-max-image-dimension 1568 ...)
(defcustom emacs-anki-io-llm-downscale-command nil ...)  ; nil이면 원본 전송 + 크기 경고
(defcustom emacs-anki-io-llm-confirm-each t ...)
(defcustom emacs-anki-io-llm-local-hosts '("localhost" "127.0.0.1" "::1") ...)

;;; OCR
(defcustom emacs-anki-io-llm-ocr-command '("tesseract") ...)
(defcustom emacs-anki-io-llm-ocr-lang "eng" ...)
(defcustom emacs-anki-io-llm-ocr-min-confidence 60 ...)  ; tesseract conf는 0-100
(defcustom emacs-anki-io-llm-ocr-merge-lines t ...)      ; 단어 → 행 병합
(defcustom emacs-anki-io-llm-snap-to-ocr t ...)          ; llm 전략에서도 OCR 박스로 스냅

;;; 제안 필터
(defcustom emacs-anki-io-llm-max-regions 20 ...)
(defcustom emacs-anki-io-llm-min-confidence 0.5 ...)     ; 사전선택 임계값(승인 아님)
(defcustom emacs-anki-io-llm-dedupe-iou 0.8 ...)
(defcustom emacs-anki-io-llm-box-padding 0.02 ...)       ; 정규화 단위 패딩
(defcustom emacs-anki-io-llm-default-shape 'rect ...)

;;; 프롬프트 · 진단
(defcustom emacs-anki-io-llm-prompt-extra "" ...)        ; 도메인 힌트
(defcustom emacs-anki-io-llm-log-buffer "*emacs-anki-io-llm*" ...)
```

명명은 기존 `emacs-anki-io-*` 접두사 규칙을 따르고, LLM 관련은 `emacs-anki-io-llm-*`로 묶었습니다.

### 신규 / 수정 파일

| 파일 | 구분 | 내용 |
|---|---|---|
| `lisp/emacs-anki-io-llm.el` | 신규 | 백엔드 계약과 구현 4종, 프롬프트 구성, 응답 파싱·검증·정규화·역정규화, OCR(tesseract TSV) 어댑터, 후보 병합·스냅·IoU |
| `lisp/emacs-anki-io-review.el` | 신규 | `tabulated-list-mode` 기반 제안 검수 버퍼. `ocr` 단독 전략에서도 쓰이므로 LLM 모듈과 분리 |
| `lisp/emacs-anki-io-editor.el` | 수정 | `a`/`A`/`X` 키, `:source`에 따른 제안 마스크 렌더링, finish 시 미승인 제안 확인 |
| `lisp/emacs-anki-image-occlusion.el` | 수정 | `emacs-anki-image-occlusion-create-auto` 진입점 |
| `lisp/emacs-anki.el` | 수정 | `require` 2줄 |
| `test/emacs-anki-io-llm-test.el` | 신규 | 파싱·클램프·정규화 왕복·IoU·면적 필터·읽기순서 정렬·OCR TSV 파싱 ERT. 스텁 백엔드로 네트워크 없이 전 경로 검증 |
| `docs/requirements/2026-09-13-image-occlusion-llm.allium` | 신규 | 관측 가능 동작 계약 (프로젝트 규칙상 구현 계획 전 필수) |
| `README.md` | 수정 | **Image Occlusion 섹션 자체가 없으므로 신설** + LLM 자동 마스킹 |

### 선행 수정 권고 (LLM 작업의 전제)

LLM 기능보다 먼저 처리하는 것을 권합니다. 자동 생성 마스크도 같은 경로를 타기 때문입니다.

1. `emacs-anki-io--parse-builtin-cloze`에 역정규화 추가 (결함 1). 이미지 크기를 인자로 받아야 하므로 시그니처 변경 필요 — 호출처는 `--render-card`(`:731`) 한 곳
2. 내장 IO의 `oa` 모드는 **`oi` 키를 생략**하도록 수정하고 `hideinactive`를 제거 (결함 2).
   파서 쪽도 `hideinactive=0` 대신 `oi` 키의 부재로 oa를 판정해야 합니다. **실제 Anki 노트로 왕복 검증 후에** 적용
3. `image-type-available-p` 가드에 `display-graphic-p` 추가 (터미널 원칙)
4. `README.md`에 Image Occlusion 섹션 신설

---

## 불명 / 추가 조사 필요

### 해소된 항목 (외부 1차 출처로 확인 완료)

- IOE 11개 필드 이름·순서, SVG 파일명 규칙 → `config.py` / `ngen.py`로 확인. emacs-anki 구현과 일치.
- IOE 모드 개수 → `ao` / `oa` 2개. `aa`는 v1.3.0-alpha1(2018-06) 폐지. 내장 IO도 2개.
- cloze 키 `oi`의 의미 → `to-cloze.ts`의 `if (occludeInactive) addKeyValue("oi","1")`로 확정.
  **`oi=1` = Hide All, 키 생략 = Hide One.**
- 내장 IO 좌표계 정규화 여부 → `shapes/position.ts` 주석과 번들 `reviewer.js` 양쪽에서 확정.
- 내장 IO의 그룹 표현 → 같은 ordinal을 공유하는 복수 도형이 1카드. 별도 그룹 컨테이너 없음.

### 남은 항목

1. **결함 1·2의 실물 재현 미완.** 코드 독해 기반 판정입니다. 실제 Anki 컬렉션에 노트를 만들어
   `Occlusion` 필드 원문을 읽고 렌더링 결과를 눈으로 확인해야 확정입니다.
   특히 결함 2의 수정은 "`oi` 키를 생략"이 맞는지 왕복 검증 후 적용해야 합니다.
2. **`angle` 인코딩 불일치.** 동봉된 26.8.1 번들은 0~10000 정수, 상류 소스 조사는 도(degree) 서술.
   자동 생성이 회전 도형을 만들지 않으므로 당장 영향은 없으나, 회전 지원 시 재확인 필요.
3. **Anki 23.10 최초 버전의 좌표계.** 26.08과 현재 main은 정규화로 확정됐지만,
   23.10 시점에 달랐는지는 과거 태그 소스 접근 실패로 미확인. 오래된 노트를 읽는 경로가 생기면 문제가 될 수 있습니다.
4. **비전 모델의 그라운딩 정확도 정량 근거 없음.** "LLM은 좌표에 약하다"는 판단은
   일반적으로 알려진 성질에 기댔을 뿐, 모델별 수치를 조사하지 않았습니다.
   이 프로젝트의 실제 이미지(해부도·교재 스크린샷) 10~20장으로
   `ocr+llm` vs `llm` 단독의 IoU를 측정하는 작은 벤치마크가 **설계 확정 전에** 필요합니다.
   이 수치가 뒤집히면 "LLM에게 좌표를 맡기지 말라"는 이 문서의 핵심 권고도 재검토해야 합니다.
5. **`emacs-anki-io-llm-max-image-dimension` 기본값 1568의 근거 미확인.** 프로바이더 문서 확인 필요.
6. **다운스케일 수단 미정.** 이 기계에 ImageMagick이 없고 Anki 번들 파이썬에 Pillow도 없습니다.
   PyQt6 `QImage`가 헤드리스에서 동작하는지(`QT_QPA_PLATFORM=offscreen` 필요 여부) 검증하지 않았습니다.
7. **tesseract 언어팩.** 현재 `eng`만 설치됨. 한국어/일본어 자료에 대한 실효성은 언어팩 설치 후 재평가 필요.
   기울어진 텍스트·세로쓰기는 TSV 출력 구조상 처리 불가.
8. **비동기 진행 중 버퍼 수명.** `url-retrieve` 콜백이 돌아오기 전에 사용자가 버퍼를 죽이거나
   다른 이미지로 옮겨간 경우의 처리 규약을 정하지 않았습니다.
9. **`gptel` 이미지 첨부 API의 안정성** 미조사. 선택적 어댑터로 두는 근거는 "버전 간 변동 이력"이라는
   일반적 인식이며, 구체적 버전별 차이를 확인하지 않았습니다.
10. **내장 IO `text` 도형의 자동 생성 여부.** 본 설계는 `text`를 제외했지만,
    라벨을 마스크 대신 텍스트 주석으로 다는 사용 패턴이 있는지 사용자 확인이 필요합니다.

---

## 출처

### 저장소 내부 (1차)

- `lisp/emacs-anki-image-occlusion.el`, `lisp/emacs-anki-io-editor.el`, `lisp/emacs-anki.el`
- `docs/superpowers/specs/2026-03-26-image-occlusion-design.md`, `docs/superpowers/plans/2026-03-26-image-occlusion.md`
- `test/io-sample.org`, `AGENTS.md`, `README.md`
- `refs/anki-linux/app_packages/_aqt/data/web/js/reviewer.js` — 좌표 변환 함수 `Xt`/`$t`/`Kt`/`Jt`,
  직렬화 `at`, 도형 파서 `Jd`/`Qd`, 각도 인코딩 `kc`/`bc`
- `refs/anki-linux/app_packages/anki/_rsbridge.so` — `data-*` 속성 테이블, `hideinactive` 부재 확인
- `refs/anki-linux/app_packages/anki/image_occlusion_pb2.pyc` — protobuf 메시지 구조

### 외부 (모두 `wiki_fetch`로 위키에 저장)

Anki 상류 소스:
- `rslib/src/image_occlusion/imageocclusion.rs`, `notetype.rs`
- `ts/routes/image-occlusion/add-or-update-note.svelte.ts`
- `ts/routes/image-occlusion/shapes/` — `to-cloze.ts`, `position.ts`, `base.ts`,
  `rectangle.ts`, `ellipse.ts`, `polygon.ts`, `text.ts`
- `ftl/core/notetypes.ftl`
- https://docs.ankiweb.net/editing.html

Image Occlusion Enhanced:
- https://github.com/glutanimate/image-occlusion-enhanced — `config.py`, `ngen.py`, `add.py`, `consts.py`, `CHANGELOG.md`
- GitHub Wiki: Basic Use, Customization (**오래된 문서 — `aa` 모드 서술은 무효**)
- https://forums.ankiweb.net/t/image-occlusion-enhanced-official-support-thread/924
