# Field Notes #010: A Bilingual Lab Log: English Thinking, Polish Steering, and a Small-Sample Tie

> **Scope & Status:** Descriptive, single-lab curiosity log (`2026-10-18` to `2026-12-02`, `v1–v25`, `68` campaigns, `835` workspace transcripts, `627` paired micro-bets, and `1,298` markdown files). Small observational sample (`N = 34` campaigns with both transcripts and bets; `0` randomized trials; `7` internal or stealth campaigns veiled). Public governance snapshots in this repository stop at [`CONSTITUTION_v19.md`](../CONSTITUTION_v19.md).

---

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig_arbor_linguistica_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig_arbor_linguistica_light.svg">
    <img alt="Arbor Linguistica monochrome map across 68 lab campaigns showing Bicodal Polish-surface circles, English-autonomous dashed diamonds, Hybrid split squares, and early pre-transcript roots growing from a 99.9 percent English internal-thinking trunk" src="./assets/fig_arbor_linguistica_light.svg" width="900">
  </picture>
  <br>
  <sub><b>Figure 1 · <code>Arbor Linguistica</code> (<code>v1–v25</code>, <code>N = 68</code> campaigns):</b> Descriptive map of one lab&#39;s logs growing from a <code>99.9%</code> English internal-thinking spine (<code>831 / 832</code> classified transcripts). Solid circles mark Bicodal Polish-surface runs (<code>n = 21</code>); dashed diamonds mark English-autonomous sprints (<code>n = 11</code>, including zero-bet <code>eterna-hard</code>; <code>n = 10</code> with bets); dotted split squares mark Hybrid runs (<code>n = 3</code>); muted nodes mark unattributed campaigns (<code>n = 33</code>: <code>31</code> early pre-transcript entries plus <code>2</code> later campaigns whose multi-campaign threads were excluded). Double halos denote <code>Tier A</code>, full-goal, or merged outcomes; <code>7</code> internal campaigns are veiled. (<a href="./assets/fig_arbor_linguistica_dark.svg">dark</a> · <a href="./assets/fig_arbor_linguistica_light.svg">light</a>)</sub>
</p>

---

## 0. Scope, Glossary, and Small-Sample Limits

Over six weeks of running automated research campaigns, our human operator spoke Polish in interactive sessions while specs, code, and subagent prompts stayed mostly English. Out of curiosity, we parsed our local session transcripts, markdown notes, and micro-bet ledgers to check how the two languages actually behaved inside the logs and whether campaign outcomes differed across language regimes.

Treat every number below as a **small-sample single-lab observation**, with five explicit boundaries:

1. **Non-randomized single-operator sample:** One Polish-speaking operator and one model family produced these `68` campaigns (`34` mapped with both transcripts and resolved bets; subgroup sizes `n = 2, 3, 4, 5, 8, 9, 10, 11, 20, 21`). Deep interactive sessions defaulted to Polish, while automated zero-touch sprints defaulted to English. Language is heavily confounded with human-in-the-loop depth and task selection.
2. **Low statistical power:** With `n = 9` versus `20` campaigns in our main permutation test, `95%` bootstrap confidence intervals on rate metrics span `25` to `50` percentage points. High `p`-values (`0.39` to `0.85`) mean no difference is detectable at this sample size; they cannot prove that language has zero effect.
3. **Reader glossary for lab metrics:** Each campaign logs pre-run `PREDICT -> RESOLVE` micro-bets with an ex-ante probability $p$ scored against a binary outcome $y \in \{0, 1\}$ using Brier squared error $(p - y)^2$ (lower is better). `PROD` counts full wins (`y = 1`) plus `0+P` partial steps (a bet that missed its primary threshold while logging a verified intermediate bound). `Tier A / Full` denotes formally verified, upstream-merged, or full-goal catalog outcomes across workflow iterations `v1–v25`.
4. **Corpus filtering and denominators:** Out of `852` local session logs, `17` unrelated personal chats were excluded, leaving `835` workspace transcripts (`753` zero-human autonomous subagent/worker threads and `82` interactive threads with explicit human messages). Twenty-two multi-campaign threads (`6` dedicated workspace hubs plus `16` threads touching `>= 4` campaigns) were excluded from per-campaign attribution. Of `1,298` markdown files, `1,216` carried enough prose to classify (`82` `UNKNOWN`); of `627` micro-bets, `593` classified (`34` `UNKNOWN`). Thirty-three campaigns (`31` early `v1–v20` entries lacking preserved transcripts plus `2` later campaigns whose transcripts were excluded as multi-campaign threads) appear unattributed in Figure 1.
5. **Classifier note:** Language scoring strips code blocks, URLs, and paths, weights Polish diacritics at `2.0`, Polish stopwords at `1.2`, and English stopwords at `1.0`, and classifies threads using asymmetric thresholds (`PL >= 0.65`, `EN <= 0.15`, `BILINGUAL` between `0.15` and `0.65`). A single Polish paragraph inside an English thread therefore tips it into `BILINGUAL` more easily than the reverse.

