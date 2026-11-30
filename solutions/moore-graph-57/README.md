# Automorphism Exclusions for the Missing Moore Graph (`srg(3250, 57, 0, 1)`) and Exact Verification of `arXiv:2606.29183v2` (`moore-graph-57`)

<p align="center">
  <a href="./assets/we_star_constellation_dark.svg">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="./assets/we_star_constellation_dark.svg">
      <source media="(prefers-color-scheme: light)" srcset="./assets/we_star_constellation_light.svg">
      <img alt="Repository file constellation for this package" src="./assets/we_star_constellation_light.svg" width="240">
    </picture>
  </a>
</p>

Exact integer, rational (`fractions.Fraction`), and finite-field ($\mathbb{F}_p$) computational certificates indexed in [`object/certificate.json`](./object/certificate.json) (`sha256: 659ce5b9f841936bf9b859ab527ab00183adad85edb7371ae2cddd035019b2a6`):

1. **Automorphism exclusions on $\Gamma = \mathrm{srg}(3250, 57, 0, 1)$:** Unconditionally excludes $|\mathrm{Aut}(\Gamma)| \in \{275, 175\}$ (independent of `arXiv:2606.29183v2`), and conditionally extends the Broue-Ishida Brauer-quotient method to commuting prime-order automorphisms ($p \ne q$) over $\mathbb{Z}_p[\zeta_q]$, excluding Case A of $C_{55}$, the $a_0(x) = 51$ branch of $C_{35}$, and all 11 even orders $\le 110$, while pinning Case B of $C_{55}$, $C_{65}$, and $C_{35}$ ($a_0 = 16$, correcting a congruence misprint in Makhnev-Paduchikh Lemma 2.9(2)(i)).
2. **Independent verification of `arXiv:2606.29183v2`:** Recomputes $E_7$, $E_{-8}$, Brauer trace-rank identities on $C_5$, Petersen, and $\mathrm{HoSi}$, Theorem 1.1 / Corollary 6.1, Theorem 1.2 ($p \in \{7, 11, 13, 19\}$), and all 11 rows of Section 8 Table 1 including Remark 8.5.

## Limitations

- **Existence of $\mathrm{srg}(3250, 57, 0, 1)$ remains open:** Neither existence nor non-existence is proved.
- **Primes $p \in \{3, 5\}$ remain open:** Neither $E_7$ nor $E_{-8}$ is $p$-integral at $p \in \{3, 5\}$, so order-3 and order-5 automorphisms and the surviving small odd group orders in Makhnev-Paduchikh (2009) remain open.

## Check It Yourself (`< 0.1s`, Python 3.8+ Standard Library)

```bash
sh verify-it-yourself/run_checks.sh
python3 how-we-built-it/verify_lens1_p2.py
python3 how-we-built-it/verify_lens2_p1.py
```

`run_checks.sh` runs `verify-it-yourself/verify.py`, recomputes every idempotent, $\mathbb{F}_p$ rank, and exclusion from scratch, checks digit-for-digit parity with `object/certificate.json`, and prints `PASS`.

## Key Arguments

- **Unconditional exclusions (`275`, `175`):** For $C_{11} \times C_5^2$ (`275`), $50 \equiv 6 \pmod{11}$ and degree $7 < 11$ in $\mathrm{HoSi}$ force $\mathrm{Fix}(g) \cong C_5$ for all $g \ne 1$, contradicting $275 \mid 3245$ (`3245 mod 275 = 220`) and forcing $a_1(x^k) \ge 550 > 500$. For $C_7 \times C_5^2$ (`175`), free $C_5^2$-action on star leaves outside $\mathrm{HoSi}$ forces $a_0(x) = 51$, and CRT ($a_1 \equiv 7 \pmod{175}, a_1 \equiv 2 \pmod{15}$) forces $a_1(x^k) \ge 182$, requiring $51 + 50 \cdot 56 + 3 \cdot 182 = 3397 > 3250$ vertices.
- **Equivariant Galois-Brauer obstruction ($p \cdot q$):** For commuting $x$ ($|x|=p$) and $f$ ($|f|=q \ne p$), applying the Brauer quotient over $\mathbb{Z}_p[\zeta_q]$ to $E_\theta \Pi_r$ gives $\mathrm{Gal}(\mathbb{Q}(\zeta_q)/\mathbb{Q})$-invariant ranks $\hat{c}_1 = \dots = \hat{c}_{q-1}$, forcing $(q-1) \mid (\mathrm{rank}_{\mathbb{F}_p}(E_\theta[F]) - \hat{c}_0)$ and $\mathrm{tr}(T_{xf^j}E_\theta) = \hat{c}_0 - \hat{c}_1$.

## Comparison Tables

### 1. Automorphism-Group Order & Composite Action Exclusions (`srg(3250, 57, 0, 1)`)

