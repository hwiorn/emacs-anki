# FSRS state in an Anki collection — measured

- 작성일: 2026-09-14
- 방법: 번들 Anki 26.8.1(`refs/anki-linux`)로 FSRS를 켜고 실제로 카드를 답한 뒤
  SQLite를 직접 읽음. 추론이 아니라 관측된 값이다. AnkiWeb 계정은 쓰지 않았다.

## 왜 이걸 먼저 재야 했나

Emacs 백엔드가 학습을 지원하려면 스케줄 결과를 컬렉션에 써야 한다. 그 형식이
Anki와 다르면, Emacs에서 공부한 기록을 Anki가 못 읽거나 다르게 읽는다. 동기화로
서버에 올라가면 다른 기기까지 오염된다. 그래서 "어디에 무엇을" 쓰는지가 설계의
전제다.

## cards.data — FSRS 메모리 상태가 사는 곳

```json
{"pos":1,"s":8.2956,"d":1.0,"dr":0.9,"decay":0.154,"lrt":1789315021}
```

| 키 | 뜻 |
|---|---|
| `pos` | 신규 카드였을 때의 위치 |
| `s` | stability (일 단위) |
| `d` | difficulty (1.0–10.0) |
| `dr` | desired retention (덱 설정값, 기본 0.9) |
| `decay` | FSRS decay 파라미터 |
| `lrt` | 마지막 복습 시각 (epoch 초) |

FSRS를 켜기 전에는 `{}`다. 이 컬럼은 **schema 11에도 있고**, 동기화 와이어의
`CardEntry` 18원소 중 마지막 항목으로 문자열째 오간다.

## 답한 직후의 카드 컬럼

rating은 API에서 0-기반(`AGAIN=0, HARD=1, GOOD=2, EASY=3`)이지만 **저장되는
`revlog.ease`는 1..4**다. 실측:

| 누른 버튼 | revlog.ease | card.type/queue | card.due | card.ivl |
|---|---|---|---|---|
| Again | 1 | 1 / 1 (learn) | epoch 초 | 0 |
| Hard | 2 | 1 / 1 (learn) | epoch 초 | 0 |
| Good | 3 | 2 / 2 (review) | **일 번호** | 일수 |
| Easy | 4 | 2 / 2 (review) | 일 번호 | 일수 |

즉 학습 단계의 카드는 `due`가 **epoch 초**, 복습 카드는 **컬렉션 생성일로부터의
일 번호**다. 같은 컬럼이 큐에 따라 다른 단위를 쓴다 — 이걸 틀리면 카드가 수천 년
뒤에 잡히거나 즉시 잡힌다.

`factor`는 FSRS에서도 카드에 2500이 남아 있었다. FSRS는 ease factor를 쓰지 않는다.

## revlog 행

`ivl`이 하루 미만이면 **음수 초**로 기록된다(실측 `-330`, `-600`). 하루 이상이면
양수 일수(`9`, `10`). `lastIvl`은 직전 값으로 같은 규약을 따른다.

`type`은 0=learn, 1=review, 2=relearn, 3=cram, 4=resched.

**미측정:** FSRS 모드에서 `revlog.factor`에 들어간 값(관측 `100`, `224`, `557`)이
무엇인지 확인하지 못했다. ease factor는 아니다. 이 값을 지어내지 않는다.

## 근거

- `refs/anki-linux/python/bin/python3` + `anki.collection.Collection`
- `col.set_config("fsrs", True)` 후 `col.sched.build_answer` / `answer_card`
- `col.close(downgrade=True)`로 schema 11로 내린 뒤에도 `data` 컬럼은 그대로 남았다


## Checking the scheduler against Anki's (2026-09-14)

With FSRS enabled, one fresh collection per button, reading the stability and
difficulty Anki stored in `cards.data`:

| button | Anki | this backend |
|---|---|---|
| again | s=0.2120 d=6.4130 | s=0.2120 d=6.4133 |
| hard  | s=1.2931 d=5.1120 | s=1.2931 d=5.1122 |
| good  | s=2.3065 d=2.1180 | s=2.3065 d=2.1181 |
| easy  | s=8.2956 d=1.0000 | s=8.2956 d=1.0000 |

Anki rounds what it writes to four significant figures, which is the whole of
the remaining difference. `good` leaves the card in learning on both sides;
only `easy` graduates it.

### The axis that makes the comparison possible

`col.sched.build_answer(rating=N)` takes **N zero-based** -- 0 is Again, and
4 is rejected as an invalid rating -- while `revlog.ease` stores **1 to 4**.
Comparing this backend's `:again` against `build_answer(rating=1)` lines every
row up against its neighbour, and a correct scheduler then looks exactly one
button wrong: Anki's row for `hard` matches this backend's row for `good`, and
so on down the table. The mismatch is convincing, which is what makes it
worth writing down.

### Fuzz is the only difference left

Six fresh cards answered `easy`, all with stability 8.2956, were given
intervals of 7, 9, 6, 9, 7 and 8 days. Anki spreads an interval by a random
few percent so that cards learned together do not come back together.

This backend does not, and `:enable-fuzzing-p nil` says so where it is
switched off: a scheduler whose answer changes between identical runs cannot
be compared against Anki's at all. Its 8 days is `round(8.2956)`, the centre
of what Anki drew. The spreading is a nicety; agreeing with Anki about when
the card is actually due is not.