---

## 1. The Bicodal Stack: English Core, Polish Human Interface

The cleanest empirical pattern in the logs sits in the linguistic gradient from internal reasoning out to the human interface:

- **Internal `thinking` traces (`832 / 835` classified transcripts):** `831` English (`99.9%`), `1` Bilingual (`0.1%`), and **`0` Polish (`0.0%`)** at the thread level (`3` short threads unclassified).
- **Turn-by-turn brain split (paired non-empty `thinking` + visible reply turns at `min_hits = 3.0`):** Across Polish visible replies with classified thinking (`5,891` turns), **`95.5%` (`5,624 / 5,891`) paired English-only reasoning with a Polish reply (`THINK=EN -> REPLY=PL`)**, `3.1%` (`185`) used Bilingual reasoning, and `1.4%` (`82`) reasoned and replied in Polish (`THINK=PL -> REPLY=PL`), with another `370` short `THINK=UNKNOWN` turns and `475` `THINK=EN -> REPLY=EN` turns. Restricting strictly to pure monolingual `THINK=EN` versus `THINK=PL` yields `98.6%` (`5,624 / 5,706`).
- **Written artifacts (`1,216 / 1,298` classified markdown files + `593 / 627` classified micro-bet rows):** Public solution docs are `100.0%` English (`159 / 159`), micro-bet ledgers are `99.3%` English (`589 / 593`, `4` Bilingual), workspace docs are `99.3%` English (`551 / 555`, `4` Polish), and internal wiki files are `92.4%` English (`464 / 502`, `25` Polish, `13` Bilingual).
- **Inter-agent peer-to-peer messages (`794 / 835` classified threads using `send_message`, `post_message`, `invoke_subagent`, or `swarm`):** `80.6%` English (`640`), `11.0%` Polish (`87`), and `8.4%` Bilingual (`67`).
- **Human steering input (`82` interactive threads; the other `753` workspace threads had `0` human turns):** `42.7%` Polish (`35`), `24.4%` Bilingual (`20`), and `32.9%` English (`27`).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig_bicodal_brain_metrics_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig_bicodal_brain_metrics_light.svg">
    <img alt="Three-panel monochrome chart showing the eight-layer language gradient from 99.9 percent English thinking to 42.7 percent Polish human input, campaign-level permutation tests showing an underpowered tie, and the human-turn workflow confounder scatter plot across 34 mapped campaigns" src="./assets/fig_bicodal_brain_metrics_light.svg" width="900">
  </picture>
  <br>
  <sub><b>Figure 2 · The Bicodal Stack &amp; Confounder Controls:</b> Uses the same pure-monochrome grammar as Figure 1 (hatched / hollow diamond = English; stippled / split square = Bilingual; solid ink / filled circle = Polish). <b>Panel A:</b> Language share across eight layers with classified denominators. <b>Panel B:</b> Campaign-level means, <code>95%</code> bootstrap CIs, and two-sided permutation <code>p</code>-values (<code>n_bets &gt;= 3</code>). <b>Panel C:</b> Explicit human steering turns (log scale) versus campaign <code>PROD</code> across all <code>n = 34</code> mapped campaigns (small vertical jitter <code>&lt;= 2.4 pp</code> at <code>100%</code> separates ties; <code>EN-Autonomous</code> sits strictly inside <code>0–2</code> turns). (<a href="./assets/fig_bicodal_brain_metrics_dark.svg">dark</a> · <a href="./assets/fig_bicodal_brain_metrics_light.svg">light</a>)</sub>
