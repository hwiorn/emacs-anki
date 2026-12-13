# Two-Stage Level Test Blueprint

Specification for generating diagnostic placement tests and adaptive follow-up study decks in `emacs-anki` Org format.

## Stage 1: Diagnostic Level Test Deck

### 1. Choose a Level Scale

| Domain | Recommended Scale | Tag Convention |
|---|---|---|
| Foreign Languages | CEFR (`A1`, `A2`, `B1`, `B2`, `C1`, `C2`) | `level::A1` .. `level::C2` |
| Programming / Engineering / Academic | 5-Tier Mastery (`1` Foundations → `5` Expert) | `level::1` .. `level::5` |
| Certification / Exam Prep | Official Syllabus Domains + Difficulty (`easy`, `medium`, `hard`) | `level::easy` `topic::<domain>` |

### 2. Question Distribution (Default: 15–20 Cards)

- **Coverage**: 3–4 items per tier across 4–6 core subtopics (`topic::<slug>`).
- **Format mix**:
  - **70% `mchoice`**: Fast, unambiguous discrimination. Always provide 4 plausible choices (`- [x]` / `- [ ]`) with realistic distractors that expose specific misconceptions.
  - **30% `Cloze`**: Active production checks (syntax, key terms, exact usage) placed at tier boundaries where passive recognition overestimates mastery.
- **Deck naming**: `<Domain>::LevelTest::<YYYY-MM>` (or `<Domain>::LevelTest`).
- **Required tags**: `type::diagnostic level::<tier> topic::<subtopic>`.

### 3. Diagnostic File Skeleton

```org
#+TITLE: <Domain> Level Test
#+PROPERTY: ANKI_DECK <Domain>::LevelTest

* Tier 1: Foundations (level::1)

** [L1-Q1] <Concise single-concept question>
:PROPERTIES:
:ANKI_STYLE: mchoice
:ANKI_TAGS: type::diagnostic level::1 topic::<subtopic>
:END:
- [x] <Correct answer>
- [ ] <Plausible distractor targeting misconception A>
- [ ] <Plausible distractor targeting misconception B>
- [ ] <Plausible distractor targeting misconception C>

** [L1-Q2] <Active recall check>
:PROPERTIES:
:ANKI_NOTE_TYPE: Cloze
:ANKI_STYLE: field-headings
:ANKI_TAGS: type::diagnostic level::1 topic::<subtopic>
:END:

*** Text
<Sentence with {{c1::target::short hint}} testing production.>

*** Back Extra
<1-line explanation of why this is correct.>

#+BEGIN_COMMENT
Scoring & Stage 2 Handoff:
1. Run M-x emacs-anki-org-push-buffer and study the LevelTest deck once.
2. Note your accuracy per tier (level::1..5 or A1..C2) and list missed question IDs (e.g., L2-Q3, L3-Q1) or weak topics.
3. Share those results to generate a targeted remediation deck (Stage 2).
#+END_COMMENT
```

---

## Stage 2: Adaptive Remediation Deck

### 1. Estimate Current Level
- **Mastered tier**: >= 80% accuracy on that tier.
- **Working zone (target tier)**: First tier with < 80% accuracy (focus 70% of remediation cards here, 30% reinforcing prerequisite gaps).

### 2. Map Weakness Pattern → Optimal `ANKI_STYLE`

| Weakness Observed in Stage 1 | Recommended `ANKI_STYLE` | Card Design Strategy |
|---|---|---|
| Confused two similar concepts/terms | `mchoice` + `heading-body` (`Basic`) | Contrastive distractors + explicit difference card |
| Recognized option but failed `Cloze` production | `Cloze` (`field-headings`) | Targeted `{{c1::...::hint}}` with short contextual sentence |
| Missed order of steps / lifecycle / hierarchy | `ovcloze` or `overlap` | Numbered list with `:ANKI_OVERLAP_CONTEXT: 1` |
| Missed exact phrasing / idiom / formula / quote | `lpcg` | Line-by-line recall with `:ANKI_AUTHOR:` |
| Needs to retain a grouped checklist / taxonomy | `palace` | 5–7 vivid loci under `:ANKI_STYLE: palace` |
| Visual / spatial / architecture diagram gap | `image-occlusion` | `ao` mode masks over labeled diagram |

### 3. Remediation File Output Rules
- Target deck: `<Domain>::Study::<TargetLevel>`
- Tags: `type::remediation level::<target> topic::<weak-topic>`
- Include a top-level `#+BEGIN_COMMENT` summary with:
  - Estimated level
  - Top 3 weak topics
  - Card count breakdown by style
  - Suggested daily new-card limit (e.g., 10–15/day)