| Candidate Group / Branch | Prior Literature Status | Result | Uses `2606.29183` | Exact Certificate |
| :--- | :--- | :---: | :---: | :--- |
| $C_{11} \times C_5^2$ (`275`) | Open: Makhnev-Paduchikh (2009) Thm. 1(2)(iii), Kovacikova (2018) p. 39 | EXCLUDED | No | $11 \nmid |\mathrm{Aut}(\mathrm{HoSi})| \implies 3245 \equiv 220 \pmod{275}$; $a_1(x^k) \ge 550 > 500$ |
| $C_7 \times C_5^2$ (`175`) | Open: Makhnev-Paduchikh (2009) Thm. 1(2)(iv), Lem. 4.5(1) | EXCLUDED | No | Free $C_5^2$ forces $a_0(x) = 51$; CRT gives $a_1(x^k) \ge 182 \implies 3397 > 3250$ |
| $C_{55}$ (`55`), Case A ($\mathrm{Fix}(f)=\emptyset$) | Open: Makhnev-Paduchikh (2009) Lem. 2.9(2)(ii), Lem. 4.4(1) | EXCLUDED | Yes (Thm. 4.1) | $\mathrm{rk}_{\mathbb{F}_{11}}(E_{-8}[F]) = 2$, $\hat{c}_0 = 0$ (modes `[0,0,1,1,0]`), $4 \nmid (2-0)$ |
| $C_{55}$ (`55`), Case B ($\mathrm{Fix}(f)\cong C_5$) | Open: $a_1(x), a_1(f) \in \{55, 220, 385\}$ | PINNED | Yes (Thm. 4.1) | $\hat{c}_0=2,\hat{c}_1=0 \implies a_1(x^kf^j)=55$; $a_1(f)=a_1(f^2)=385$ ($m_{0,0}=28$) |
| $C_{35}$ (`35`) | Allowed $a_0 \in \{16, 51\}$; misprint $105u+35$ | $a_0=51$ EXCL.; $16$ PINNED | Yes (Thms. 1.2, 4.1) | $a_0 \le 37$ rules out `51`; at `16`, $a_1(x)=147$, $a_1(x^kf^j)=42$, $105u+70 \in \{70,175,280\}$ ($m_{0,0}=46$) |
| $C_{65}$ (`65`) | Open: Makhnev-Paduchikh (2009) Lem. 2.9(2)(iii), Lem. 4.3 | PINNED | Yes (Thm. 4.1) | $a_0(f)=0$, $\hat{c}_r=0 \implies a_1(x^kf^j)=65$, $\{a_1(f),a_1(f^2)\}=\{65,260\}$ ($m_{0,0}=27$) |
| Even orders (`<= 110`) | Makhnev-Paduchikh (2009) Thm. 1(1); Macaj-Siran | EXCLUDED | Yes (Thm. 1.1) | $2 \nmid |\mathrm{Aut}(\Gamma)|$ (`2,4,6,10,12,20,22,38,50,100,110`) |

### 2. Independent Exact Verification of `arXiv:2606.29183v2`

| Section / Theorem | Statement Verified | Exact Computed Result | Status |
| :--- | :--- | :--- | :---: |
| Sec. 5 (Eqs. 8-9) | $p$-integrality of $E_7, E_{-8}$ | $E_7 = \frac{400I+50A-J}{750}$ (`2*3*5^3`), $E_{-8} = \frac{455I-65A+J}{975}$ (`3*5^2*13`) | PASS |
| Sec. 4 (Thm. 4.1) | $C_5$, Petersen, $\mathrm{HoSi}$ | $\mathrm{tr}(T_g E_\theta) = \mathrm{rank}_{\mathbb{F}_p}(E_\theta[\mathrm{Fix}(g)] \bmod p)$ (`5/5` benchmarks) | PASS |
| Thm. 1.1 & Cor. 6.1 | No involutions ($p=2$, $\mathrm{Fix}(t)\cong K_{1,55}$) | $\mathrm{rank}_{\mathbb{F}_2}(975 E_{-8}[K_{1,55}] \bmod 2) = 54 \implies a_1(t) = -368 < 0$ | PASS |
| Thm. 1.2 ($p \in \{7,11,13,19\}$) | Odd prime displacements $a_1(x)$ | $p=7$: $(a_0,a_1) \in \{(2,49)..(37,294)\}$ (excludes `{44,51}`); $p=11$: `55`; $13$: `65`; $19$: `57` | PASS |
| Sec. 8 (Table 1 & Rem. 8.5) | `11` branches across `5` SRG families | All `11` rows & Rem. 8.5 ($\mathrm{srg}(352,26,0,2)$) verified in exact $\mathbb{F}_p$ arithmetic | PASS |

## Credits

Yawara Ishida (`arXiv:2606.29183v2`, 2026); A. A. Makhnev & D. V. Paduchikh (*Proc. Steklov Inst. Math.* **267**, 2009), M. Macaj & J. Siran (2010), M. Kovacikova (`arXiv:1812.05353`, 2018). Package by `@mizopl` and `we*` ([`mizopl/we-star`](https://github.com/mizopl/we-star)).