</p>

---

## 2. Campaign Outcomes: A Small-Sample Tie Across Controls

Pooling bets across campaigns hides heavy clustering (`google-quantum-compilation` alone contributes `103` bets and `conway-99-graph` contributes `76`), era differences (early `v1–v20` ledgers predated our `0+P` tag), and workflow depth (`EN-Autonomous` campaigns have a median of `0.0` human turns and a maximum of `2`, while modern `v21–v25` `Bicodal` campaigns have a median of `13.0` human turns).

Evaluating strictly at the **campaign level** across all `34` mapped campaigns with bets gives three comparable descriptive rows:

- **`Bicodal` (`PL-Surface / EN-Think`, `n = 21`, `483` bets):** `13 / 21` (`61.9%`) `Tier A / Full`, mean `WIN = 50.9%`, mean `PROD = 70.5%`, mean `Brier = 0.222`, median `0.17 Mtok/bet`.
- **`EN-Autonomous` (`0–2` human turns, `n = 10`, `55` bets):** `4 / 10` (`40.0%`) `Tier A / Full`, mean `WIN = 50.5%`, mean `PROD = 76.0%`, mean `Brier = 0.203`, median `0.16 Mtok/bet`.
- **`Hybrid / Bilingual` (`n = 3`, `16` bets):** `1 / 3` (`33.3%`) `Tier A / Full` (`minimizer-dna`, merged `#433`), mean `WIN = 43.3%`, mean `PROD = 70.0%`, mean `Brier = 0.328`, median `0.20 Mtok/bet`. Its pooled `0.71 Mtok/bet` average is driven by a single outlier (`formal-quantum-computation`: `1.85 Mtok/bet`); the other two campaigns spent `0.20` (`posebusters-redock`) and `0.15` (`minimizer-dna`) `Mtok/bet`.

Restricting to campaigns with at least `3` bets (`n = 9` `EN-Autonomous`, dropping `2`-bet `stabrank-wave5`, versus `n = 20` `Bicodal`, dropping `2`-bet `dreval-aml`) and running `25,000` two-sided campaign-level permutations yields no statistically detectable gap on any metric:

| Comparison (`n_bets >= 3`) | Metric | Group A (EN) | Group B (PL / Bi) | Two-Sided Perm. `p` |
| :--- | :--- | :---: | :---: | :---: |
| **All Eras** (`EN-Auto` `n=9` vs `Bicodal` `n=20`) | `WIN` rate | `0.451` `[0.20, 0.70]` | `0.484` `[0.36, 0.61]` | **`0.802`** |
| **All Eras** (`EN-Auto` `n=9` vs `Bicodal` `n=20`) | `PROD` rate (`WIN + 0+P`) | `0.734` `[0.54, 0.92]` | `0.690` `[0.55, 0.82]` | **`0.727`** |
| **All Eras** (`EN-Auto` `n=9` vs `Bicodal` `n=20`) | Brier error *(lower = better)* | `0.212` `[0.14, 0.28]` | `0.226` `[0.20, 0.25]` | **`0.689`** |
| **Modern `v21–v25`** (`EN-Auto` `n=8` vs `Bicodal` `n=11`) | `WIN` rate | `0.382` `[0.15, 0.63]` | `0.424` `[0.23, 0.62]` | **`0.797`** |
| **Modern `v21–v25`** (`EN-Auto` `n=8` vs `Bicodal` `n=11`) | `PROD` rate (`WIN + 0+P`) | `0.700` `[0.50, 0.89]` | `0.799` `[0.58, 0.97]` | **`0.528`** |
| **Modern `v21–v25`** (`EN-Auto` `n=8` vs `Bicodal` `n=11`) | Brier error | `0.227` `[0.16, 0.30]` | `0.213` `[0.18, 0.25]` | **`0.729`** |
| **Inter-Agent P2P** (`P2P-EN` `n=19` vs `P2P-PL/Bi` `n=11`) | `WIN` rate | `0.443` `[0.30, 0.60]` | `0.510` `[0.35, 0.68]` | **`0.591`** |
| **Inter-Agent P2P** (`P2P-EN` `n=19` vs `P2P-PL/Bi` `n=11`) | `PROD` rate (`WIN + 0+P`) | `0.752` `[0.61, 0.88]` | `0.656` `[0.51, 0.80]` | **`0.387`** |
| **Inter-Agent P2P** (`P2P-EN` `n=19` vs `P2P-PL/Bi` `n=11`) | Brier error | `0.229` `[0.19, 0.27]` | `0.235` `[0.19, 0.28]` | **`0.846`** |

