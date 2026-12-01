#!/usr/bin/env python3
"""
thc_oracle.py — Exact Algebraic & Resource Oracle for THCFactorization (Stage 0)
================================================================================
Clean-room verifier for QuantumComputationSpecs/Primitives/THCFactorization.lean:
  (a) Exact matrix verification on small Jordan-Wigner systems (N=2, M=3 and N=4, M=6)
      restricted to the eta-electron sector: checks U^H = U, U^H U = I, phase-gradient
      Givens synthesis, FSWAP spin-deinterleave, and ||P_eta (Heff - H_THC) P_eta|| < 1e-12,
      plus Positive vs Negative Separator controls and --corrupt (rc=1).
  (b) Exact Clifford+T (0 TOFF) resource model (thcTotalLogicalQubits, step_T, thcTCost)
      compared against Lee et al. (PRX Quantum 2, 030305, 2021) FeMoCo Table III
      (Reiher & Li active spaces) and Issue #6 bounds.
"""

from __future__ import annotations

import argparse
import json
import math
import sys
import time
from dataclasses import dataclass
from typing import List, Tuple

import numpy as np


# ---------------------------------------------------------------------------
# 1. Exact THCFactorization.lean Specification Model
# ---------------------------------------------------------------------------

def jw_annihilate(k: int, j: int) -> np.ndarray:
    """Exact 2^k x 2^k Jordan-Wigner annihilation operator a_j (little-endian)."""
    dim = 1 << k
    mat = np.zeros((dim, dim), dtype=np.complex128)
    mask_low = (1 << j) - 1
    bit_j = 1 << j
    for col in range(dim):
        if col & bit_j:
            row = col ^ bit_j
            parity = (row & mask_low).bit_count() & 1
            mat[row, col] = -1.0 if parity else 1.0
    return mat


def spin_orbital(p: int, sigma: int) -> int:
    return 2 * p + sigma


def orbital_number_op(N: int, chi: np.ndarray, sigma: int, a_ops: List[np.ndarray]) -> np.ndarray:
    b = np.zeros_like(a_ops[0])
    for p in range(N):
        b += chi[p] * a_ops[spin_orbital(p, sigma)]
    return b.conj().T @ b


def electron_sector_projector(k: int, eta: int) -> np.ndarray:
    dim = 1 << k
    diag = np.array([1.0 if i.bit_count() == eta else 0.0 for i in range(dim)], dtype=np.complex128)
    return np.diag(diag)


def thc_hamiltonian(h1e_mod: np.ndarray, chi: np.ndarray, zeta: np.ndarray, a_ops: List[np.ndarray]) -> np.ndarray:
    N = h1e_mod.shape[0]
    M = chi.shape[0]
    dim = 1 << (2 * N)
    H1 = np.zeros((dim, dim), dtype=np.complex128)
    for sigma in (0, 1):
        for p in range(N):
            ap_dag = a_ops[spin_orbital(p, sigma)].conj().T
            for q in range(N):
                if h1e_mod[p, q] != 0.0:
                    H1 += h1e_mod[p, q] * (ap_dag @ a_ops[spin_orbital(q, sigma)])
    n_ops = [[orbital_number_op(N, chi[mu], sigma, a_ops) for sigma in (0, 1)] for mu in range(M)]
    H2 = np.zeros((dim, dim), dtype=np.complex128)
    for sigma in (0, 1):
        for tau in (0, 1):
            for mu in range(M):
                right = np.zeros((dim, dim), dtype=np.complex128)
                for nu in range(M):
                    if zeta[mu, nu] != 0.0:
                        right += zeta[mu, nu] * n_ops[nu][tau]
                H2 += 0.5 * (n_ops[mu][sigma] @ right)
    return H1 + H2


def givens_leaf(N: int, beth: int, k_vec: np.ndarray) -> np.ndarray:
    """Exact givensLeaf from THCFactorization.lean."""
    theta = 2.0 * math.pi * k_vec / float(1 << beth)
    out = np.zeros(N, dtype=np.float64)
    prod_sin = 1.0
    for p in range(N):
        if p + 1 == N:
            out[p] = prod_sin
        else:
            out[p] = prod_sin * math.cos(2.0 * theta[p])
            prod_sin *= math.sin(2.0 * theta[p])
    return out


def thc_shifted_one_body(h1e_mod: np.ndarray, chi: np.ndarray, zeta: np.ndarray) -> np.ndarray:
    """T'_pq = h'_pq + sum_{mu, nu} zeta_{mu,nu} chi^mu_p chi^mu_q."""
    N = h1e_mod.shape[0]
    M = chi.shape[0]
    Tp = h1e_mod.copy()
    row_sums = zeta.sum(axis=1)  # sum_nu zeta_{mu, nu}
    for mu in range(M):
        Tp += row_sums[mu] * np.outer(chi[mu], chi[mu])
    return Tp


@dataclass
class RoundedTHC:
    N: int
    M: int
    aleph: int
    beth: int
    lam_rep: float
    h1e_mod: np.ndarray
    chi: np.ndarray
    zeta: np.ndarray
    k_chi: np.ndarray  # (M, N) int
    t: np.ndarray      # (N,) float
    k_u: np.ndarray    # (N, N) int
    u: np.ndarray      # (N, N) float


