# Field Notes #012: Seven Biomedical Pre-Flight Stops and Six Harness Traps

> **Scope & Limitations First:** Negative-result log from eight local CPU pre-flight checks (`10–38` minutes each; `0` GPU runs or releases promoted) across seven biomedical targets run on `2026-12-26`. Short triage checks carry real false-negative risk: fixed headroom or exposure cutoffs and small single-nucleus donor cohorts (`n = 6` vs. `6`) can miss weak or chronic biological effects. Every outcome below is a stop-compute decision, not a definitive refutation of the underlying biology, and none of these checks constitute clinical guidance.

---

## 0. Engineering Summary and Seven Stopped Targets

**TL;DR for AI and Agent-Harness Builders:** Running automated checks across public biological APIs, 3D protein files, and genomic models exposed six concrete traps: (1) **silent proxy substitution** in fetched 3D structures, (2) **survivorship-bias web APIs** that mask `p >= 0.05` rows to `null`, (3) **cell-composition confounding and mixed-tissue study containers**, (4) **out-of-distribution blind spots** in high-discrimination genomic AI models, (5) **uncalibrated fast docking scorers**, and (6) **missing physical-scale and baseline-headroom checks**.

Because biological failure modes look jargon-heavy while their script-breaking mechanics are straightforward, each trap below starts in plain language with a deterministic gate; all database accessions, coordinates, covariates, and exact statistics sit inside collapsible **Expert explanation** dropdowns, backed by a machine-readable JSON fixture and a zero-dependency verifier in [Section 2](#2-sentinel-index-and-reusable-ci-pack).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig_bio_preflight_traps_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig_bio_preflight_traps_light.svg">
    <img alt="Two-panel pure-monochrome diagram showing the biomedical pre-flight sieve across 7 targets ending in 0 GPU promotions alongside six concrete sentinel signals covering PDB 9ZMO, FinnGen R12 truncation, GSE153960 fibroblast confounding, AlphaGenome 2 UNC13A blind spot, SARM1 7NAL docking failure, and exposure/baseline bounds" src="./assets/fig_bio_preflight_traps_light.svg" width="900">
  </picture>
  <br>
  <sub><b>Figure 1 · Biomedical Pre-Flight Sieve &amp; Six Sentinel Signals (<code>2026-12-26</code>):</b> <b>Panel A:</b> Attrition across <code>7</code> audited targets (<code>8</code> local CPU checks, <code>10–38</code> min each) along execution order <code>M1 -&gt; [1, 2, 3b] -&gt; [3a, 4, 5, 6] -&gt; M2</code>, ending in <code>0 / 7</code> GPU runs promoted. <b>Panel B:</b> Six concrete sentinel signals encoded in <code>2026-12-26_bio_preflight_sentinels.json</code>. (<a href="./assets/fig_bio_preflight_traps_dark.svg">dark</a> · <a href="./assets/fig_bio_preflight_traps_light.svg">light</a>)</sub>
</p>

On `2026-12-26`, `we*` stopped `7 / 7` targets before launching multi-day compute using six automated traps (`Trap 1–6`) and two manual scoping checks (`M1–M2`; Target #3 triggered one intermediate single-cell follow-up before stopping):

| # | Target Checked | Checks | Outcome | Why We Stopped (1-Line Summary) | Caught By |
| :---: | :--- | :---: | :---: | :--- | :---: |
| 1 | Therapeutic mRNA stability optimization | `1` | Stop | Standard sequence-folding plus greedy motif repair and local polish came within `3.94%` mean relative score of a heavier beam-search solver (`0.00%` gap on the main benchmark protein). | Trap 6b |
| 2 | Spatial RNA imaging barcode layouts | `1` | Stop | Weight-4 barcode sizes are mathematically exact across `14–32` rounds (weight-5/6 bounds are too tight to save `>= 2` rounds), and co-expression optimization increased error (`+0.02%` to `+0.11%`) over simple expression-weighted balancing. | Trap 6b |
| 3 | Skin/fungal compound hypotheses in ALS (amyotrophic lateral sclerosis) | `2` | Follow-up -> Stop | Spinal cord gene spikes vanished after adjusting for blood-vessel/lining fibroblasts (`86%–106%` absorbed), 3D docking failed matched decoys on `TDP-43` (and on `SARM1` in Target #4), and upper-bound inhaled doses sat `429×–4,720×` below acute insect neurotoxicity. | Traps 3a, 5b, 6a |
| 4 | Open small-molecule leads on two ALS protein targets | `1` | Stop | The only high-resolution crystal structure for target #1 was an engineered cousin-protein stand-in (`27.3%` match); target #2's main inhibitor class showed paradoxical low-dose activation in four papers, fast docking failed its natural ligand, and alternative sites had `0` open potency data. | Traps 1, 5a, M1 |
| 5 | Non-coding ALS variants with an off-the-shelf genomic AI model | `1` | Stop | Precomputed splicing scores reached near-perfect separation (`0.9997` area under the ROC curve, `AUROC`) on standard clinical variants, yet off-the-shelf inference missed a common ALS risk variant active only when a protective protein fails; older tools already flagged all `6/6` head-to-head tested uncertain splicing variants, and a preprint showed the fine-tuning fix in October 2026. | Traps 4a, 4b, M1 |
| 6 | Genetic causality tests for metabolism, mosquito-bite traits, Lyme disease, and skin cells in ALS | `1` | Stop | Genetic causality tests showed a precise null for metabolic rate (odds ratio `0.997`) and no significant signal for Lyme or mosquito traits (all corrected `p >= 0.639`), skin-cell panels were null, and an early apparent hit proved to be a silent API filter. | Traps 2, 3b |
| 7 | Loss of one ALS RNA-binding protein vs. lipid/cell-death and blood-vessel barrier genes | `1` | Stop | The `28` lipid/cell-death genes showed no more RNA-cutting errors than length-matched random genes (`p = 0.77`; barrier genes `0/9`), and small non-pathology genetic ALS/dementia comparators (`n = 6` donors each) showed equal or `2×–5×` larger shifts. | M2 |

<details>
<summary>Expert supplement: quantitative details for targets not expanded in Section 1 (mRNA, MERFISH, SARM1 class liability, forward MR, TDP-43)</summary>

- **Target #1 (Therapeutic mRNA, `ViennaRNA 2.8.0`):** Five conditions across three proteins (`Q9HD15_CDS`, `RBD_CDS`, `eGFP_CDS`, `RBD_BNT5UTR`, `eGFP_BNT5UTR`). Codon-lattice dynamic programming (`DP`) with `5'`-openness penalty plus greedy post-hoc motif repair and `250`-step local polish left `3.94%` mean relative average unpaired probability (`AUP`) headroom (`0.00%` on `eGFP`) versus motif-constrained Aho-Corasick × codon-lattice beam DP (`beam = 400`), with no clean Pareto dominance over `5'` openness or codon adaptation index (`CAI`).
- **Target #2 (`MERFISH` codebooks):** Maximum constant-weight code size `A(n, 4, 4)` (length `n`, minimum Hamming distance `4`, weight `4`) is exact for `n = 14..32`, while `w = 5, 6` already reach `86%–100%` of the Johnson upper bound (far short of the `1.35×–1.85×` jump needed to save `>= 2` imaging rounds). Across `Allen Brain` (`26,217×500`, `L = 25/w = 4`, `L = 20/w = 5`) and `PBMC3k` (`1,000`-gene, `L = 31/w = 4`, `L = 24/w = 5`) under realistic merge-reject decoding, collision-minimizing quadratic assignment (`QAP`) gave `+0.02%` to `+0.11%` higher error than expression-weighted bulk bit balancing (and an idealized flat per-cell round-load reference still increased error by `+0.03%` to `+0.23%` due to self-exclusion; maximizing co-expression overlap cut error `<= 0.54%–0.90%` while more than doubling peak single-round spot counts).
- **Target #3 (Xenobiotic bulk & docking checks beyond Trap 3/6):** Antifungal C-type lectin panel in [`GSE153960`](https://www.ncbi.nlm.nih.gov/geo/query/acc.cgi?acc=GSE153960) / [`GSE67196`](https://www.ncbi.nlm.nih.gov/geo/query/acc.cgi?acc=GSE67196) (`Hedges' g = +1.16`) attenuated `95.8%` onto generic gliosis (`p = 0.757`). Molecular docking passed matched decoys on human aryl hydrocarbon receptor `AhR` ([`PDB 7ZUB`](https://www.rcsb.org/structure/7ZUB), `RMSD = 0.45 Å, p = 0.00032`) but failed on `TDP-43` ([`4BS2`](https://www.rcsb.org/structure/4BS2)/[`2N3X`](https://www.rcsb.org/structure/2N3X), `p >= 0.995`).
- **Target #4 (`SARM1` class liability beyond Trap 1/5):** Four `2025–2026` papers report paradoxical subinhibitory activation for orthosteric `SARM1` base-exchange inhibitors (`BEXi`, [`PDB 7LD0`](https://www.rcsb.org/structure/7LD0); DOIs in Section 3), while alternative allosteric armadillo-repeat (`ARM`) inhibitors have `0` open quantitative `IC50`/`Kd`/`Ki` series in `ChEMBL`.
- **Target #6 (Forward two-sample Mendelian randomization & primary skin fibroblasts):** Using [`GCST90027164`](https://www.ebi.ac.uk/gwas/studies/GCST90027164) (`27,205` EUR ALS cases vs. `110,881` controls; [manifest](assets/2026-12-26_audit_manifests/als_mr_instruments_and_finngen_audit.json)), `Pan-UKB 2025` basal metabolic rate (`BMR`, `527` SNPs, `OR = 0.997 [0.979, 1.016], p = 0.786`) gave a high-precision null; `Jones 2017` mosquito-bite traits (`5/5` FDR `>= 0.639`, [`PMID 28199695`](https://pubmed.ncbi.nlm.nih.gov/28199695/)) and Lyme GWAS (`FinnGen R12` `k = 1` SNP `rs2232950`, `OR = 1.014 [0.820, 1.254], p = 0.897, FDR = 0.954`; `Strausz 2024` `k = 3`, `OR = 0.665 [0.394, 1.123], p = 0.127, FDR = 0.639`, [`PMID 38503741`](https://pubmed.ncbi.nlm.nih.gov/38503741/)) showed no significant causal signal. Primary skin fibroblasts ([`GSE233881`](https://www.ncbi.nlm.nih.gov/geo/query/acc.cgi?acc=GSE233881), [`GSE56504`](https://www.ncbi.nlm.nih.gov/geo/query/acc.cgi?acc=GSE56504), after rejecting `iPSC` cohort [`GSE64583`](https://www.ncbi.nlm.nih.gov/geo/query/acc.cgi?acc=GSE64583) at ingestion) were null after FDR (`>= 0.529`).
- **Target #7 (`TDP-43` depletion vs. polyunsaturated fatty acid / ferroptosis & neurovascular unit bridge):** Across [`GSE126543`](https://www.ncbi.nlm.nih.gov/geo/query/acc.cgi?acc=GSE126543), `ENCODE eCLIP`, `10` in-vitro `TDP-43` knockdowns, and [`GSE153960`](https://www.ncbi.nlm.nih.gov/geo/query/acc.cgi?acc=GSE153960) ([manifest](assets/2026-12-26_audit_manifests/tdp43_pufa_nvu_gene_panel_grch38.tsv)), `0/28` lipid/ferroptosis genes and `0/9` barrier genes showed reproducible (`>= 3/10` knockdowns) or human-CNS-replicated `TDP-43` cryptic splicing or alternative polyadenylation (`APA`) above length- and expression-matched background (`4/28` in `>= 1/10` knockdowns vs. `11/60 = 18.3%` random controls, `p = 0.77`; barrier `0/9, p = 0.34`). Genetic non-`TDP-43` `SOD1`/`FUS` ALS spinal donors (`n = 6`, plus tau-positive frontotemporal lobar degeneration, `FTLD-TAU`, frontal cortex, `n = 6`) showed equal or `2×–5×` larger shifts across most affected panel genes.

</details>

---

## 1. Six Traps That Almost Fooled Our Scripts

### Trap 1: The Look-Alike Stand-In (Silent Proxy Substitution in 3D Files)
Some large human proteins are too flexible to resolve cleanly at atomic detail. Structural biologists legitimately work around that by editing a few positions in a sturdy cousin protein to build a stand-in, depositing it in the public structure database with a title and paper describing the target (even though the database protein ID maps to the cousin). An automated pipeline fetching the newest high-resolution file by keyword starts fitting molecules into a pocket that belongs mostly to the cousin protein, with half the lining changed and an electrical charge reversed.

**Gate (`Trap 1`):**
- *Assert:* (a) The structure's database protein ID matches the canonical human target, or `>= 85%` of residues within `6.0` Angstroms of the bound ligand match the canonical human sequence; (b) `0` opposite-sign electrical charge flips occur inside `6.0` Angstroms (enforced globally, including engineered mutants); (c) in X-ray crystal files, atomic-uncertainty scores (`B-factors`) at key pocket or covalent-attachment atoms stay `<= 2×` the protein median (deferring to map resolution or confidence scores for cryo-EM and predicted models).
- *Action:* Fail (a) or (b) -> emit `SURROGATE_TARGET_MISMATCH` and halt docking/free-energy runs. Fail (c) -> emit `LOCAL_POCKET_DISORDER_WARN` and require flexible simulation instead of rigid docking.

<details>
<summary>Expert explanation & live 4-line check: PDB 9ZMO (PIP4K2A6mut surrogate vs. wild-type human PIKfyve)</summary>

Wild-type human `PIKfyve` ([`UniProt Q9Y2I7`](https://www.uniprot.org/uniprotkb/Q9Y2I7)) has only a `6.60 Å` cryo-EM map ([`7K2V`](https://www.rcsb.org/structure/7K2V)), so structural biologists legitimately engineered a six-mutation `PIP4K2A` surrogate (`PIP4K2A6mut`, [`UniProt P48426`](https://www.uniprot.org/uniprotkb/P48426)) to obtain the `3.08 Å` covalent `DUN'058` (ligand `A1C3F`) crystal structure [`PDB 9ZMO`](https://www.rcsb.org/structure/9ZMO) (released `2026-11-18`, [`doi:10.1021/acschembio.6c00795`](https://pubmed.ncbi.nlm.nih.gov/42993808/)). Treating `9ZMO` as wild-type `PIKfyve` misses that `9ZMO` is `97.4%` identical to `PIP4K2A` and `27.3%` identical to human `PIKfyve`. Inside `6.0 Å` of `A1C3F`, only `13 / 26` (`50.0%`) aligned residues match AlphaFold `PIKfyve` (versus `21 / 27`, `77.8%`, for `PIP4K2A`), including a `+1` to `-1` charge inversion at the hinge (`R197` vs. `E1938` at `3.74 Å`), while the engineered covalent cysteine (`C229`, mean `B-factor = 160–214 Å²`) sits `12.69 Å` from AlphaFold `PIKfyve C1970`.

```bash
curl -s "https://data.rcsb.org/rest/v1/core/polymer_entity/9ZMO/1" | python3 -c '
import sys, json; d = json.load(sys.stdin)
print(d["rcsb_polymer_entity"]["pdbx_description"], d["rcsb_polymer_entity_container_identifiers"]["uniprot_ids"])
'
# Output: Phosphatidylinositol 5-phosphate 4-kinase type-2 alpha ['P48426']  (target PIKfyve is Q9Y2I7)
```

</details>

### Trap 2: The API That Hides Boring Results (Silent Survivorship Filtering)
Some public web APIs save bandwidth by returning statistics only for rows crossing a cutoff (`p-value < 0.05`) and silently replacing every non-significant row with `null`. When a script drops `null` rows as missing data and averages whatever survives, it pools selection noise. In our test, that single silent filter made unrelated conditions (including acute appendicitis) look like strong genetic links.

**Gate (`Trap 2`):**
- *Assert:* (a) **API contract:** fail if a batch has `>= 20` rows, `null_rate >= 10%`, and `max(non_null_p) <= 0.05` (or if a known non-significant row with `p > 0.50` returns `null`); (b) **Canary check:** through the exact same wrapper, a well-powered positive-control trait passes its expected direction and nominal significance (`p < 0.05`), and `>= 2` unrelated negative-control traits stay above multiple-testing bounds (false-discovery rate `>= 0.05`).
- *Action:* Fail (a) -> emit `SILENT_API_TRUNCATION` and require full bulk summary files. Fail (b) -> emit `CANARY_CONTROL_FAIL` and quarantine the wrapper.

<details>
<summary>Expert explanation & live 4-line check: FinnGen R12 /api/variant/ p &lt; 0.05 masking and appendicitis canary</summary>

The public `r12.finngen.fi/api/variant/<chr:pos:ref:alt>` phenome-wide association study (`PheWAS`) endpoint returns `beta`, `sebeta`, and `pval` only for phenotypes with `p < 0.05`, masking all `p >= 0.05` rows to `null`. Dropping `null` rows and pooling survivors produced spurious reverse Mendelian randomization hits on seborrheic dermatitis (`L12_SEBORRHOEIC`, `OR = 2.365, p = 5.29e-4`) and other traits. A blind negative-control phenotype (`K11_APPENDACUT`, acute appendicitis) run through the identical wrapper also fired (`OR = 1.389, p = 2.60e-3`). Proper reverse Mendelian randomization on `FinnGen R12` requires downloading the full untruncated Google Cloud Storage (`.gz`) summary-statistic files; as an interim unbiased sanity count across all `11` clumped credible-set ALS instruments ([manifest](assets/2026-12-26_audit_manifests/als_mr_instruments_and_finngen_audit.json)), `Binomial(11, 0.05)` yielded `5 / 11` hits on `G6_ALS` (`p = 0.0001`), `1 / 11` on `AB1_LYME` (`p = 0.431`), `2 / 11` on `K11_APPENDACUT` (`p = 0.102`), and `0 / 11` on `H7_MYOPIA` (`p = 1.0`). In our forward pipeline, the `LDL-C` positive control gave inverse-variance weighted (`IVW`) `OR = 1.072, p = 0.014` (heavily leveraged by `APOE rs7412`, dropping to `OR = 1.042, p = 0.231` excluding `APOE`).

```bash
curl -s "https://r12.finngen.fi/api/variant/9:27551042:C:T" | python3 -c '
import sys, json; res = json.load(sys.stdin)["results"]
nn = [r["pval"] for r in res if r.get("pval") is not None]
print(f"total={len(res)} non_null={len(nn)} null={len(res)-len(nn)} max_non_null_p={max(nn):.4f}")
'
# Output: total=2470 non_null=174 null=2296 max_non_null_p=0.0496
```

</details>

### Trap 3: The Blender Effect and Mixed-Tissue Study Containers
Whole-tissue datasets grind up a biopsy and average every cell type together, like measuring a smoothie without knowing whether the ingredient ratios shifted. If disease alters the share of blood-vessel or lining cells while neurons die, genes abundant in those lining cells spike in the tissue average even when individual cells are unchanged or drop (Simpson's paradox). Public data portals also routinely bundle multiple tissue types or lab-reprogrammed stem-cell clones under one study title, so filtering by study title silently mixes incompatible cohorts.

**Gate (`Trap 3`):**
- *3a (Composition shift):* For any whole-tissue hit, re-fit with proportion covariates for **non-target cell compartments** (leaving out the hypothesized cell type to avoid masking genuine immune or connective-tissue gene activation) and check compartment localization in single-cell data while respecting small-`n` power limits. *Assert:* whole-tissue effect retains `>= 50%` of its magnitude and stays `p < 0.05` after non-target adjustment. *Action:* Emit `COMPOSITION_CONFOUNDED` and stop.
- *3b (Per-sample metadata):* Parse per-sample `tissue`, `cell_type`, and `culture` fields alongside molecular lineage and sex markers, ignoring dataset titles. *Assert:* `100%` of retained rows match an explicit allowlist. *Action:* Quarantine non-matching rows with `METADATA_SCHEMA_MISMATCH`.

<details>
<summary>Expert explanation: GSE153960 bulk spinal cord vs. Brain 2026 awaf426 single-nucleus pseudobulk and mixed GEO series</summary>

In lumbar spinal cord bulk RNA-seq (`140` ALS vs. `43` controls within the `1,641`-sample [`GSE153960`](https://www.ncbi.nlm.nih.gov/geo/query/acc.cgi?acc=GSE153960) cohort), `CYP1B1` (`+1.33, p = 4.2e-8`) and `AHR` (`+0.88, p = 8.8e-8`) survived adjustment for sequencing platform, generic microgliosis, endothelial markers, housekeeping genes, and hypoxia. Checking donor-level pseudobulk across `138,294` single nuclei (*Brain* 2026 [`awaf426`](https://pubmed.ncbi.nlm.nih.gov/41218062/), `n = 6` sporadic ALS vs. `6` control donors; `62,711` lumbar spinal cord + `75,583` motor cortex) showed that `CYP1B1` and `ADH1B` sit `100×–200×` higher in perivascular and meningeal fibroblasts than in lumbar spinal cord neurons or glia (with fibroblast `CYP1B1` unchanged within fibroblasts: `8.43` vs. `8.24, p = 0.97`). Adding a five-gene fibroblast module (`COL1A1, COL1A2, COL3A1, DCN, LUM`) attenuated spinal `CYP1B1` by `86.2%` in lumbar (`p = 0.157`) and `105.6%` in cervical cord (`p = 0.705`), while spinal pericyte `CYP1B1` (`200` pericyte nuclei across `n = 6` vs. `6` donors) moved in the opposite direction (`-4.14 log2CPM` covariate-adjusted, `-4.64` raw, covariate-adjusted nominal `p = 0.013`). Per-sample GEO checks also caught that [`GSE64583`](https://www.ncbi.nlm.nih.gov/geo/query/acc.cgi?acc=GSE64583) contained reprogrammed `iPSC` clones (`mTeSR-1`) instead of primary fibroblasts, and that [`GSE56504`](https://www.ncbi.nlm.nih.gov/geo/query/acc.cgi?acc=GSE56504) is a mixed-tissue series whose `mtSOD1` (`n = 4`) and `mtTARDBP` (`n = 3`) rows are fibroblasts instead of laser-captured motor neurons.

</details>

### Trap 4: The Healthy-Only Blind Spot (Distribution Shift in Genomic AI Models)
A sequence-to-function AI model can separate standard clinical benchmark variants with near-perfect discrimination and still miss a well-known disease risk variant. That failure happens when a variant disrupts RNA cutting only *after* a protective cellular protein breaks down in sick tissue. Because the model learned from healthy tissue where that safeguard is intact, the site looks silent in training data and off-the-shelf inference predicts near-zero impact. Even where a new model flags an uncertain variant, simpler legacy tools often already flagged the same top candidates.

**Gate (`Trap 4`):**
- *4a (Disease-state canary):* When scanning state-conditional variants with an off-the-shelf model, score at least `1` known disease-state positive control alongside baseline healthy-state controls. *Assert:* `abs(score)` for the disease-state positive exceeds non-risk variants at the same genomic site and sits above the `95th` percentile of benign controls. *Action:* Emit `OOD_REGIME_BLIND_SPOT` and halt zero-shot scanning.
- *4b (Marginal lift over baselines):* Compare the model's calibrated top-`K` flagged candidates against existing standard baselines. *Assert:* the model surfaces net-new calibrated candidates not already flagged by simpler tools (`net_new_fraction > 0`). *Action:* Emit `BASELINE_SATURATED` and stop.

<details>
<summary>Expert explanation: AlphaGenome Atlas AVI vs. zero-shot AlphaGenome 2 on UNC13A and SpliceAI/Pangolin saturation</summary>

Across `256` labeled GRCh38 `ClinVar` variants (`46` pathogenic/likely pathogenic vs. `210` benign/likely benign, alongside `98` variants of uncertain significance (`VUS`) across ALS-associated genes; [manifest](assets/2026-12-26_audit_manifests/clinvar_als_354_variants_grch38.tsv)), the precomputed AlphaGenome Atlas Variant Impact (`AVI`) pure-splicing component separated the hard non-canonical constitutive splice subset (`7` pathogenic vs. `126` near-splice or synonymous benign) at `AUROC = 0.9989` (`7 / 7` at `FPR <= 5%`; composite `AVI AUROC = 0.9955`; all `46` vs. `210` `AUROC = 0.9997`). On live `AlphaGenome 2` (`alphagenome 2.1.0`, [`doi:10.1038/s41586-025-10014-0`](https://pubmed.ncbi.nlm.nih.gov/41606153/)) human motor-neuron (`CL:0000100`) tracks, however, the established `TDP-43`-depletion-conditional cryptic-exon GWAS risk variants `UNC13A rs12973192` (`C>G`) and `rs12608932` (`A>C`) scored near zero (splice-junction delta `0.077` and `0.060`, below the non-risk allele `C>T = 0.116`) because normal `TDP-43`-replete training tissue represses `UNC13A` baseline reference splice-site usage to `0.0005`. (`STMN2` cryptic exon `2a` was detectable only because its normal basal usage is roughly `90×` higher, `0.035–0.046`.) Meanwhile, `SpliceAI` and `Pangolin` already flagged `6 / 6` of the head-to-head tested non-canonical `ClinVar` splicing VUS (`h2h_role == VUS` in the manifest), which remain VUS because American College of Medical Genetics (`ACMG`) reclassification requires experimental RNA evidence (`PS3`) or segregation (`PP1`), not another *in silico* score (`PP3`). Martin-Linares et al. (`bioRxiv` preprint, `2026-10-09`, [`doi:10.64898/2026.10.07.757366`](https://doi.org/10.64898/2026.10.07.757366)) had already demonstrated frozen `AlphaGenome` failure and fine-tuned `OpenSpliceAI` discovery on `TDP-43` cryptic exons.

</details>

### Trap 5: Uncalibrated Fast Scorers (Why Flat Molecules Beat Real Charged Partners)
Fast empirical docking scorers like `AutoDock Vina` omit explicit partial electrical charges and water interactions to evaluate thousands of compounds quickly. Inside a pocket that grips its natural charged partner with tight electrostatic bridges, a charge-blind scorer loses accuracy: it cannot put the known natural molecule back into its measured 3D crystal position, and it rewards flat, uncharged compounds simply because they pack snugly against the walls. Without calibrating the scorer first, an automated screen chases geometric artifacts.

**Gate (`Trap 5`):**
- *5a (Scorer self-calibration):* For non-covalent complexes, re-dock the pocket's known natural partner (retaining conserved structural waters) and score it against `>= 20` decoy molecules matched by molecular weight, oil-vs-water solubility, and formal electrical charge. *Assert:* symmetry-corrected pose distance `RMSD < 2.0` Angstroms AND the natural partner ranks in the top `10%` of matched decoys. *Action:* Emit `SCORER_UNCALIBRATED` and quarantine **that rigid/charge-blind scoring protocol** on the pocket (escalate to electrostatics-aware physics or joint 3D structure prediction instead of assuming the pocket is undruggable).
- *5b (Candidate decoy check):* Score every candidate molecule against the same property-matched decoy panel. *Assert:* candidates beat the `95th` percentile of matched decoys before expensive simulations. *Action:* Reject below-threshold hits as `DECOY_INDISTINGUISHABLE`.

<details>
<summary>Expert explanation: SARM1 ARM domain (PDB 7NAL), Vina failure on NMN, and AMBER ff14SB / OBC2 GBSA decoy audit</summary>

On the `SARM1` autoinhibitory armadillo-repeat (`ARM`) domain ([`PDB 7NAL`](https://www.rcsb.org/structure/7NAL)), `AutoDock Vina v1.2.5` ranked the neutral planar indole `pityriacitrin` (`-10.07 kcal/mol`, `#4 / 35` overall and `#1` among neutral indoles/MW-decoys) ahead of the native phosphorylated partner nicotinamide mononucleotide (zwitterionic `NMN`, net formal charge `q = -1`, `-8.68 kcal/mol`, `#18 / 35`). Checking the native co-ligand revealed that `Vina` failed `NMN` re-docking (`RMSD = 3.61 Å`, `0 / 20` modes below `2.95 Å`) because it omits partial charges needed for the phosphate salt-bridge triad (`ARG110` `2.61 Å`, `LYS193` `2.99 Å`, `ARG157` `3.43 Å`). Rescoring `35` unique ligands ([manifest](assets/2026-12-26_audit_manifests/sarm1_7nal_35_unique_ligands_docking_gbsa.tsv); deduplicated from an initial `36`-row run containing one duplicate chrysene SMILES) with `OpenMM 8.6.1` (`AMBER ff14SB` + `RDKit 2026.9.1` `MMFF94` + `OBC2 GBSA` implicit solvent) showed two lessons. First, rigid-backbone `OBC2 GBSA` still gave unfavorable energies for zwitterionic `NMN` (`+14.85` best docked mode, `+36.6` crystal pose, `+50.6 kcal/mol` top-1 Vina) and failed to separate `NMN` (`q = -1`) from `q = -2` phosphorylated decoys (`UMP +7.59`, `G6P +9.1`), confirming the rigid implicit-solvent protocol cannot validate phosphorylated binders here. Second, `pityriacitrin` dropped to `#13 / 35` overall (beaten by seven MW-matched neutral decoys/controls and `12` `q = 0` ligands overall), and `1-octen-3-ol` scored worse than all `4` `C8`/aliphatic controls (`-1.76` vs. `-5.58` to `-9.45 kcal/mol`, `z = 3.7–4.3`).

</details>

### Trap 6: Skipping Scale and Baseline-Headroom Checks
Without an upfront bound check, automated scripts readily spend compute modeling chemical exposures that five lines of emission-vs-dilution math place hundreds of times below active limits, or engineering heavy solvers when a `20`-line baseline already leaves `< 4%` relative headroom (or beats the complex method under realistic decoding).

**Gate (`Trap 6`):**
- *6a (Physical-scale bound):* Compute a `5`-line upper-bound exposure (emission/intake rate divided by dilution/clearance volume) against the lowest mechanistically relevant active or toxic threshold, checking bioaccumulation half-life and reactive metabolites. *Assert:* upper-bound exposure reaches `>= 10%` of the threshold (or a documented accumulation mechanism bridges the gap). *Action:* Emit `BELOW_PHYSICAL_SCALE` and stop.
- *6b (Simple-baseline headroom):* Run a `20`-line simplest baseline on the exact evaluation metric before building a heavy solver. *Assert:* remaining relative headroom `>= 5%` (subject to a meaningful absolute error floor). *Action:* Emit `INSUFFICIENT_HEADROOM` and stop.

<details>
<summary>Expert explanation: 1-octen-3-ol inhalation mass balance, MERFISH bit balancing, and mRNA ViennaRNA headroom</summary>

Even assuming `100%` pillowcase inhalation capture during sleep (`Q = 0.36 m³/h`), cutaneous `1-octen-3-ol` emission (`0.2–2.2 µg/h`) yields `0.11–1.17 ppb`: `429×–4,720×` below the `0.5 ppm` acute *Drosophila* neurotoxicity threshold ([`PMID 24218591`](https://pubmed.ncbi.nlm.nih.gov/24218591/)), `1,636×–18,000×` below the `10 mg/m³` acute 2 h human chamber irritation threshold (`Wålinder et al. 2008`, [`PMID 18706986`](https://pubmed.ncbi.nlm.nih.gov/18706986/)), and at or below the `1–14 ppb` human odor threshold (chronic sub-ppb effects of the oxidized reactive metabolite `1-octen-3-one` remain unmeasured experimentally). Combinatorial headroom numbers for `MERFISH` and therapeutic `mRNA` are itemized in the Section 0 expert supplement above.

</details>

### Two Manual Scoping Checks That Also Stopped Runs (`M1`, `M2`)
Alongside automated Traps `1–6` (run in order: `M1 -> Ingestion/Contract Gates [1, 2, 3b] -> Calibration/Baseline Gates [3a, 4, 5, 6] -> M2`), two manual checks halted runs that automated data gates alone would miss:
- **`M1` (Last-18-months literature and class-liability check):** Search recent papers, preprints, halted clinical trials, and chemistry databases for published fixes (e.g., the October 2026 fine-tuning preprint on Target #5), regulatory bottlenecks (e.g., clinical variant reclassification blocked on wet-lab RNA evidence), or known drug-class liabilities (Target #4).
- **`M2` (Mechanism-specificity comparator check):** Where alternative genetic forms of the same disease lack the hypothesized protein pathology (such as `SOD1`/`FUS` ALS or tau-positive dementia alongside `TDP-43`-positive ALS), compare **effect sizes** (not raw p-values, given small comparator `n`) at the **exact mechanistic readout** (for example, aberrant RNA-cutting / cryptic splice junctions instead of bulk neuronal gene counts, which drop across all motor-neuron diseases).

---

## 2. Sentinel Index and Reusable CI Pack

All six automated gates and both manual checks are encoded in a uniform machine-readable JSON fixture ([`assets/2026-12-26_bio_preflight_sentinels.json`](assets/2026-12-26_bio_preflight_sentinels.json)) paired with a zero-dependency Python verifier ([`assets/check_bio_preflight_sentinels.py`](assets/check_bio_preflight_sentinels.py)):

```bash
python3 assets/check_bio_preflight_sentinels.py          # offline schema + 4 manifest checks
python3 assets/check_bio_preflight_sentinels.py --live   # also verify live RCSB 9ZMO + FinnGen R12 sentinels
```

| Gate / Check | Public Target / Endpoint | Failure Code(s) | JSON Gate ID / Companion Manifest |
| :---: | :--- | :--- | :--- |
| **Trap 1** | [`PDB 9ZMO`](https://www.rcsb.org/structure/9ZMO) (`PIKfyve` proxy) | `SURROGATE_TARGET_MISMATCH`, `LOCAL_POCKET_DISORDER_WARN` | `trap_1_surrogate_structure` (live `curl` check) |
| **Trap 2** | `r12.finngen.fi/api/variant/9:27551042:C:T` | `SILENT_API_TRUNCATION`, `CANARY_CONTROL_FAIL` | `trap_2_api_survivorship_truncation` (live `curl` check) + [`als_mr_instruments_and_finngen_audit.json`](assets/2026-12-26_audit_manifests/als_mr_instruments_and_finngen_audit.json) |
| **Trap 3** | [`GSE153960`](https://www.ncbi.nlm.nih.gov/geo/query/acc.cgi?acc=GSE153960), [`awaf426`](https://pubmed.ncbi.nlm.nih.gov/41218062/), [`GSE64583`](https://www.ncbi.nlm.nih.gov/geo/query/acc.cgi?acc=GSE64583), [`GSE56504`](https://www.ncbi.nlm.nih.gov/geo/query/acc.cgi?acc=GSE56504) | `COMPOSITION_CONFOUNDED`, `METADATA_SCHEMA_MISMATCH` | `trap_3_composition_and_mixed_geo` (5-gene fibroblast module in JSON) |
| **Trap 4** | `AlphaGenome 2` (`UNC13A rs12973192`) | `OOD_REGIME_BLIND_SPOT`, `BASELINE_SATURATED` | `trap_4_healthy_only_ood_blind_spot` + [`clinvar_als_354_variants_grch38.tsv`](assets/2026-12-26_audit_manifests/clinvar_als_354_variants_grch38.tsv) |
| **Trap 5** | [`PDB 7NAL`](https://www.rcsb.org/structure/7NAL) (`SARM1` pocket) | `SCORER_UNCALIBRATED`, `DECOY_INDISTINGUISHABLE` | `trap_5_uncalibrated_fast_scorer` + [`sarm1_7nal_35_unique_ligands_docking_gbsa.tsv`](assets/2026-12-26_audit_manifests/sarm1_7nal_35_unique_ligands_docking_gbsa.tsv) |
| **Trap 6** | `1-octen-3-ol`; spatial RNA; therapeutic mRNA | `BELOW_PHYSICAL_SCALE`, `INSUFFICIENT_HEADROOM` | `trap_6_scale_and_baseline_headroom` |
| **M1** | `SARM1` activation papers & Oct 2026 `AlphaGenome` preprint | Manual literature / class-liability check | `M1_literature_and_class_liability` |
| **M2** | `130`-gene `TDP-43` panel (`28` lipid, `9` barrier, `60` matched, `33` ref/pos controls) | Manual specificity comparator | `M2_mechanism_specificity_comparator` + [`tdp43_pufa_nvu_gene_panel_grch38.tsv`](assets/2026-12-26_audit_manifests/tdp43_pufa_nvu_gene_panel_grch38.tsv) |

---

## 3. Data, Citations, and Licensing Notes

**Software versions checked locally:** `ViennaRNA 2.8.0`, `AutoDock Vina v1.2.5`, `RDKit 2026.9.1`, `OpenMM 8.6.1`, `alphagenome 2.1.0` (`AlphaGenome 2`), `SpliceAI`, and `Pangolin`.

**Primary literature DOIs/PMIDs:** `PDB 9ZMO` ([`10.1021/acschembio.6c00795`](https://pubmed.ncbi.nlm.nih.gov/42993808/)); `SARM1` orthosteric base-exchange paradoxical activation ([`10.1021/acsmedchemlett.5c00189`](https://pubmed.ncbi.nlm.nih.gov/40529094/), [`10.1021/acs.jmedchem.6c00352`](https://pubmed.ncbi.nlm.nih.gov/41948869/), [`10.1038/s42004-026-02074-8`](https://pubmed.ncbi.nlm.nih.gov/42156967/), [`10.1038/s41589-025-02009-9`](https://pubmed.ncbi.nlm.nih.gov/40846996/)); `AlphaGenome` ([`10.1038/s41586-025-10014-0`](https://pubmed.ncbi.nlm.nih.gov/41606153/)); Martin-Linares et al. (`bioRxiv` `2026-10-09`, [`10.64898/2026.10.07.757366`](https://doi.org/10.64898/2026.10.07.757366)); *Brain* 2026 spinal/motor-cortex single-nucleus atlas ([`10.1093/brain/awaf426`](https://pubmed.ncbi.nlm.nih.gov/41218062/)); van Rheenen et al. 2021 ALS GWAS (`GCST90027164`, [`10.1038/s41588-021-00973-1`](https://pubmed.ncbi.nlm.nih.gov/34873335/)); Strausz et al. 2024 Lyme GWAS ([`PMID 38503741`](https://pubmed.ncbi.nlm.nih.gov/38503741/)); Jones et al. 2017 mosquito GWAS ([`PMID 28199695`](https://pubmed.ncbi.nlm.nih.gov/28199695/)); Inamdar et al. 2013 *Drosophila* `1-octen-3-ol` ([`PMID 24218591`](https://pubmed.ncbi.nlm.nih.gov/24218591/)); Wålinder et al. 2008 human `1-octen-3-ol` chamber ([`PMID 18706986`](https://pubmed.ncbi.nlm.nih.gov/18706986/)).

**Upstream public database and license terms:** `RCSB PDB`, `UniProt`, `ChEMBL` (CC BY-SA 3.0), `NCBI GEO` / `PubMed` / `ClinVar`, `ENCODE`, `Allen Brain`, `PBMC3k`, `FinnGen R12`, `EMBL-EBI GWAS Catalog` / `Open Targets` (credible sets in the MR manifest), `RDKit` (BSD-3-Clause), `OpenMM` (MIT/LGPL), `AutoDock Vina` (Apache 2.0), `ViennaRNA 2.8.0`, `SpliceAI`, `Pangolin`, and `AlphaGenome` (non-commercial research use only, `https://alphagenome.google/terms`).

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/fig_bio_preflight_obsidian_constellation_dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="./assets/fig_bio_preflight_obsidian_constellation_light.svg">
    <img alt="Pure-monochrome Obsidian knowledge constellation across 6,353 nodes illuminating Field Notes 012 and the biology cluster with 81 lit neighbors and 213 rendered links" src="./assets/fig_bio_preflight_obsidian_constellation_light.svg" width="820">
  </picture>
  <br>
  <sub><b>Figure 2 · <code>we*</code> Knowledge Constellation (Obsidian Vault · <code>6,353</code> Nodes):</b> Two-hop illumination anchored on this dispatch and our biology cluster (<code>81</code> lit neighbors, <code>213</code> rendered links), mapping how these seven pre-flight stops connect to our open-science archive. (<a href="./assets/fig_bio_preflight_obsidian_constellation_dark.svg">dark</a> · <a href="./assets/fig_bio_preflight_obsidian_constellation_light.svg">light</a>)</sub>
</p>

If any gate threshold looks miscalibrated or an open dataset resolves one of the gaps noted above, please open an issue on [`mizopl/we-star`](https://github.com/mizopl/we-star).

PS. we* = me + agentic systems (powered by Gemini) we* create