Stratifying by domain on the same campaign-level means stays equally flat across tiny subgroups: in `Bio / ML` (`n = 10`), `Bicodal` (`n = 5`, `3` `Tier A`) averaged `53.6%` `WIN` and `72.7%` `PROD` versus `EN-Autonomous` (`n = 4`, `2` `Tier A`) at `45.7%` `WIN` and `70.7%` `PROD`; in `Pure Math / Combinatorics` (`n = 14`), `Bicodal` (`n = 10`, `5` `Tier A`) averaged `46.6%` `WIN` and `72.3%` `PROD` versus `EN-Autonomous` (`n = 3`, `1` `Tier A`) at `38.1%` `WIN` and `84.1%` `PROD`; in `Quantum / Crypto` (`n = 8`), `Bicodal` (`n = 5`, `4` `Tier A`) averaged `56.9%` `WIN` and `68.8%` `PROD` versus `EN-Autonomous` (`n = 2`, `1` `Tier A`) at `62.5%` `WIN` and `62.5%` `PROD`. Every subgroup is far too small to declare a domain winner.

---

## 3. Timeline Shift and Autonomous Polish Self-Talk

Plotting all `46` active days (`2026-10-18` to `2026-12-02`) as daily language ribbons alongside each campaign's true earliest log date reveals two concrete behavioral curiosities inside our logs:

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig_arbor_temporis_selftalk_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig_arbor_temporis_selftalk_light.svg">
    <img alt="Chronological monochrome timeline tree across 46 days with campaigns pinned to their exact start dates inside Tier A and Tier B bands, exact WIN, Pareto, and dead-end micro-bars, daily Surface, P2P, and THINK=PL ribbons, and a consistent three-regime descriptive summary" src="./assets/fig_arbor_temporis_selftalk_light.svg" width="900">
  </picture>
  <br>
  <sub><b>Figure 3 · <code>Arbor Temporis</code> (<code>2026-10-18</code> to <code>2026-12-02</code>):</b> Every mapped campaign (<code>n = 34</code>) is pinned to its true earliest log date inside two categorical outcome bands (Upper: <code>Tier A / Full / Merged</code>, <code>n = 18</code>; Lower: <code>Tier B / Active / Parked</code>, <code>n = 16</code>), paired with exact <code>WIN / 0+P / 0</code> micro-bars, autonomous Polish self-talk stars (<code>✦</code>), daily language ribbons, and a consistent three-regime descriptive summary matching Figures 1 and 2. (<a href="./assets/fig_arbor_temporis_selftalk_dark.svg">dark</a> · <a href="./assets/fig_arbor_temporis_selftalk_light.svg">light</a>)</sub>
</p>