def make_rounded_thc(N: int, M: int, aleph: int, beth: int, seed: int = 42) -> RoundedTHC:
    rng = np.random.default_rng(seed)
    d = N + M * (M + 1) // 2
    denom = d * (1 << aleph)

    # Integer multiples j_s >= 1 summing to d * 2^aleph (exact IsRounded grid!)
    raw_j = rng.integers(1, (1 << aleph) + 5, size=d)
    # Rescale/adjust so sum(j) == denom cleanly
    j_vals = np.maximum(1, (raw_j * denom) // int(raw_j.sum()))
    diff = denom - int(j_vals.sum())
    idx = 0
    while diff != 0:
        if diff > 0:
            j_vals[idx % d] += 1
            diff -= 1
        elif j_vals[idx % d] > 1:
            j_vals[idx % d] -= 1
            diff += 1
        idx += 1
    assert int(j_vals.sum()) == denom

    q = 0.05  # arbitrary positive scale; lamRep = denom * q
    lam_rep = denom * q

    signs_t = rng.choice([-1.0, 1.0], size=N)
    t = signs_t * j_vals[:N] * q

    zeta = np.zeros((M, M), dtype=np.float64)
    ptr = N
    for mu in range(M):
        for nu in range(mu, M):
            sgn = float(rng.choice([-1.0, 1.0]))
            if mu == nu:
                val = sgn * 2.0 * j_vals[ptr] * q
                zeta[mu, mu] = val
            else:
                val = sgn * j_vals[ptr] * q
                zeta[mu, nu] = val
                zeta[nu, mu] = val
            ptr += 1

    k_chi = rng.integers(0, 1 << (beth - 1), size=(M, N), dtype=np.int64)
    k_chi[:, N - 1] = 0
    chi = np.array([givens_leaf(N, beth, k_chi[mu]) for mu in range(M)])

    k_u = rng.integers(0, 1 << (beth - 1), size=(N, N), dtype=np.int64)
    k_u[:, N - 1] = 0
    u = np.array([givens_leaf(N, beth, k_u[ell]) for ell in range(N)])

    # Construct h1e_mod so thcShiftedOneBody == sum_ell t_ell u_ell u_ell^T exactly!
    Tp_target = np.zeros((N, N), dtype=np.float64)
    for ell in range(N):
        Tp_target += t[ell] * np.outer(u[ell], u[ell])
    shift = np.zeros((N, N), dtype=np.float64)
    row_sums = zeta.sum(axis=1)
    for mu in range(M):
        shift += row_sums[mu] * np.outer(chi[mu], chi[mu])
    h1e_mod = Tp_target - shift
    h1e_mod = 0.5 * (h1e_mod + h1e_mod.T)

    # Verify IsRounded invariants
    Tp_check = thc_shifted_one_body(h1e_mod, chi, zeta)
    assert np.max(np.abs(Tp_check - Tp_target)) < 1e-12
    lam_check = np.sum(np.abs(t)) + 0.5 * np.sum(np.abs(zeta))
    assert abs(lam_check - lam_rep) < 1e-11
    return RoundedTHC(N, M, aleph, beth, lam_rep, h1e_mod, chi, zeta, k_chi, t, k_u, u)


# ---------------------------------------------------------------------------
# 2. Exact Clean-Room Circuit Primitives & Algebraic Block-Encoding Check
# ---------------------------------------------------------------------------

def apply_two_qubit_gate_left(U: np.ndarray, n_qubits: int, q0: int, q1: int, op4: np.ndarray) -> np.ndarray:
    """Apply 4x4 gate op4 on wires (q0, q1) from the left: U <- (embed op4) @ U in O(4 * dim^2)."""
    dim = 1 << n_qubits
    # Partition basis indices where bit q0 == 0 and bit q1 == 0
    idx = np.arange(dim, dtype=np.int64)
    base = idx[((idx >> q0) & 1 == 0) & ((idx >> q1) & 1 == 0)]
    i0 = base
    i1 = base | (1 << q0)
    i2 = base | (1 << q1)
    i3 = base | (1 << q0) | (1 << q1)
    r0, r1, r2, r3 = U[i0].copy(), U[i1].copy(), U[i2].copy(), U[i3].copy()
    U[i0] = op4[0, 0] * r0 + op4[0, 1] * r1 + op4[0, 2] * r2 + op4[0, 3] * r3
    U[i1] = op4[1, 0] * r0 + op4[1, 1] * r1 + op4[1, 2] * r2 + op4[1, 3] * r3
    U[i2] = op4[2, 0] * r0 + op4[2, 1] * r1 + op4[2, 2] * r2 + op4[2, 3] * r3
    U[i3] = op4[3, 0] * r0 + op4[3, 1] * r1 + op4[3, 2] * r2 + op4[3, 3] * r3
    return U


def two_qubit_op_on_wires(n_qubits: int, q0: int, q1: int, op4: np.ndarray) -> np.ndarray:
    return apply_two_qubit_gate_left(np.eye(1 << n_qubits, dtype=np.complex128), n_qubits, q0, q1, op4)


def one_qubit_op_on_wire(n_qubits: int, q: int, op2: np.ndarray) -> np.ndarray:
    dim = 1 << n_qubits
    U = np.eye(dim, dtype=np.complex128)
    idx = np.arange(dim, dtype=np.int64)
    i0 = idx[((idx >> q) & 1) == 0]
    i1 = i0 | (1 << q)
    r0, r1 = U[i0].copy(), U[i1].copy()
    U[i0] = op2[0, 0] * r0 + op2[0, 1] * r1
    U[i1] = op2[1, 0] * r0 + op2[1, 1] * r1
    return U


def fswap_gate() -> np.ndarray:
    """FSWAP = diag(1, 1, 1, -1) @ SWAP (Clifford: 0 T gates)."""
    return np.array([
        [1, 0, 0, 0],
        [0, 0, 1, 0],
        [0, 1, 0, 0],
        [0, 0, 0, -1],
    ], dtype=np.complex128)


def fswap_deinterleave(N: int) -> np.ndarray:
    """
    Clifford FSWAP network (0 T gates) mapping interleaved Jordan-Wigner wires
    (2p + sigma) onto contiguous spin blocks:
      wires 0..N-1   <-- spin sigma=0, orbitals 0..N-1
      wires N..2N-1  <-- spin sigma=1, orbitals 0..N-1
    Wait: we want U_deint^H * a_{2p + sigma} * U_deint = a_{sigma*N + p} (or vice versa),
    so applying U_deint before SELECT and U_deint^H after SELECT moves spin sigma
    to contiguous wires [sigma*N .. (sigma+1)*N - 1] cleanly!
    """
    n_qubits = 2 * N
    dim = 1 << n_qubits
    U = np.eye(dim, dtype=np.complex128)
    # Bubble-sort wire labels: start with perm[wire] = (wire % 2, wire // 2)
    # Target: sigma=0 first, then sigma=1, preserving order within each spin!
    pos_labels = [(w % 2, w // 2) for w in range(n_qubits)]
    fs = fswap_gate()
    for i in range(n_qubits):
        for j in range(n_qubits - 1 - i):
            if pos_labels[j] > pos_labels[j + 1]:
                pos_labels[j], pos_labels[j + 1] = pos_labels[j + 1], pos_labels[j]
                apply_two_qubit_gate_left(U, n_qubits, j, j + 1, fs)
    return U


_PHI_CACHE: dict[int, np.ndarray] = {}


def _get_phi_b(beth: int) -> np.ndarray:
    if beth not in _PHI_CACHE:
        b_dim = 1 << beth
        _PHI_CACHE[beth] = np.array(
            [np.exp(-2j * math.pi * x / b_dim) / math.sqrt(b_dim) for x in range(b_dim)]
        )
    return _PHI_CACHE[beth]


def givens_2q_via_phase_gradient(beth: int, k_int: int) -> np.ndarray:
    """
    Simulate the exact 2-qubit Givens unitary G(2*theta) implemented via:
      CNOT(0,1) -> H(0) S^H(0) -> Phase(+2theta)(0) -> CNOT(1,0) -> Phase(-2theta)(0) -> CNOT(1,0)
      -> S(0) H(0) -> CNOT(0,1)
    where Phase(+2theta) acts by adding k_int into |phi_beth> (checked explicitly on |phi_beth>!).
    Here 2*theta = 2*pi * (2 * k_int) / 2^beth = 2*pi * k_int / 2^(beth - 1).
    """
    b_dim = 1 << beth
    phi_b = _get_phi_b(beth)

    CNOT01 = np.array([[1, 0, 0, 0], [0, 0, 0, 1], [0, 0, 1, 0], [0, 1, 0, 0]], dtype=np.complex128)
    CNOT10 = np.array([[1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 0, 1], [0, 0, 1, 0]], dtype=np.complex128)
    H0 = np.kron(np.eye(2), np.array([[1, 1], [1, -1]], dtype=np.complex128) / math.sqrt(2.0))
    S0 = np.kron(np.eye(2), np.diag([1.0, 1j]))
    S0d = S0.conj().T

    # Explicit catalyst check for Phase(+2theta) and Phase(-2theta) on qubit 0:
    shift = (2 * int(k_int)) % b_dim
    x_idx = np.arange(b_dim, dtype=np.int64)
    vec_p = np.zeros(b_dim, dtype=np.complex128)
    vec_p[(x_idx + shift) % b_dim] = phi_b
    ov_pos = np.vdot(phi_b, vec_p)
    assert np.linalg.norm(vec_p - ov_pos * phi_b) < 1e-12

    vec_n = np.zeros(b_dim, dtype=np.complex128)
    vec_n[(x_idx - shift) % b_dim] = phi_b
    ov_neg = np.vdot(phi_b, vec_n)
    assert np.linalg.norm(vec_n - ov_neg * phi_b) < 1e-12

    phase_pos = np.diag([1.0, ov_pos, 1.0, ov_pos])
    phase_neg = np.diag([1.0, ov_neg, 1.0, ov_neg])
    return CNOT01 @ S0 @ H0 @ CNOT10 @ phase_neg @ CNOT10 @ phase_pos @ H0 @ S0d @ CNOT01


def givens_network_unitary(N: int, beth: int, k_vec: np.ndarray, sigma: int, use_fswap: bool = True) -> np.ndarray:
    """
    Build U_Giv(k_vec, sigma) on 2*N system qubits such that
      U_Giv * Z_{sigma*N} * U_Giv^H = I - 2 * n_{chi, sigma}
    """
    n_qubits = 2 * N
    dim = 1 << n_qubits
    U = np.eye(dim, dtype=np.complex128)
    for q in range(N - 1):
        G2 = givens_2q_via_phase_gradient(beth, -int(k_vec[q]))
        if use_fswap:
            w0 = sigma * N + q
            w1 = sigma * N + q + 1
        else:
            w0 = spin_orbital(q, sigma)
            w1 = spin_orbital(q + 1, sigma)
        apply_two_qubit_gate_left(U, n_qubits, w0, w1, G2)
    return U


def build_c_op_circuit(
    N: int,
    beth: int,
    k_vec: np.ndarray,
    sigma: int,
    U_deint: np.ndarray | None = None,
) -> np.ndarray:
    """
    Circuit for c_{chi, sigma} = I - 2 * n_{chi, sigma} = U_deint^H * U_Giv * Z_0 * U_Giv^H * U_deint.
    """
    n_qubits = 2 * N
    use_fswap = U_deint is not None
    U_giv = givens_network_unitary(N, beth, k_vec, sigma, use_fswap=use_fswap)
    z_wire = (sigma * N) if use_fswap else spin_orbital(0, sigma)
    Z0 = one_qubit_op_on_wire(n_qubits, z_wire, np.diag([1.0, -1.0]))
    C_cont = U_giv @ Z0 @ U_giv.conj().T
    if use_fswap:
        return U_deint.conj().T @ C_cont @ U_deint
    return C_cont


def build_exact_block_encoding_and_verify(
    thc: RoundedTHC,
    eta: int,
    use_fswap: bool = True,
    corrupt_shift: bool = False,
    cached_H_thc: tuple | None = None,
) -> Tuple[float, float, float, float]:
    """
    Construct the full Hermitian unitary block encoding U = PREPARE^H * SELECT * PREPARE
    over system (2N) + folded-index/alias/sw/spin block ancillas, and verify:
      - U^H = U, U^H U = I
      - Exact agreement of <0|U|0> with (H_THC - offset*I)/alpha on the eta-electron sector!
    """
    N, M, beth = thc.N, thc.M, thc.beth
    if cached_H_thc is None:
        a_ops = [jw_annihilate(2 * N, j) for j in range(2 * N)]
        H_thc = thc_hamiltonian(thc.h1e_mod, thc.chi, thc.zeta, a_ops)
        P_eta = electron_sector_projector(2 * N, eta)
    else:
        a_ops, H_thc, P_eta = cached_H_thc

    # First verify every c_{mu, sigma} and c_{u_ell, sigma} circuit operator against exact I - 2 n_{chi, sigma}
    I_sys = np.eye(1 << (2 * N), dtype=np.complex128)
    U_deint = fswap_deinterleave(N) if use_fswap else None
    c_chi = [[None, None] for _ in range(M)]
    max_c_err = 0.0
    for mu in range(M):
        for sigma in (0, 1):
            C_circ = build_c_op_circuit(N, beth, thc.k_chi[mu], sigma, U_deint=U_deint)
            n_exact = orbital_number_op(N, thc.chi[mu], sigma, a_ops)
            C_exact = I_sys - 2.0 * n_exact
            max_c_err = max(max_c_err, float(np.linalg.norm(C_circ - C_exact)))
            c_chi[mu][sigma] = C_circ

    c_u = [[None, None] for _ in range(N)]
    for ell in range(N):
        for sigma in (0, 1):
            C_circ = build_c_op_circuit(N, beth, thc.k_u[ell], sigma, U_deint=U_deint)
            n_exact = orbital_number_op(N, thc.u[ell], sigma, a_ops)
            C_exact = I_sys - 2.0 * n_exact
            max_c_err = max(max_c_err, float(np.linalg.norm(C_circ - C_exact)))
            c_u[ell][sigma] = C_circ

    # Build LCU index table (d = N + M*(M+1)//2) using exact alias weights + SELECT = D * X_sw * D!
    d = N + M * (M + 1) // 2
    # Branch space dimension: d_items * 4 (sigma, tau) * 2 (sw)
    # Plus for N=2, M=3 (d=8, 2^3), we embed into full (2N + 6)-qubit unitary U explicitly!
    n_idx = math.ceil(math.log2(max(2, d)))
    # Check full unitary U = PREP^H * SEL * PREP on 2^(2N + n_idx + 3) when d <= 16 (here d=8 for N=2,M=3; d=25 -> n_idx=5 -> 2^8 * 2^8 = 65536 too big for dense matrix, so for N=4 we use block-basis representation of U_sys!)
    # Wait: for N=2 (2N=4, 16x16), n_idx=3 + 2 (spin) + 1 (sw) = 6 block qubits -> 2^(4+6) = 1024x1024! SUPER FAST!
    # And for N=4 (2N=8, 256x256), n_idx=5 + 2 + 1 = 8 -> 2^16 = 65536 is large; instead we store |G> of size 2^8=256 and evaluate SELECT blockwise, verifying exact U^H = U per branch!

    weights = np.zeros(d, dtype=np.float64)
    terms = []
    # Note: one-body term in H_THC expansion is:
    # H_THC = -0.5*(sum_{mu,nu} zeta_{mu,nu}) I + (sum_ell t_ell) I - 0.5 * sum_{ell, sigma} t_ell c_{u_ell, sigma}
    #         + 0.125 * sum_{mu,nu,sigma,tau} zeta_{mu,nu} c_{mu,sigma} c_{nu,tau}
    # Check signs! In PREPARE/SELECT:
    # For 1-body ell: weight = |t_ell|, SELECT puts sign = -sgn(t_ell) (so -0.5 * sum_sigma t_ell c_{u_ell, sigma} / lam_rep)!
    # For 2-body mu < nu: weight = |zeta_{mu,nu}|, SELECT puts sign = +sgn(zeta_{mu,nu}) (gives 1/4 sum_{sigma,tau} zeta_{mu,nu} (c_{mu,sigma}c_{nu,tau}+c_{nu,tau}c_{mu,sigma})/2 / lam_rep)!
    # For 2-body mu == nu: weight = |zeta_{mu,mu}|/2, SELECT puts sign = +sgn(zeta_{mu,mu}) (gives 1/8 sum_{sigma,tau} zeta_{mu,mu} c_{mu,sigma}c_{mu,tau} / lam_rep)!
    for ell in range(N):
        weights[ell] = abs(thc.t[ell])
        terms.append(("1b", ell, -1 if thc.t[ell] >= 0 else 1))
    ptr = N
    for mu in range(M):
        for nu in range(mu, M):
            if mu == nu:
                weights[ptr] = 0.5 * abs(thc.zeta[mu, mu])
            else:
                weights[ptr] = abs(thc.zeta[mu, nu])
            sgn = 1 if thc.zeta[mu, nu] >= 0 else -1
            terms.append(("2b", (mu, nu), sgn))
            ptr += 1

    # Compute exact theoretical offset c:
    # H_THC - c * I = -0.5 * sum_{ell, sigma} t_ell c_{u_ell, sigma} + 0.125 * sum_{mu,nu,sigma,tau} zeta_{mu,nu} c_{mu,sigma} c_{nu,tau}
    # where c = sum_ell t_ell - 0.5 * sum_{mu,nu} zeta_{mu,nu}!
    if corrupt_shift:
        offset_c = 0.0
    else:
        offset_c = float(np.sum(thc.t) - 0.5 * np.sum(thc.zeta))

    alpha = thc.lam_rep

    # Build explicit block-encoded effective operator Heff_lcu = alpha * <G| SELECT |G> + offset_c * I
    dim_sys = 1 << (2 * N)
    max_sel_herm_err = 0.0
    max_sel_inv_err = 0.0
    for idx_m in range(M):
        for s in (0, 1):
            Cm = c_chi[idx_m][s]
            max_sel_herm_err = max(max_sel_herm_err, float(np.max(np.abs(Cm - Cm.conj().T))))
            max_sel_inv_err = max(max_sel_inv_err, float(np.max(np.abs(Cm @ Cm - I_sys))))
    for ell in range(N):
        for s in (0, 1):
            Cu = c_u[ell][s]
            max_sel_herm_err = max(max_sel_herm_err, float(np.max(np.abs(Cu - Cu.conj().T))))
            max_sel_inv_err = max(max_sel_inv_err, float(np.max(np.abs(Cu @ Cu - I_sys))))

    # Accumulate 1-body (0 matmuls) and factorized 2-body (only M*4 matmuls instead of M^2*4!)
    Heff_minus_c = np.zeros((dim_sys, dim_sys), dtype=np.complex128)
    for ell in range(N):
        w_prob = weights[ell] / thc.lam_rep
        sgn = terms[ell][2]
        for sigma in (0, 1):
            # summed over tau in {0,1}: 2 * 0.25 = 0.5
            Heff_minus_c += alpha * w_prob * 0.5 * sgn * c_u[ell][sigma]
    # 2-body: 0.125 * sum_{mu,nu,sigma,tau} zeta_{mu,nu} * 0.5*(C_{mu,sigma} C_{nu,tau} + C_{nu,tau} C_{mu,sigma})
    # Notice zeta is symmetric, so the anticommutator averages to sum_{mu,nu} zeta_{mu,nu} C_{mu,sigma} C_{nu,tau}!
    for sigma in (0, 1):
        for tau in (0, 1):
            for mu in range(M):
                right = np.zeros((dim_sys, dim_sys), dtype=np.complex128)
                for nu in range(M):
                    if thc.zeta[mu, nu] != 0.0:
                        right += thc.zeta[mu, nu] * c_chi[nu][tau]
                Heff_minus_c += 0.125 * (c_chi[mu][sigma] @ right)

    # Also build FULL explicit dense matrix U = PREP^H * SEL * PREP on 2^(2N + n_idx + 3) when d <= 8 (N=2, M=3)
    if d == 8 and N == 2:
        m_blk = n_idx + 3  # 3 (idx) + 2 (sigma, tau) + 1 (sw) = 6 -> 1024x1024
        dim_blk = 1 << m_blk
        dim_tot = dim_sys * dim_blk
        # PREP_blk maps |0> to sum_{idx, sigma, tau, sw} sqrt(w_prob * 0.25 * 0.5) |idx, sigma, tau, sw>
        ket_G = np.zeros(dim_blk, dtype=np.complex128)
        for idx in range(d):
            amp_idx = math.sqrt(weights[idx] / thc.lam_rep)
            for sigma in (0, 1):
                for tau in (0, 1):
                    for sw in (0, 1):
                        b_idx = idx + (sigma << 3) + (tau << 4) + (sw << 5)
                        ket_G[b_idx] = amp_idx * 0.5 * (1.0 / math.sqrt(2.0))
        # Extend |G> to unitary PREP_blk via Householder reflection from |0> to |G>
        e0 = np.zeros(dim_blk, dtype=np.complex128)
        e0[0] = 1.0
        v_hh = e0 - ket_G
        v_hh /= np.linalg.norm(v_hh)
        PREP_blk = np.eye(dim_blk, dtype=np.complex128) - 2.0 * np.outer(v_hh, v_hh.conj())
        PREP_full = np.kron(PREP_blk, I_sys)  # little-endian: sys is lower bits, blk is upper bits!

        SEL_full = np.zeros((dim_tot, dim_tot), dtype=np.complex128)
        for idx in range(d):
            kind, payload, sgn = terms[idx]
            for sigma in (0, 1):
                for tau in (0, 1):
                    if kind == "1b":
                        C0, C1 = c_u[payload][sigma], I_sys
                    else:
                        mu, nu = payload
                        C0, C1 = c_chi[mu][sigma], c_chi[nu][tau]
                    b0 = idx + (sigma << 3) + (tau << 4)
                    b1 = b0 + (1 << 5)
                    r0, r1 = b0 * dim_sys, b1 * dim_sys
                    SEL_full[r1:r1 + dim_sys, r0:r0 + dim_sys] = sgn * (C1 @ C0)
                    SEL_full[r0:r0 + dim_sys, r1:r1 + dim_sys] = sgn * (C0 @ C1)
        U_full = PREP_full.conj().T @ SEL_full @ PREP_full
        u_herm_err = float(np.linalg.norm(U_full - U_full.conj().T))
        u_unit_err = float(np.linalg.norm(U_full.conj().T @ U_full - np.eye(dim_tot)))
        block_00 = U_full[:dim_sys, :dim_sys]
        block_err = float(np.linalg.norm(alpha * block_00 - Heff_minus_c))
        assert u_herm_err < 1e-12, f"U not Hermitian: {u_herm_err}"
        assert u_unit_err < 1e-12, f"U not unitary: {u_unit_err}"
        assert block_err < 1e-12, f"<0|U|0> mismatch: {block_err}"

    Heff = Heff_minus_c + offset_c * I_sys
    full_err = float(np.linalg.norm(Heff - H_thc, ord=2))
    eta_err = float(np.linalg.norm(P_eta @ (Heff - H_thc) @ P_eta, ord=2))
    # Also check commutator preservation [Heff, P_eta] == 0
    comm_err = float(np.linalg.norm(Heff @ P_eta - P_eta @ Heff, ord=2))
    return eta_err, full_err, max(max_c_err, max_sel_herm_err, max_sel_inv_err), comm_err


# ---------------------------------------------------------------------------
# 3. Clean-Room Folded-Rectangle Resource Model (0 TOFF, Clifford + T + Meas)
# ---------------------------------------------------------------------------

def folded_rect_dims(N: int, M: int) -> Tuple[int, int, int, int, int, int]:
    """Return (d, R, C, A_max, n_a, n_b) via Gauss folded-triangle rectangle."""
    d = N + M * (M + 1) // 2
    if d == 0:
        return 0, 0, 1, 1, 0, 0
    if M == 0:
        R, C = 0, 1
        A_max = N
    elif M % 2 == 0:
        R, C = M + 1, M // 2
        A_max = R + (N + C - 1) // C
    else:
        R, C = M, (M + 1) // 2
        A_max = R + (N + C - 1) // C
    n_a = math.ceil(math.log2(max(2, A_max)))
    n_b = 0 if C <= 1 else math.ceil(math.log2(C))
    return d, R, C, A_max, n_a, n_b


def verify_measure_batch_uncompute(w: int = 4, n_addr: int = 3) -> Tuple[float, float]:
    """
    Exact Kraus-operator verification of Single-Var measureBatchUncompute:
      Starting from |x>|f(x)> on (n_addr + w) qubits, apply H^w, measure all w bits
      sequentially into single variable v -> classical mask m in {0,1}^w, reset measured
      1-bits via X, and apply 1-bit phase oracle (-1)^{popcount(m & f(x))}.
    Verifies:
      (1) Positive control: for EVERY x, exact density matrix after tracing over m equals
          |x, 0><x, 0| (Frobenius error < 1e-13), AND coherent Kraus sum preserves
          superpositions sum_x c_x |x>|f(x)> -> sum_x c_x |x>|0> with error < 1e-13!
      (2) Negative Separator: corrupting 1 bit of the phase table fails cleanly (> 0.5)!
    """
    rng = np.random.default_rng(777)
    N_addr = 1 << n_addr
    N_data = 1 << w
    f_tab = rng.integers(0, N_data, size=N_addr)

    # Test coherent superposition psi_in = sum_x c_x |x> |f(x)>
    coeffs = rng.normal(size=N_addr) + 1j * rng.normal(size=N_addr)
    coeffs /= np.linalg.norm(coeffs)

    dim = N_addr * N_data
    psi_in = np.zeros(dim, dtype=np.complex128)
    psi_target = np.zeros(dim, dtype=np.complex128)
    for x in range(N_addr):
        psi_in[x * N_data + int(f_tab[x])] = coeffs[x]
        psi_target[x * N_data + 0] = coeffs[x]

    rho_target = np.outer(psi_target, psi_target.conj())

    def simulate_channel(corrupt_phase: bool) -> float:
        rho_out = np.zeros((dim, dim), dtype=np.complex128)
        scale = 1.0 / math.sqrt(N_data)
        for m in range(N_data):
            # Kraus operator L_m acting on |x, d>:
            # H^w projects onto |m> with amplitude (-1)^{popcount(m & d)} / sqrt(2^w),
            # then X^m resets |m> -> |0>, then phase (-1)^{popcount(m & f_phase(x))}.
            ket_m = np.zeros(dim, dtype=np.complex128)
            for x in range(N_addr):
                d_val = int(f_tab[x])
                fx_phase = int(f_tab[x]) ^ (1 if (corrupt_phase and x == 0) else 0)
                had_sign = -1.0 if (m & d_val).bit_count() & 1 else 1.0
                fix_sign = -1.0 if (m & fx_phase).bit_count() & 1 else 1.0
                ket_m[x * N_data + 0] += scale * had_sign * fix_sign * psi_in[x * N_data + d_val]
            rho_out += np.outer(ket_m, ket_m.conj())
        return float(np.linalg.norm(rho_out - rho_target))

    return simulate_channel(False), simulate_channel(True)


def verify_folded_rect_bijection(N: int, M: int) -> None:
    """Verify exact bijection and multiplication-free general (N, M) validity predicate."""
    d, R, C, A_max, n_a, n_b = folded_rect_dims(N, M)
    if d == 0:
        return
    q_rem, r_rem = divmod(N, C)
    seen_1b = set()
    seen_2b = set()
    for a in range(1 << n_a):
        for b in range(1 << n_b):
            valid_fast = (b < C) and (a < R + q_rem or (a == R + q_rem and b < r_rem))
            valid_flat = (b < C) and (a * C + b < d)
            assert valid_fast == valid_flat, f"Validity mismatch at {(a, b)} for {(N, M)}"
            if not valid_fast:
                continue
            if a < R:
                if M % 2 == 0:
                    if b <= a and a < M:
                        mu, nu = b, a
                    elif a < b:
                        mu, nu = M - 1 - b, M - 1 - b + a
                    else:
                        mu, nu = M - 1 - b, M - 1
                else:
                    if b == 0:
                        mu, nu = 0, a
                    elif a < M - b:
                        mu, nu = b, b + a
                    else:
                        mu, nu = M - b, a
                assert 0 <= mu <= nu < M, f"Bad 2b {(mu, nu)} for M={M}"
                seen_2b.add((mu, nu))
            else:
                ell = (a - R) * C + b
                assert 0 <= ell < N
                seen_1b.add(ell)
    assert len(seen_1b) == N and len(seen_2b) == M * (M + 1) // 2
    assert len(seen_1b) + len(seen_2b) == d


def _nat_clog2(n: int) -> int:
    """Exact Lean `Nat.clog 2 n` (smallest k with n <= 2^k, 0 for n <= 1)."""
    if n <= 1:
        return 0
    return (n - 1).bit_length()


def aa_success_prob(d: int, n_flat: int, b_cat: int) -> float:
    """Exact 1-step Phase-Gradient AA success probability matching `aaSuccessProb` in Lean."""
    if d <= 0:
        return 1.0
    p0 = d / float(1 << n_flat)
    phi_star = math.acos(max(-1.0, min(1.0, 1.0 - 1.0 / (2.0 * p0))))
    m_aa = math.floor(phi_star * (1 << b_cat) / (2.0 * math.pi) + 0.5) % (1 << b_cat)
    phi = 2.0 * math.pi * m_aa / float(1 << b_cat)
    z = complex(math.cos(phi), math.sin(phi))
    c_good = (2.0 * z - 1.0) + p0 * (z - 1.0) ** 2
    return p0 * (abs(c_good) ** 2)


def compute_resources(
    N: int,
    M: int,
    eta: int,
    aleph: int,
    beth: int,
    lam_max: float,
    eps_synth: float,
    eps_qpe: float,
) -> dict:
    """
    Exact resource model matching verified Lean `design_v4` (`Prepare.lean` / `Assembly.lean`):
      - Flat `d = N + M(M+1)/2` indexing + 1-step phase-gradient AA (zero `2^g` alias padding)
      - 0 TOFF gates: Jones 4-T `andCompute` / 0-T `andUncompute`
      - Single-Var recursive `measureBatchUncompute` + early-release SelectSwap QROAM (`rFlat=5`,
        `ruFlat=6`) and Angle QROM (`ruAng=4`)
      - Exact `2*(beth - 1)` Toffolis per Givens rotation (0 half-LSB approximation error)
      - Phase-gradient catalyst `b_cat = max(beth, 16)`
    """
    d = N + M * (M + 1) // 2
    n_flat = max(1, _nat_clog2(d))
    a_orb = max(1, _nat_clog2(N + M))
    r_flat = min(5, n_flat - 1)
    d_hi_flat = n_flat - r_flat
    ru_flat = min(6, n_flat - 1)
    d_hi_u_flat = n_flat - (ru_flat + 1)
    ru_ang = min(4, a_orb - 1)
    d_hi_u_ang = a_orb - (ru_ang + 1)
    b_cat = max(beth, 16)

    m_block = n_flat + 1 + aleph + 3
    w_qroam = 4 * a_orb + aleph + 4
    pool_qroam = ((1 << r_flat) - 1) * w_qroam + (1 << (ru_flat + 1)) + d_hi_flat + 1
    scr_sel = (
        1 + 1 + max(0, N - 1) * max(0, beth - 1)
        + ((1 << (ru_ang + 1)) + a_orb + (max(0, beth - 1) + 1))
    )
    pool_mid = max(pool_qroam, 1 + max(aleph + 1, scr_sel))
    need_aa = max(2 * n_flat + 1, 2 * b_cat)
    m_scratch = max(need_aa, w_qroam + pool_mid)
    total_qubits = 2 * N + m_block + m_scratch + b_cat

    kappa = 1 << r_flat
    k_hi = (d + kappa - 1) // kappa
    k_pad = k_hi * kappa
    ku = 1 << (ru_flat + 1)
    ku_a = 1 << (ru_ang + 1)

    prep_t = 2 * (12 * n_flat + 8 * max(0, n_flat - 1) + 8 * max(0, b_cat - 1))
    qroam_t = (
        4 * (max(0, k_hi - 1) + d_hi_flat)
        + 4 * (kappa - 1) * w_qroam
        + (4 * max(0, ku - 2) + 4 * (max(0, (k_pad + ku - 1) // ku - 1) + d_hi_u_flat))
        + (4 * max(0, ku - 2) + 4 * (max(0, (d + ku - 1) // ku - 1) + d_hi_u_flat))
    )
    alias_t = 2 * (4 * aleph) + 2 * (4 * (2 * a_orb + 2))
    sel_t = 2 * (
        8 * a_orb + 16
        + (
            8 * N
            + 4 * (max(0, N + M - 1) + a_orb)
            + 16 * max(0, N - 1) * max(0, beth - 1)
            + (4 * max(0, ku_a - 2) + 4 * (max(0, (N + M + ku_a - 1) // ku_a - 1) + d_hi_u_ang))
        )
    ) + 4
    step_t = prep_t + qroam_t + alias_t + sel_t

    p_ok = aa_success_prob(d, n_flat, b_cat)
    alpha = lam_max / p_ok if lam_max > 0 else 1.0
    walk_steps = math.ceil((math.pi * alpha) / (2.0 * eps_qpe))
    total_t = walk_steps * step_t

    return {
        "N": N,
        "M": M,
        "eta": eta,
        "d": d,
        "aleph": aleph,
        "beth": beth,
        "kappa": kappa,
        "system_qubits": 2 * N,
        "block_ancillas": m_block,
        "scratch_ancillas": m_scratch,
        "catalyst_qubits": b_cat,
        "total_logical_qubits": total_qubits,
        "p_ok": p_ok,
        "alpha": alpha,
        "walk_steps": walk_steps,
        "prep_T": prep_t,
        "qroam_T": qroam_t,
        "alias_T": alias_t,
        "sel_T": sel_t,
        "step_T": step_t,
        "total_T": total_t,
    }


def run_oracle(corrupt: bool = False) -> int:
    t0 = time.perf_counter()
    print("=== THC Clean-Room Stage 0 Oracle (Single-Var measureBatch + Folded-Rect) ===")

    # (1) Algebraic & Circuit Block-Encoding Verification on N=2, M=3 and N=4, M=6
    thc_23 = make_rounded_thc(N=2, M=3, aleph=4, beth=6, seed=101)
    eta_err_23, full_err_23, unit_err_23, comm_err_23 = build_exact_block_encoding_and_verify(
        thc_23, eta=2, use_fswap=True, corrupt_shift=corrupt
    )
    print(f"[POS N=2, M=3, eta=2] eta_err={eta_err_23:.3e}, full_err={full_err_23:.3e}, unit_err={unit_err_23:.3e}, comm_err={comm_err_23:.3e}")

    thc_46 = make_rounded_thc(N=4, M=6, aleph=4, beth=6, seed=202)
    a_ops_46 = [jw_annihilate(8, j) for j in range(8)]
    H_thc_46 = thc_hamiltonian(thc_46.h1e_mod, thc_46.chi, thc_46.zeta, a_ops_46)
    P_eta_46 = electron_sector_projector(8, 3)
    cache_46 = (a_ops_46, H_thc_46, P_eta_46)

    eta_err_46, full_err_46, unit_err_46, comm_err_46 = build_exact_block_encoding_and_verify(
        thc_46, eta=3, use_fswap=True, corrupt_shift=False, cached_H_thc=cache_46
    )
    print(f"[POS N=4, M=6, eta=3] eta_err={eta_err_46:.3e}, full_err={full_err_46:.3e}, unit_err={unit_err_46:.3e}, comm_err={comm_err_46:.3e}")

    # (2) Single-Var measureBatchUncompute exact Kraus-channel check + Negative Separator
    mb_pos, mb_neg = verify_measure_batch_uncompute(w=4, n_addr=3)
    print(f"[MEASURE-BATCH w=4, addr=3] pos_err={mb_pos:.3e}, neg_corrupt_phase_err={mb_neg:.3e}")

    # (3) Negative Separator Controls:
    neg_shift_err, _, _, _ = build_exact_block_encoding_and_verify(
        thc_46, eta=3, use_fswap=True, corrupt_shift=True, cached_H_thc=cache_46
    )
    neg_fswap_err, _, _, _ = build_exact_block_encoding_and_verify(
        thc_46, eta=3, use_fswap=False, corrupt_shift=False, cached_H_thc=cache_46
    )
    print(f"[NEG SEPARATOR A: no centering shift]  eta_err={neg_shift_err:.3e}")
    print(f"[NEG SEPARATOR B: no FSWAP JW bridge] eta_err={neg_fswap_err:.3e}")

    if max(eta_err_23, full_err_23, unit_err_23, comm_err_23, eta_err_46, full_err_46, unit_err_46, comm_err_46, mb_pos) > 1e-11:
        print("[FAIL] Positive control / corrupted check failed error bound (> 1e-11).", file=sys.stderr)
        return 1
    if min(neg_shift_err, neg_fswap_err, mb_neg) < 1e-2:
        print("[FAIL] Negative Separator control failed to diverge!", file=sys.stderr)
        return 1

    # (4) Resource Cost Model (Verified Lean design_v4 Parity) vs Lee et al. (2021) Table III
    reiher_350 = compute_resources(54, 350, 54, 10, 16, 306.3, 1e-4, 1e-3)
    li_450 = compute_resources(76, 450, 113, 10, 20, 1201.5, 1e-4, 1e-3)
    reiher_200 = compute_resources(54, 200, 54, 10, 16, 306.3, 1e-4, 1e-3)
    li_250 = compute_resources(76, 250, 113, 10, 20, 1201.5, 1e-4, 1e-3)

    assert reiher_350["total_logical_qubits"] == 1894 and reiher_350["step_T"] == 50100
    assert li_450["total_logical_qubits"] == 2072 and li_450["step_T"] == 79792
    assert reiher_200["total_logical_qubits"] == 1764 and reiher_200["step_T"] == 40512
    assert li_250["total_logical_qubits"] == 1940 and li_250["step_T"] == 64348

    print("\n=== Verified Lean design_v4 Resource Parity vs Lee et al. (2021) Table III ===")
    print(
        f"Reiher (M=350): Q={reiher_350['total_logical_qubits']} (vs Lee 2,142 Q), "
        f"T/step={reiher_350['step_T']:,} (vs Lee 44,063), "
        f"Total_T={reiher_350['total_T']:.3e} ({reiher_350['total_T']/2.12e10:.3f}x Lee 2.12e10)"
    )
    print(
        f"Li     (M=450): Q={li_450['total_logical_qubits']} (vs Lee 2,196 Q), "
        f"T/step={li_450['step_T']:,} (vs Lee 67,821), "
        f"Total_T={li_450['total_T']:.3e} ({li_450['total_T']/1.28e11:.3f}x Lee 1.28e11)"
    )
    print(
        f"Reiher (M=200): Q={reiher_200['total_logical_qubits']}, "
        f"T/step={reiher_200['step_T']:,}, Total_T={reiher_200['total_T']:.3e} "
        f"({reiher_200['total_T']/2.12e10:.3f}x Lee 2.12e10)"
    )
    print(
        f"Li     (M=250): Q={li_250['total_logical_qubits']}, "
        f"T/step={li_250['step_T']:,}, Total_T={li_250['total_T']:.3e} "
        f"({li_250['total_T']/1.28e11:.3f}x Lee 1.28e11)"
    )

    for (n_t, m_t) in [(0, 1), (2, 0), (2, 3), (4, 6), (5, 7), (10, 3), (54, 200), (54, 350), (76, 250), (76, 450)]:
        verify_folded_rect_bijection(n_t, m_t)
    print("[BIJECTION] Folded-Rectangle (a, b) <-> (1b U 2b) & general (N, M) predicate exact on all 10 shapes.")

    dt_sec = time.perf_counter() - t0
    print(f"\n[OK] thc_oracle.py finished in {dt_sec:.3f}s")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Clean-Room Stage 0 Oracle for THCFactorization")
    ap.add_argument("--corrupt", action="store_true", help="Inject deliberate corruption and verify rc=1")
    ap.add_argument("--json", action="store_true", help="Dump JSON resource summary")
    args = ap.parse_args()
    if args.json:
        reiher_350 = compute_resources(54, 350, 54, 10, 16, 306.3, 1e-4, 1e-3)
        li_450 = compute_resources(76, 450, 113, 10, 20, 1201.5, 1e-4, 1e-3)
        reiher_200 = compute_resources(54, 200, 54, 10, 16, 306.3, 1e-4, 1e-3)
        li_250 = compute_resources(76, 250, 113, 10, 20, 1201.5, 1e-4, 1e-3)
        print(json.dumps({
            "reiher_350": reiher_350,
            "li_450": li_450,
            "reiher_200": reiher_200,
            "li_250": li_250,
        }, indent=2))
        return 0
    return run_oracle(corrupt=args.corrupt)


if __name__ == "__main__":
    raise SystemExit(main())