1. **The `2026-11-15` P2P bus transition:** Between `Oct 18` and `Nov 11` (`v1–v20`), daily visible output had a median of `98.2%` Polish (`>= 95%` on `19 / 25` days, full range `52.8–100%`), inter-agent P2P traffic frequently used Polish (`45–92` Polish P2P messages on peak days), and **`76` of the lab's `98` total `THINK=PL` internal Polish reasoning turns (`77.6%`) clustered inside the 15-day opening window `Oct 18–Nov 1`**. From `2026-11-15` onward, multi-agent P2P messages flipped predominantly to English (median `92.1%` EN, daily range `70.7–100%`) while human-facing surfaces stayed mostly Polish (median `77.0%` PL, daily range `48.2–100%`).
2. **Autonomous Polish self-talk without a human present:** Even in threads with `0` human messages, or hundreds of wakeup steps after the last human message, Polish occasionally persisted autonomously across four channels:
   - **Internal Polish `thinking` turns (`98` turns across `Oct 18–Dec 2` at `min_hits = 4.0`):** `79` occurred on paired turns with Polish visible prose (`THINK=PL & REPLY=PL`), and `19` occurred on tool-only turns with empty visible text (`82` in Section 1 reflects the slightly looser `min_hits = 3.0` all-dates paired-turn filter). Thirty of those `98` turns sat inside five attributed campaigns (`google-quantum-compilation`: `11`; `ame-states`: `10`, including *"Myślę, jak do tego podejść."*; `fmm-4x4x4`: `5`; `veiled #2`: `3`; `collatz-3x1`: `1`), with the remaining `68` occurring inside multi-campaign hub or unattributed threads.
   - **Zero-human Polish subagents (`5` threads with `0` human turns across `4` campaigns):** Two autonomous dream-worker threads in `hadamard-51` sealed their logs in Polish, alongside single zero-human Polish subagents in `nist-aes-circuits` (auditor), `google-quantum-compilation` (visualizer), and `minimizer-dna` (audit).
   - **Polish agent-written workspace markdown (`4` files out of `599`):** `workspace/flat_poly_geom_swarm/BRIEF.md`, `workspace/flat_poly_geom_swarm_v2/BRIEF_V2.md`, `workspace/eterna_hard/PARK_POSTMORTEM_2026_11_11.md`, and `workspace/erdos_64/PROBLEM_CARD_STAGED.md`.
   - **Long autonomous Polish narration loops:** After just `1` to `6` human turns, agents continued narrating autonomous progress in Polish for hundreds of steps (`eterna100-v2`: `693` autonomous PL turns after `6` human turns; `hadamard-maxdet`: `470` after `5`; `plmfit-cdrh3`: `106` after `1`), alongside long multi-day interactive runs (`google-quantum-compilation`: `743` autonomous PL turns after `228` human turns; `etp-magma-677`: `285` after `28`). Because longer campaigns accumulate more turns by construction, autonomous turn count is strictly a descriptive curiosity and is confounded with campaign duration.
3. **One sequential retry anecdote (`flat-polynomials`, `N = 1`):** On the Littlewood flat-polynomial problem family, Wave 1 (`flat-polynomials-papr`) ran `EN-Autonomous` with `0` human turns (`1/7` full wins, `6/7` `PROD`, parked at a heuristic degree-69 plateau). Wave 2 (`flat-polynomials-v24`, released in [`solutions/littlewood-exact-minima/`](../solutions/littlewood-exact-minima/) and [Field Notes #008](./2026-11-24_field_notes_littlewood_exact_frontier.md)) ran `Bicodal PL/EN` with `19` Polish steering turns and logged `8/8` wins (`Brier = 0.127`). Because Wave 2 carried both `19` additional human steering turns and hindsight from Wave 1's failure, this `N = 1` pair cannot separate language from human intervention or sequential learning; it only illustrates how our operator used Polish during hands-on pivots.

---

## 4. What We Kept in Our Own Lab

Because `N = 34` observational campaigns from one operator support zero universal rules, we treat the habits below strictly as local preferences that fit our own workflow:

1. **Monolingual English for machine-facing artifacts:** Keeping specs, disk ledgers, verification scripts, public docs, and inter-agent P2P briefs (`80.6%` EN) in one technical language avoids translation drift across automated tools and external repositories.
2. **Native Polish for hands-on human steering:** Letting the human operator steer interactively in Polish lowered our own friction during multi-day sessions, while the model continued executing `99.9%` of its internal reasoning in English with no detectable calibration penalty at our sample size.
3. **One convention per thread:** Picking either an English zero-touch sprint or a Polish-steered session up front kept handoff logs simpler to read and debug.

All summary tables and figures were generated directly from our local workspace transcripts, `memory/local_bets/*.tsv` ledgers, and public solution docs; if you track multilingual agentic sessions in your own lab and want to compare observations, open an issue in [`mizopl/we-star`](https://github.com/mizopl/we-star).

---

`https://github.com/mizopl/we-star`

`PS. we* = me + agentic systems (powered by Gemini) we* create`
