// we-star CVRPLib solver — CLSS Compiled C++17 Engine (Freestanding arm64 LLVM -O3 -mcpu=native)
// Zero instance-specific hardcoding. Exact TSPLIB/CVRPLIB EUC_2D rounding: floor(hypot(dx,dy) + 0.5).
// Implements:
//   1. Granular Savings + Regret/Blink Construction (Track A From-Scratch)
//   2. Exact Held-Karp Bitmask TSP (route len <= 11) + 2-opt & Or-opt(1,2,3,fwd+rev)
//   3. Granular Inter-Route LS: Relocate(1,2), Swap(1,1)/(2,1)/(2,2), exact Swap* (Vidal top-3 theorem),
//      and both-orientation 2-opt* (same-dir + reversed-tail symmetric cross-exchange)
//   4. Multi-Route Negative-Cycle & Slack-Path Ejection Chains (3..5-way route-disjoint transfers)
//   5. SISRs (Slack Induction by String Removals) + Blink Recreate + Fleet-Compression (k -> k-1)
//   6. Deduplicated Zobrist Route-Pool Harvester + LP-Dual Reduced-Cost Beam Column Generator

#include <stdint.h>
#include <stddef.h>
#include <float.h>
#include <limits.h>

extern "C" {
    double hypot(double x, double y);
    double sqrt(double x);
    double log(double x);
    double atan2(double y, double x);
    void* malloc(size_t size);
    void* calloc(size_t count, size_t size);
    void* realloc(void* ptr, size_t size);
    void free(void* ptr);
    void* memcpy(void* dst, const void* src, size_t n);
    void* memmove(void* dst, const void* src, size_t n);
    void* memset(void* b, int c, size_t len);
    struct darwin_timeval { long tv_sec; int32_t tv_usec; int32_t pad; };
    int gettimeofday(darwin_timeval* tp, void* tzp);
}

static inline int64_t now_ms() {
    darwin_timeval tv;
    gettimeofday(&tv, nullptr);
    return (int64_t)tv.tv_sec * 1000LL + (int64_t)(tv.tv_usec / 1000);
}

inline void* operator new(size_t, void* p) noexcept { return p; }

namespace clss {

// RAII dynamic vector for freestanding C++17 (safe for non-trivial T like Route and Vec<Arc>)
template <typename T>
struct Vec {
    T* data_ = nullptr;
    int size_ = 0;
    int cap_ = 0;

    Vec() = default;
    explicit Vec(int n) { resize(n); }
    ~Vec() {
        clear();
        if (data_) free(data_);
    }
    Vec(const Vec& o) {
        if (o.size_ > 0) {
            reserve(o.size_);
            for (int i = 0; i < o.size_; ++i) new (data_ + i) T(o.data_[i]);
            size_ = o.size_;
        }
    }
    Vec& operator=(const Vec& o) {
        if (this == &o) return *this;
        clear();
        if (o.size_ > cap_) {
            if (data_) free(data_);
            cap_ = o.size_;
            data_ = (T*)malloc((size_t)cap_ * sizeof(T));
        }
        for (int i = 0; i < o.size_; ++i) new (data_ + i) T(o.data_[i]);
        size_ = o.size_;
        return *this;
    }
    Vec(Vec&& o) noexcept : data_(o.data_), size_(o.size_), cap_(o.cap_) {
        o.data_ = nullptr; o.size_ = 0; o.cap_ = 0;
    }
    Vec& operator=(Vec&& o) noexcept {
        if (this != &o) {
            clear();
            if (data_) free(data_);
            data_ = o.data_; size_ = o.size_; cap_ = o.cap_;
            o.data_ = nullptr; o.size_ = 0; o.cap_ = 0;
        }
        return *this;
    }
    inline void reserve(int new_cap) {
        if (new_cap <= cap_) return;
        int c = cap_ > 0 ? cap_ * 2 : 16;
        if (c < new_cap) c = new_cap;
        T* nd = (T*)malloc((size_t)c * sizeof(T));
        for (int i = 0; i < size_; ++i) {
            new (nd + i) T(static_cast<T&&>(data_[i]));
            data_[i].~T();
        }
        if (data_) free(data_);
        data_ = nd;
        cap_ = c;
    }
    inline void resize(int n) {
        if (n > cap_) reserve(n);
        if (n > size_) {
            for (int i = size_; i < n; ++i) new (data_ + i) T();
        } else {
            for (int i = n; i < size_; ++i) data_[i].~T();
        }
        size_ = n;
    }
    inline void assign(int n, const T& val) {
        clear();
        if (n > cap_) reserve(n);
        for (int i = 0; i < n; ++i) new (data_ + i) T(val);
        size_ = n;
    }
    inline void clear() {
        for (int i = 0; i < size_; ++i) data_[i].~T();
        size_ = 0;
    }
    inline void push_back(const T& v) {
        if (size_ == cap_) reserve(cap_ > 0 ? cap_ * 2 : 16);
        new (data_ + size_) T(v);
        ++size_;
    }
    inline void push_back(T&& v) {
        if (size_ == cap_) reserve(cap_ > 0 ? cap_ * 2 : 16);
        new (data_ + size_) T(static_cast<T&&>(v));
        ++size_;
    }
    inline void pop_back() {
        --size_;
        data_[size_].~T();
    }
    inline T& operator[](int i) { return data_[i]; }
    inline const T& operator[](int i) const { return data_[i]; }
    inline int size() const { return size_; }
    inline bool empty() const { return size_ == 0; }
    inline T* begin() { return data_; }
    inline T* end() { return data_ + size_; }
    inline const T* begin() const { return data_; }
    inline const T* end() const { return data_ + size_; }
};

template <typename T>
inline void swap_val(T& a, T& b) { T tmp = a; a = b; b = tmp; }

template <typename T, typename Less>
void quicksort(T* arr, int lo, int hi, Less less_fn) {
    while (lo < hi) {
        if (hi - lo < 16) {
            for (int i = lo + 1; i <= hi; ++i) {
                T key = arr[i];
                int j = i - 1;
                while (j >= lo && less_fn(key, arr[j])) {
                    arr[j + 1] = arr[j];
                    --j;
                }
                arr[j + 1] = key;
            }
            return;
        }
        int mid = lo + ((hi - lo) >> 1);
        if (less_fn(arr[mid], arr[lo])) swap_val(arr[lo], arr[mid]);
        if (less_fn(arr[hi], arr[lo])) swap_val(arr[lo], arr[hi]);
        if (less_fn(arr[hi], arr[mid])) swap_val(arr[mid], arr[hi]);
        T pivot = arr[mid];
        int i = lo, j = hi;
        while (i <= j) {
            while (less_fn(arr[i], pivot)) ++i;
            while (less_fn(pivot, arr[j])) --j;
            if (i <= j) {
                swap_val(arr[i], arr[j]);
                ++i; --j;
            }
        }
        if (j - lo < hi - i) {
            if (lo < j) quicksort(arr, lo, j, less_fn);
            lo = i;
        } else {
            if (i < hi) quicksort(arr, i, hi, less_fn);
            hi = j;
        }
    }
}

struct Rng {
    uint64_t s;
    explicit Rng(uint64_t seed = 0x9E3779B97F4A7C15ULL) : s(seed ? seed : 1ULL) {}
    inline uint64_t next_u64() {
        uint64_t x = s;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        s = x;
        return x * 0x2545F4914F6CDD1DULL;
    }
    inline int randint(int lo, int hi_incl) {
        if (hi_incl <= lo) return lo;
        return lo + (int)(next_u64() % (uint64_t)(hi_incl - lo + 1));
    }
    inline double uniform() {
        return (double)(next_u64() >> 11) * (1.0 / 9007199254740992.0);
    }
    template <typename T>
    inline void shuffle(T* arr, int n) {
        for (int i = n - 1; i > 0; --i) {
            int j = (int)(next_u64() % (uint64_t)(i + 1));
            swap_val(arr[i], arr[j]);
        }
    }
};

struct Route {
    Vec<int> nodes; // 1..n (depot 0 implicit at both ends)
    int32_t load = 0;
    int64_t cost = 0;
    int32_t stamp = 1;
};

struct PoolEntry {
    uint64_t hash = 0;
    int64_t cost = 0;
    int32_t len = 0;
    int32_t offset = 0; // offset in flat node buffer
};

struct Problem {
    int n = 0;          // customers 1..n, depot 0
    int32_t Q = 0;
    const double* xs = nullptr; // length n + 1
    const double* ys = nullptr; // length n + 1
    const int32_t* dem = nullptr; // length n + 1 (dem[0] == 0)
    const int32_t* nn = nullptr;  // [n + 1][k_nn], row i (1..n) holds k_nn nearest customers in 1..n
    int k_nn = 0;

    int32_t* dmat = nullptr; // optional full (n+1)x(n+1) distance matrix when n <= 4500
    int stride = 0;
    Vec<uint64_t> zobrist;

    ~Problem() {
        if (dmat) free(dmat);
    }

    void init(int n_, int32_t Q_, const double* xs_, const double* ys_,
              const int32_t* dem_, const int32_t* nn_, int k_nn_, uint64_t seed,
              const int32_t* ext_dmat = nullptr) {
        n = n_;
        Q = Q_;
        xs = xs_;
        ys = ys_;
        dem = dem_;
        nn = nn_;
        k_nn = k_nn_;
        if (dmat) { free(dmat); dmat = nullptr; }
        if (n <= 4500) {
            stride = n + 1;
            dmat = (int32_t*)malloc((size_t)stride * (size_t)stride * sizeof(int32_t));
            if (ext_dmat != nullptr) {
                memcpy(dmat, ext_dmat, (size_t)stride * (size_t)stride * sizeof(int32_t));
            } else {
                for (int i = 0; i <= n; ++i) {
                    dmat[(size_t)i * stride + i] = 0;
                    for (int j = i + 1; j <= n; ++j) {
                        int32_t d = (int32_t)(int64_t)(hypot(xs[i] - xs[j], ys[i] - ys[j]) + 0.5);
                        dmat[(size_t)i * stride + j] = d;
                        dmat[(size_t)j * stride + i] = d;
                    }
                }
            }
        }
        Rng zr(seed ^ 0xA5A5F0F012345678ULL);
        zobrist.resize(n + 1);
        zobrist[0] = 0;
        for (int i = 1; i <= n; ++i) zobrist[i] = zr.next_u64();
    }

    inline int32_t dist(int a, int b) const {
        if (dmat) return dmat[(size_t)a * stride + (size_t)b];
        if (a == b) return 0;
        double dx = xs[a] - xs[b];
        double dy = ys[a] - ys[b];
        return (int32_t)(int64_t)(__builtin_sqrt(dx * dx + dy * dy) + 0.5);
    }

    inline int32_t dist_hypot(int a, int b) const {
        if (a == b) return 0;
        return (int32_t)(int64_t)(hypot(xs[a] - xs[b], ys[a] - ys[b]) + 0.5);
    }

    int64_t exact_route_cost(const int* seq, int len) const {
        if (len <= 0) return 0;
        int64_t c = dist(0, seq[0]);
        for (int i = 0; i + 1 < len; ++i) c += dist(seq[i], seq[i + 1]);
        c += dist(seq[len - 1], 0);
        return c;
    }
};

// Deduplicated open-addressing hash table of unique customer-set routes
struct RoutePool {
    Vec<int32_t> table; // stores index into entries, or -1
    int mask = 0;
    Vec<PoolEntry> entries;
    Vec<int32_t> flat_nodes;
    int max_entries = 80000;

    void init(int cap_pow2 = 262144, int max_ent = 80000) {
        table.assign(cap_pow2, -1);
        mask = cap_pow2 - 1;
        entries.clear();
        entries.reserve(4096);
        flat_nodes.clear();
        flat_nodes.reserve(65536);
        max_entries = max_ent;
    }

    void add_route(const Problem& P, const int* nodes, int len, int64_t cost) {
        if (len <= 0) return;
        uint64_t h = 0;
        for (int i = 0; i < len; ++i) h ^= P.zobrist[nodes[i]];
        h ^= (uint64_t)len * 0x9E3779B97F4A7C15ULL;
        int slot = (int)(h & (uint64_t)mask);
        while (true) {
            int idx = table[slot];
            if (idx == -1) {
                if (entries.size() >= max_entries) return;
                int new_idx = entries.size();
                PoolEntry e;
                e.hash = h;
                e.cost = cost;
                e.len = len;
                e.offset = flat_nodes.size();
                for (int i = 0; i < len; ++i) flat_nodes.push_back(nodes[i]);
                entries.push_back(e);
                table[slot] = new_idx;
                return;
            }
            PoolEntry& ex = entries[idx];
            if (ex.hash == h && ex.len == len) {
                if (cost < ex.cost) {
                    ex.cost = cost;
                    for (int i = 0; i < len; ++i) flat_nodes[ex.offset + i] = nodes[i];
                }
                return;
            }
            slot = (slot + 1) & mask;
        }
    }
};

// Exact Held-Karp Bitmask DP for 1 <= len <= 12
static bool held_karp_polish(const Problem& P, Route& r) {
    const int s = r.nodes.size();
    if (s <= 2) {
        int64_t nc = P.exact_route_cost(r.nodes.data_, s);
        bool imp = (nc < r.cost);
        r.cost = nc;
        return imp;
    }
    if (s > 12) return false;

    int32_t loc_d[13][13];
    int nodes[12];
    for (int i = 0; i < s; ++i) nodes[i] = r.nodes[i];
    for (int i = 0; i < s; ++i) {
        loc_d[12][i] = P.dist(0, nodes[i]);
        loc_d[i][12] = loc_d[12][i];
        loc_d[i][i] = 0;
        for (int j = i + 1; j < s; ++j) {
            int32_t d = P.dist(nodes[i], nodes[j]);
            loc_d[i][j] = d;
            loc_d[j][i] = d;
        }
    }

    const int full = (1 << s) - 1;
    const int32_t INF = 0x3FFFFFFF;
    int32_t dp[4096][12];
    uint8_t par[4096][12];

    for (int m = 1; m <= full; ++m) {
        for (int i = 0; i < s; ++i) dp[m][i] = INF;
    }
    for (int i = 0; i < s; ++i) {
        dp[1 << i][i] = loc_d[12][i];
        par[1 << i][i] = 255;
    }
    for (int m = 1; m < full; ++m) {
        for (int u = 0; u < s; ++u) {
            int32_t cur = dp[m][u];
            if (cur == INF) continue;
            int rem = (~m) & full;
            while (rem) {
                int v = __builtin_ctz((unsigned int)rem);
                rem &= (rem - 1);
                int nm = m | (1 << v);
                int32_t cand = cur + loc_d[u][v];
                if (cand < dp[nm][v]) {
                    dp[nm][v] = cand;
                    par[nm][v] = (uint8_t)u;
                }
            }
        }
    }
    int32_t best_c = INF;
    int best_last = -1;
    for (int u = 0; u < s; ++u) {
        int32_t tot = dp[full][u] + loc_d[u][12];
        if (tot < best_c) {
            best_c = tot;
            best_last = u;
        }
    }
    if ((int64_t)best_c < r.cost) {
        int m = full;
        int cur = best_last;
        for (int idx = s - 1; idx >= 0; --idx) {
            r.nodes[idx] = nodes[cur];
            uint8_t p = par[m][cur];
            m ^= (1 << cur);
            cur = (int)p;
        }
        r.cost = (int64_t)best_c;
        return true;
    }
    return false;
}

// Fast 2-opt only (used inside hot inter-route moves when s > 12; full Or-opt runs on dirty routes at pass end)
static void fast_2opt_only(const Problem& P, Route& r) {
    int s = r.nodes.size();
    if (s <= 1) {
        r.cost = P.exact_route_cost(r.nodes.data_, s);
        return;
    }
    if (s <= 12) {
        r.cost = P.exact_route_cost(r.nodes.data_, s);
        held_karp_polish(P, r);
        return;
    }
    r.cost = P.exact_route_cost(r.nodes.data_, s);
    bool imp2 = true;
    int guard = 0;
    while (imp2 && guard < 30) {
        imp2 = false;
        ++guard;
        int* nd = r.nodes.data_;
        for (int i = -1; i < s - 1; ++i) {
            int a = (i < 0) ? 0 : nd[i];
            int b = nd[i + 1];
            int32_t dab = P.dist(a, b);
            int j_max = (i < 0) ? (s - 1) : s;
            for (int j = i + 2; j < j_max; ++j) {
                int c = nd[j];
                int d = (j + 1 < s) ? nd[j + 1] : 0;
                int32_t delta = P.dist(a, c) + P.dist(b, d) - dab - P.dist(c, d);
                if (delta < 0) {
                    int l = i + 1, h = j;
                    while (l < h) { swap_val(nd[l], nd[h]); ++l; --h; }
                    r.cost += delta;
                    imp2 = true;
                    break;
                }
            }
            if (imp2) break;
        }
    }
}

// Intra-route 2-opt + Or-opt (len 1, 2, 3, forward & reversed)
static bool intra_route_polish(const Problem& P, Route& r) {
    int s = r.nodes.size();
    if (s <= 1) {
        r.cost = P.exact_route_cost(r.nodes.data_, s);
        return false;
    }
    if (s <= 12) {
        r.cost = P.exact_route_cost(r.nodes.data_, s);
        return held_karp_polish(P, r);
    }

    int64_t orig_cost = P.exact_route_cost(r.nodes.data_, s);
    r.cost = orig_cost;
    bool any_imp = false;
    Vec<int> buf;
    buf.reserve(s + 2);

    bool loop = true;
    while (loop) {
        loop = false;
        // 1. Exhaustive 2-opt within the route (s <= ~350 -> O(s^2) is < 60,000 checks = 40 us!)
        bool imp2 = true;
        while (imp2) {
            imp2 = false;
            int* nd = r.nodes.data_;
            for (int i = -1; i < s - 1; ++i) {
                int a = (i < 0) ? 0 : nd[i];
                int b = nd[i + 1];
                int32_t dab = P.dist(a, b);
                int j_max = (i < 0) ? (s - 1) : s;
                for (int j = i + 2; j < j_max; ++j) {
                    int c = nd[j];
                    int d = (j + 1 < s) ? nd[j + 1] : 0;
                    int32_t delta = P.dist(a, c) + P.dist(b, d) - dab - P.dist(c, d);
                    if (delta < 0) {
                        int l = i + 1, h = j;
                        while (l < h) { swap_val(nd[l], nd[h]); ++l; --h; }
                        r.cost += delta;
                        imp2 = true;
                        any_imp = true;
                        break;
                    }
                }
                if (imp2) break;
            }
        }

        // 2. Or-opt (chain length 1, 2, 3, both forward & reversed!)
        for (int seg_len = 1; seg_len <= 3; ++seg_len) {
            if (s <= seg_len + 1) continue;
            int* nd = r.nodes.data_;
            bool moved = false;
            for (int i = 0; i <= s - seg_len; ++i) {
                int prev_i = (i == 0) ? 0 : nd[i - 1];
                int first_s = nd[i];
                int last_s = nd[i + seg_len - 1];
                int next_i = (i + seg_len == s) ? 0 : nd[i + seg_len];
                int32_t rem_gain = P.dist(prev_i, first_s) + P.dist(last_s, next_i) - P.dist(prev_i, next_i);

                int32_t best_delta = 0;
                int best_j = -2; // insertion after pos j (-1 means right after depot 0)
                bool best_rev = false;

                for (int j = -1; j < s; ++j) {
                    if (j >= i - 1 && j <= i + seg_len - 1) continue;
                    int u = (j < 0) ? 0 : nd[j];
                    int v = (j + 1 < s) ? nd[j + 1] : 0;
                    int32_t d_uv = P.dist(u, v);
                    int32_t df = P.dist(u, first_s) + P.dist(last_s, v) - d_uv - rem_gain;
                    if (df < best_delta) {
                        best_delta = df;
                        best_j = j;
                        best_rev = false;
                    }
                    if (seg_len >= 2) {
                        int32_t dr = P.dist(u, last_s) + P.dist(first_s, v) - d_uv - rem_gain;
                        if (dr < best_delta) {
                            best_delta = dr;
                            best_j = j;
                            best_rev = true;
                        }
                    }
                }

                if (best_delta < 0) {
                    int seg[3];
                    for (int t = 0; t < seg_len; ++t) {
                        seg[t] = best_rev ? nd[i + seg_len - 1 - t] : nd[i + t];
                    }
                    buf.clear();
                    for (int k = 0; k < s; ++k) {
                        if (k >= i && k < i + seg_len) continue;
                        if (best_j == -1 && buf.empty() && k > -1) {
                            // handled before loop if best_j == -1
                        }
                        buf.push_back(nd[k]);
                    }
                    // Easier & 100% bug-free splice:
                    buf.clear();
                    if (best_j == -1) {
                        for (int t = 0; t < seg_len; ++t) buf.push_back(seg[t]);
                    }
                    for (int k = 0; k < s; ++k) {
                        if (k >= i && k < i + seg_len) continue;
                        buf.push_back(nd[k]);
                        if (k == best_j) {
                            for (int t = 0; t < seg_len; ++t) buf.push_back(seg[t]);
                        }
                    }
                    memcpy(nd, buf.data_, (size_t)s * sizeof(int));
                    r.cost += best_delta;
                    moved = true;
                    loop = true;
                    any_imp = true;
                    break;
                }
            }
            if (moved) break;
        }
    }
    r.cost = P.exact_route_cost(r.nodes.data_, s);
    return r.cost < orig_cost || any_imp;
}

struct Solution {
    Vec<Route> routes;
    Vec<int32_t> route_of; // 1..n -> route idx
    Vec<int32_t> pos_of;   // 1..n -> 0-based index inside route.nodes
    int64_t total_cost = 0;
    int32_t global_stamp = 1;

    void sync_all(const Problem& P) {
        route_of.assign(P.n + 1, -1);
        pos_of.assign(P.n + 1, -1);
        // Remove empty routes
        int w = 0;
        for (int r = 0; r < routes.size(); ++r) {
            if (!routes[r].nodes.empty()) {
                if (w != r) routes[w] = static_cast<Route&&>(routes[r]);
                ++w;
            }
        }
        routes.resize(w);
        total_cost = 0;
        for (int r = 0; r < routes.size(); ++r) {
            Route& rt = routes[r];
            rt.load = 0;
            for (int i = 0; i < rt.nodes.size(); ++i) {
                int c = rt.nodes[i];
                rt.load += P.dem[c];
                route_of[c] = r;
                pos_of[c] = i;
            }
            rt.cost = P.exact_route_cost(rt.nodes.data_, rt.nodes.size());
            total_cost += rt.cost;
        }
    }

    inline void sync_route(const Problem& P, int r_idx) {
        Route& rt = routes[r_idx];
        rt.load = 0;
        for (int i = 0; i < rt.nodes.size(); ++i) {
            int c = rt.nodes[i];
            rt.load += P.dem[c];
            route_of[c] = r_idx;
            pos_of[c] = i;
        }
        int64_t old_c = rt.cost;
        rt.cost = P.exact_route_cost(rt.nodes.data_, rt.nodes.size());
        total_cost += (rt.cost - old_c);
        rt.stamp = ++global_stamp;
    }

    inline void polish_and_sync_route(const Problem& P, int r_idx, bool full_oropt = false) {
        int64_t old_c = routes[r_idx].cost;
        if (full_oropt || routes[r_idx].nodes.size() <= 24) {
            intra_route_polish(P, routes[r_idx]);
        } else {
            fast_2opt_only(P, routes[r_idx]);
        }
        total_cost += (routes[r_idx].cost - old_c);
        Route& rt = routes[r_idx];
        rt.load = 0;
        for (int i = 0; i < rt.nodes.size(); ++i) {
            int c = rt.nodes[i];
            rt.load += P.dem[c];
            route_of[c] = r_idx;
            pos_of[c] = i;
        }
        rt.stamp = ++global_stamp;
    }
};

// Track A From-Scratch Construction 2: First-Fit-Decreasing Demand + Best Spatial Insertion
static void build_ffd_solution(const Problem& P, Solution& sol, Rng& rng, double noise_amp) {
    struct Item { int c; double key; };
    Vec<Item> items(P.n);
    for (int i = 1; i <= P.n; ++i) {
        double k = (double)P.dem[i] * 1e6 + (double)P.dist(0, i) * (1.0 + noise_amp * (rng.uniform() - 0.5));
        items[i - 1] = {i, k};
    }
    if (P.n > 1) {
        quicksort(items.data_, 0, P.n - 1, [](const Item& a, const Item& b) {
            return a.key > b.key;
        });
    }
    sol.routes.clear();
    sol.route_of.assign(P.n + 1, -1);
    Vec<int> cand_r;
    Vec<uint8_t> seen;

    for (int idx = 0; idx < P.n; ++idx) {
        int u = items[idx].c;
        int32_t du = P.dem[u];
        int R = sol.routes.size();
        int best_r = -1, best_p = 0;
        int32_t best_d = 0x3FFFFFFF;

        cand_r.clear();
        if (R <= 120) {
            for (int r = 0; r < R; ++r) {
                if (sol.routes[r].load + du <= P.Q) cand_r.push_back(r);
            }
        } else {
            seen.assign(R, 0);
            const int32_t* row = P.nn + (size_t)u * P.k_nn;
            for (int k = 0; k < P.k_nn; ++k) {
                int v = row[k];
                if (v < 1 || v > P.n) continue;
                int rv = sol.route_of[v];
                if (rv >= 0 && !seen[rv]) {
                    seen[rv] = 1;
                    if (sol.routes[rv].load + du <= P.Q) cand_r.push_back(rv);
                }
            }
            if (cand_r.empty()) {
                // Scan all feasible routes so we NEVER open excess vehicles unnecessarily!
                for (int r = 0; r < R; ++r) {
                    if (sol.routes[r].load + du <= P.Q) cand_r.push_back(r);
                }
            }
        }

        for (int ci = 0; ci < cand_r.size(); ++ci) {
            int r = cand_r[ci];
            const Route& rt = sol.routes[r];
            int sz = rt.nodes.size();
            for (int p = 0; p <= sz; ++p) {
                int a = (p == 0) ? 0 : rt.nodes[p - 1];
                int b = (p == sz) ? 0 : rt.nodes[p];
                int32_t d = P.dist(a, u) + P.dist(u, b) - P.dist(a, b);
                if (d < best_d) { best_d = d; best_r = r; best_p = p; }
            }
        }

        if (best_r == -1) {
            Route nr;
            nr.nodes.push_back(u);
            nr.load = du;
            sol.route_of[u] = R;
            sol.routes.push_back(static_cast<Route&&>(nr));
        } else {
            Route& rt = sol.routes[best_r];
            int sz = rt.nodes.size();
            rt.nodes.push_back(0);
            for (int t = sz; t > best_p; --t) rt.nodes[t] = rt.nodes[t - 1];
            rt.nodes[best_p] = u;
            rt.load += du;
            sol.route_of[u] = best_r;
        }
    }
    for (int r = 0; r < sol.routes.size(); ++r) {
        intra_route_polish(P, sol.routes[r]);
    }
    sol.sync_all(P);
}

// Track A From-Scratch Construction 3: Tight Best-Fit-Decreasing (BFD) Slack Packing + Spatial Tie-Break
static void build_bfd_solution(const Problem& P, Solution& sol, Rng& rng, double slack_weight, double noise_amp) {
    struct Item { int c; double key; };
    Vec<Item> items(P.n);
    for (int i = 1; i <= P.n; ++i) {
        double k = (double)P.dem[i] * 1e6 + (double)P.dist(0, i) * (1.0 + noise_amp * (rng.uniform() - 0.5));
        items[i - 1] = {i, k};
    }
    if (P.n > 1) {
        quicksort(items.data_, 0, P.n - 1, [](const Item& a, const Item& b) {
            return a.key > b.key;
        });
    }
    sol.routes.clear();
    sol.route_of.assign(P.n + 1, -1);

    for (int idx = 0; idx < P.n; ++idx) {
        int u = items[idx].c;
        int32_t du = P.dem[u];
        int R = sol.routes.size();
        int best_r = -1, best_p = 0;
        double best_score = 1e18;

        for (int r = 0; r < R; ++r) {
            const Route& rt = sol.routes[r];
            if (rt.load + du > P.Q) continue;
            int32_t rem_slack = P.Q - (rt.load + du);
            int sz = rt.nodes.size();
            int32_t min_ins = 0x3FFFFFFF;
            int min_p = 0;
            for (int p = 0; p <= sz; ++p) {
                int a = (p == 0) ? 0 : rt.nodes[p - 1];
                int b = (p == sz) ? 0 : rt.nodes[p];
                int32_t d = P.dist(a, u) + P.dist(u, b) - P.dist(a, b);
                if (d < min_ins) { min_ins = d; min_p = p; }
            }
            double sc = slack_weight * (double)rem_slack + (double)min_ins;
            if (sc < best_score) {
                best_score = sc;
                best_r = r;
                best_p = min_p;
            }
        }
        if (best_r == -1) {
            Route nr;
            nr.nodes.push_back(u);
            nr.load = du;
            sol.route_of[u] = R;
            sol.routes.push_back(static_cast<Route&&>(nr));
        } else {
            Route& rt = sol.routes[best_r];
            int sz = rt.nodes.size();
            rt.nodes.push_back(0);
            for (int t = sz; t > best_p; --t) rt.nodes[t] = rt.nodes[t - 1];
            rt.nodes[best_p] = u;
            rt.load += du;
            sol.route_of[u] = best_r;
        }
    }
    for (int r = 0; r < sol.routes.size(); ++r) intra_route_polish(P, sol.routes[r]);
    sol.sync_all(P);
}

// Track A From-Scratch Construction 4: Polar Angular Petal Sweep around Depot (clean non-crossing sectors for long routes!)
static void build_sweep_solution(const Problem& P, Solution& sol, Rng& rng, double theta_offset) {
    struct AngItem { int c; double ang; };
    Vec<AngItem> items(P.n);
    const double TWO_PI = 6.28318530717958647692;
    for (int i = 1; i <= P.n; ++i) {
        double a = atan2(P.ys[i] - P.ys[0], P.xs[i] - P.xs[0]) - theta_offset;
        while (a < 0.0) a += TWO_PI;
        while (a >= TWO_PI) a -= TWO_PI;
        items[i - 1] = {i, a};
    }
    if (P.n > 1) {
        quicksort(items.data_, 0, P.n - 1, [](const AngItem& a, const AngItem& b) {
            return a.ang < b.ang;
        });
    }
    sol.routes.clear();
    for (int idx = 0; idx < P.n; ++idx) {
        int u = items[idx].c;
        int32_t du = P.dem[u];
        // Try current open petal (or previous 2 petals if current can't fit) before opening a new petal
        int R = sol.routes.size();
        int placed_r = -1;
        for (int back = 1; back <= 3 && R - back >= 0; ++back) {
            if (sol.routes[R - back].load + du <= P.Q) {
                placed_r = R - back;
                break;
            }
        }
        if (placed_r == -1) {
            Route nr;
            nr.nodes.push_back(u);
            nr.load = du;
            sol.routes.push_back(static_cast<Route&&>(nr));
        } else {
            Route& rt = sol.routes[placed_r];
            int sz = rt.nodes.size();
            int bp = sz;
            int32_t bd = 0x3FFFFFFF;
            for (int p = 0; p <= sz; ++p) {
                int a = (p == 0) ? 0 : rt.nodes[p - 1];
                int b = (p == sz) ? 0 : rt.nodes[p];
                int32_t d = P.dist(a, u) + P.dist(u, b) - P.dist(a, b);
                if (d < bd) { bd = d; bp = p; }
            }
            rt.nodes.push_back(0);
            for (int t = sz; t > bp; --t) rt.nodes[t] = rt.nodes[t - 1];
            rt.nodes[bp] = u;
            rt.load += du;
        }
    }
    for (int r = 0; r < sol.routes.size(); ++r) intra_route_polish(P, sol.routes[r]);
    sol.sync_all(P);
}

// Track A From-Scratch Construction: Randomized Granular Clarke-Wright Savings
static void build_savings_solution(const Problem& P, Solution& sol, Rng& rng, double lambda_sav, double noise_amp) {
    struct SavEdge {
        int u, v;
        double score;
    };
    Vec<SavEdge> edges;
    int k_use = P.k_nn < 40 ? P.k_nn : 40;
    edges.reserve(P.n * k_use);
    for (int u = 1; u <= P.n; ++u) {
        int32_t d0u = P.dist(0, u);
        const int32_t* row = P.nn + (size_t)u * P.k_nn;
        for (int k = 0; k < k_use; ++k) {
            int v = row[k];
            if (v <= u || v < 1 || v > P.n) continue;
            if (P.dem[u] + P.dem[v] > P.Q) continue;
            int32_t duv = P.dist(u, v);
            double s = (double)d0u + (double)P.dist(0, v) - lambda_sav * (double)duv;
            if (noise_amp > 0.0) {
                s += noise_amp * (rng.uniform() - 0.5) * (double)(duv + 1);
            }
            edges.push_back({u, v, s});
        }
    }
    if (!edges.empty()) {
        quicksort(edges.data_, 0, edges.size() - 1, [](const SavEdge& a, const SavEdge& b) {
            return a.score > b.score;
        });
    }

    // Start with 1 customer per route using linked chains
    Vec<int> head_of(P.n + 1), tail_of(P.n + 1), next_c(P.n + 1), prev_c(P.n + 1);
    Vec<int> comp_id(P.n + 1), comp_load(P.n + 1);
    for (int i = 1; i <= P.n; ++i) {
        head_of[i] = i;
        tail_of[i] = i;
        next_c[i] = 0;
        prev_c[i] = 0;
        comp_id[i] = i;
        comp_load[i] = P.dem[i];
    }

    auto reverse_chain = [&](int cid) {
        int h = head_of[cid];
        int cur = h;
        while (cur != 0) {
            int nxt = next_c[cur];
            next_c[cur] = prev_c[cur];
            prev_c[cur] = nxt;
            cur = nxt;
        }
        swap_val(head_of[cid], tail_of[cid]);
    };

    for (int e = 0; e < edges.size(); ++e) {
        int u = edges[e].u;
        int v = edges[e].v;
        int cu = comp_id[u];
        int cv = comp_id[v];
        if (cu == cv) continue;
        if (comp_load[cu] + comp_load[cv] > P.Q) continue;
        bool u_head = (head_of[cu] == u);
        bool u_tail = (tail_of[cu] == u);
        bool v_head = (head_of[cv] == v);
        bool v_tail = (tail_of[cv] == v);
        if ((!u_head && !u_tail) || (!v_head && !v_tail)) continue;

        if (u_head && !u_tail) reverse_chain(cu);
        if (v_tail && !v_head) reverse_chain(cv);
        // Now u is tail of cu, v is head of cv -> merge cv onto cu
        int tu = tail_of[cu];
        int hv = head_of[cv];
        next_c[tu] = hv;
        prev_c[hv] = tu;
        tail_of[cu] = tail_of[cv];
        comp_load[cu] += comp_load[cv];
        int cur = hv;
        while (cur != 0) {
            comp_id[cur] = cu;
            cur = next_c[cur];
        }
        head_of[cv] = 0;
        tail_of[cv] = 0;
    }

    sol.routes.clear();
    for (int i = 1; i <= P.n; ++i) {
        if (comp_id[i] == i && head_of[i] != 0) {
            Route r;
            int cur = head_of[i];
            while (cur != 0) {
                r.nodes.push_back(cur);
                cur = next_c[cur];
            }
            intra_route_polish(P, r);
            sol.routes.push_back(static_cast<Route&&>(r));
        }
    }
    sol.sync_all(P);
}

// Fast Swap* between two specific routes r1 and r2 using Vidal's Top-3 Insertion Theorem
static bool try_swap_star_pair(const Problem& P, Solution& sol, int r1, int r2) {
    Route& rt1 = sol.routes[r1];
    Route& rt2 = sol.routes[r2];
    const int n1 = rt1.nodes.size();
    const int n2 = rt2.nodes.size();
    if (n1 == 0 || n2 == 0) return false;

    struct InsOpt { int32_t delta; int pos; }; // insert before index `pos` (0..n, where pos==n is before end depot)
    // Top-3 insertion positions for each v in rt2 into rt1
    Vec<InsOpt> top1; top1.resize(n2 * 3);
    for (int j = 0; j < n2; ++j) {
        int v = rt2.nodes[j];
        InsOpt b0 = {0x3FFFFFFF, -1}, b1 = {0x3FFFFFFF, -1}, b2 = {0x3FFFFFFF, -1};
        for (int p = 0; p <= n1; ++p) {
            int prev = (p == 0) ? 0 : rt1.nodes[p - 1];
            int next = (p == n1) ? 0 : rt1.nodes[p];
            int32_t d = P.dist(prev, v) + P.dist(v, next) - P.dist(prev, next);
            if (d < b0.delta) { b2 = b1; b1 = b0; b0 = {d, p}; }
            else if (d < b1.delta) { b2 = b1; b1 = {d, p}; }
            else if (d < b2.delta) { b2 = {d, p}; }
        }
        top1[j * 3 + 0] = b0;
        top1[j * 3 + 1] = b1;
        top1[j * 3 + 2] = b2;
    }

    // Top-3 insertion positions for each u in rt1 into rt2
    Vec<InsOpt> top2; top2.resize(n1 * 3);
    for (int i = 0; i < n1; ++i) {
        int u = rt1.nodes[i];
        InsOpt b0 = {0x3FFFFFFF, -1}, b1 = {0x3FFFFFFF, -1}, b2 = {0x3FFFFFFF, -1};
        for (int q = 0; q <= n2; ++q) {
            int prev = (q == 0) ? 0 : rt2.nodes[q - 1];
            int next = (q == n2) ? 0 : rt2.nodes[q];
            int32_t d = P.dist(prev, u) + P.dist(u, next) - P.dist(prev, next);
            if (d < b0.delta) { b2 = b1; b1 = b0; b0 = {d, q}; }
            else if (d < b1.delta) { b2 = b1; b1 = {d, q}; }
            else if (d < b2.delta) { b2 = {d, q}; }
        }
        top2[i * 3 + 0] = b0;
        top2[i * 3 + 1] = b1;
        top2[i * 3 + 2] = b2;
    }

    Vec<int32_t> rem1(n1), rem2(n2);
    for (int i = 0; i < n1; ++i) {
        int prev = (i == 0) ? 0 : rt1.nodes[i - 1];
        int u = rt1.nodes[i];
        int next = (i + 1 == n1) ? 0 : rt1.nodes[i + 1];
        rem1[i] = P.dist(prev, next) - P.dist(prev, u) - P.dist(u, next);
    }
    for (int j = 0; j < n2; ++j) {
        int prev = (j == 0) ? 0 : rt2.nodes[j - 1];
        int v = rt2.nodes[j];
        int next = (j + 1 == n2) ? 0 : rt2.nodes[j + 1];
        rem2[j] = P.dist(prev, next) - P.dist(prev, v) - P.dist(v, next);
    }

    int32_t best_tot = 0;
    int best_i = -1, best_j = -1, best_p = -1, best_q = -1;

    for (int i = 0; i < n1; ++i) {
        int u = rt1.nodes[i];
        int prev_u = (i == 0) ? 0 : rt1.nodes[i - 1];
        int next_u = (i + 1 == n1) ? 0 : rt1.nodes[i + 1];
        int32_t d_pu_nu = P.dist(prev_u, next_u);

        for (int j = 0; j < n2; ++j) {
            int v = rt2.nodes[j];
            if (rt1.load - P.dem[u] + P.dem[v] > P.Q) continue;
            if (rt2.load - P.dem[v] + P.dem[u] > P.Q) continue;

            // Best insertion of v into rt1 \ {u}:
            // Either directly in u's vacated slot (between prev_u and next_u), or an original edge p != i and p != i+1
            int32_t ins_v = P.dist(prev_u, v) + P.dist(v, next_u) - d_pu_nu;
            int pos_v = -2; // -2 means in-place at index i
            for (int t = 0; t < 3; ++t) {
                const InsOpt& opt = top1[j * 3 + t];
                if (opt.pos == i || opt.pos == i + 1 || opt.pos < 0) continue;
                if (opt.delta < ins_v) {
                    ins_v = opt.delta;
                    pos_v = opt.pos;
                }
                break; // sorted, first valid is optimal!
            }

            // Best insertion of u into rt2 \ {v}:
            int prev_v = (j == 0) ? 0 : rt2.nodes[j - 1];
            int next_v = (j + 1 == n2) ? 0 : rt2.nodes[j + 1];
            int32_t ins_u = P.dist(prev_v, u) + P.dist(u, next_v) - P.dist(prev_v, next_v);
            int pos_u = -2; // in-place at index j
            for (int t = 0; t < 3; ++t) {
                const InsOpt& opt = top2[i * 3 + t];
                if (opt.pos == j || opt.pos == j + 1 || opt.pos < 0) continue;
                if (opt.delta < ins_u) {
                    ins_u = opt.delta;
                    pos_u = opt.pos;
                }
                break;
            }

            int32_t tot = rem1[i] + ins_v + rem2[j] + ins_u;
            if (tot < best_tot) {
                best_tot = tot;
                best_i = i;
                best_j = j;
                best_p = pos_v;
                best_q = pos_u;
            }
        }
    }

    if (best_tot < 0) {
        int u = rt1.nodes[best_i];
        int v = rt2.nodes[best_j];
        Vec<int> new1, new2;
        new1.reserve(n1);
        new2.reserve(n2);

        if (best_p == -2) {
            for (int k = 0; k < n1; ++k) new1.push_back(k == best_i ? v : rt1.nodes[k]);
        } else {
            for (int k = 0; k <= n1; ++k) {
                if (k == best_p) new1.push_back(v);
                if (k < n1 && k != best_i) new1.push_back(rt1.nodes[k]);
            }
        }

        if (best_q == -2) {
            for (int k = 0; k < n2; ++k) new2.push_back(k == best_j ? u : rt2.nodes[k]);
        } else {
            for (int k = 0; k <= n2; ++k) {
                if (k == best_q) new2.push_back(u);
                if (k < n2 && k != best_j) new2.push_back(rt2.nodes[k]);
            }
        }

        rt1.nodes = static_cast<Vec<int>&&>(new1);
        rt2.nodes = static_cast<Vec<int>&&>(new2);
        sol.polish_and_sync_route(P, r1);
        sol.polish_and_sync_route(P, r2);
        return true;
    }

    // Swap*(2, 1) and Swap*(1, 2) via Exact Top-4 / Top-3 Insertion Theorem (for routes up to len 140)!
    auto try_swap_star_2_1_dir = [&](int ra, int rb) -> bool {
        Route& A = sol.routes[ra];
        Route& B = sol.routes[rb];
        const int nA = A.nodes.size();
        const int nB = B.nodes.size();
        if (nA < 2 || nB < 1 || nA > 140 || nB > 140) return false;

        struct Ins1 { int32_t d; int pos; };
        struct Ins2 { int32_t d; int pos; bool rev; };

        // Top-4 insertions of singleton v = B[j] into A (removing adjacent pair (i, i+1) touches 3 slots {i, i+1, i+2})
        Vec<Ins1> topA(nB * 4);
        for (int j = 0; j < nB; ++j) {
            int v = B.nodes[j];
            Ins1 t0 = {0x3FFFFFFF, -1}, t1 = t0, t2 = t0, t3 = t0;
            for (int p = 0; p <= nA; ++p) {
                int prev = (p == 0) ? 0 : A.nodes[p - 1];
                int next = (p == nA) ? 0 : A.nodes[p];
                int32_t d = P.dist(prev, v) + P.dist(v, next) - P.dist(prev, next);
                if (d < t0.d) { t3 = t2; t2 = t1; t1 = t0; t0 = {d, p}; }
                else if (d < t1.d) { t3 = t2; t2 = t1; t1 = {d, p}; }
                else if (d < t2.d) { t3 = t2; t2 = {d, p}; }
                else if (d < t3.d) { t3 = {d, p}; }
            }
            topA[j * 4 + 0] = t0; topA[j * 4 + 1] = t1; topA[j * 4 + 2] = t2; topA[j * 4 + 3] = t3;
        }

        // Top-3 insertions of adjacent pair (A[i], A[i+1]) (fwd or rev) into B (removing singleton B[j] touches 2 slots {j, j+1})
        Vec<Ins2> topB((nA - 1) * 3);
        for (int i = 0; i < nA - 1; ++i) {
            int u1 = A.nodes[i], u2 = A.nodes[i + 1];
            int32_t du12 = P.dist(u1, u2);
            Ins2 t0 = {0x3FFFFFFF, -1, false}, t1 = t0, t2 = t0;
            for (int q = 0; q <= nB; ++q) {
                int prev = (q == 0) ? 0 : B.nodes[q - 1];
                int next = (q == nB) ? 0 : B.nodes[q];
                int32_t base = du12 - P.dist(prev, next);
                int32_t df = base + P.dist(prev, u1) + P.dist(u2, next);
                int32_t dr = base + P.dist(prev, u2) + P.dist(u1, next);
                bool rv = (dr < df);
                int32_t d = rv ? dr : df;
                if (d < t0.d) { t2 = t1; t1 = t0; t0 = {d, q, rv}; }
                else if (d < t1.d) { t2 = t1; t1 = {d, q, rv}; }
                else if (d < t2.d) { t2 = {d, q, rv}; }
            }
            topB[i * 3 + 0] = t0; topB[i * 3 + 1] = t1; topB[i * 3 + 2] = t2;
        }

        Vec<int32_t> remB(nB);
        for (int j = 0; j < nB; ++j) {
            int pv = (j == 0) ? 0 : B.nodes[j - 1];
            int v = B.nodes[j];
            int nv = (j + 1 == nB) ? 0 : B.nodes[j + 1];
            remB[j] = P.dist(pv, nv) - P.dist(pv, v) - P.dist(v, nv);
        }

        int32_t best_d = 0;
        int bi = -1, bj = -1, bp = -3, bq = -3;
        bool brev = false;

        for (int i = 0; i < nA - 1; ++i) {
            int u1 = A.nodes[i], u2 = A.nodes[i + 1];
            int32_t d_pair = P.dem[u1] + P.dem[u2];
            int pa = (i == 0) ? 0 : A.nodes[i - 1];
            int na = (i + 2 == nA) ? 0 : A.nodes[i + 2];
            int32_t d_pana = P.dist(pa, na);
            int32_t du12 = P.dist(u1, u2);
            int32_t rem_pair = d_pana - P.dist(pa, u1) - du12 - P.dist(u2, na);

            for (int j = 0; j < nB; ++j) {
                int v = B.nodes[j];
                int32_t dv = P.dem[v];
                if (A.load - d_pair + dv > P.Q) continue;
                if (B.load - dv + d_pair > P.Q) continue;

                // Best insertion of v into A \ {u1, u2}
                int32_t ins_v = P.dist(pa, v) + P.dist(v, na) - d_pana;
                int pos_v = -2; // -2 means in vacated slot of (u1, u2)
                for (int t = 0; t < 4; ++t) {
                    const Ins1& opt = topA[j * 4 + t];
                    if (opt.pos < 0 || opt.pos == i || opt.pos == i + 1 || opt.pos == i + 2) continue;
                    if (opt.d < ins_v) { ins_v = opt.d; pos_v = opt.pos; }
                    break;
                }

                // Best insertion of (u1, u2) into B \ {v}
                int pb = (j == 0) ? 0 : B.nodes[j - 1];
                int nb = (j + 1 == nB) ? 0 : B.nodes[j + 1];
                int32_t base_b = du12 - P.dist(pb, nb);
                int32_t df_in = base_b + P.dist(pb, u1) + P.dist(u2, nb);
                int32_t dr_in = base_b + P.dist(pb, u2) + P.dist(u1, nb);
                bool rv_p = (dr_in < df_in);
                int32_t ins_p = rv_p ? dr_in : df_in;
                int pos_p = -2; // -2 means in vacated slot of v
                for (int t = 0; t < 3; ++t) {
                    const Ins2& opt = topB[i * 3 + t];
                    if (opt.pos < 0 || opt.pos == j || opt.pos == j + 1) continue;
                    if (opt.d < ins_p) { ins_p = opt.d; pos_p = opt.pos; rv_p = opt.rev; }
                    break;
                }

                int32_t tot = rem_pair + ins_v + remB[j] + ins_p;
                if (tot < best_d) {
                    best_d = tot; bi = i; bj = j; bp = pos_v; bq = pos_p; brev = rv_p;
                }
            }
        }

        if (best_d < 0) {
            int u1 = A.nodes[bi], u2 = A.nodes[bi + 1];
            int f_u = brev ? u2 : u1;
            int s_u = brev ? u1 : u2;
            int v = B.nodes[bj];

            Vec<int> newA, newB;
            newA.reserve(nA - 1);
            newB.reserve(nB + 1);
            if (bp == -2) {
                for (int k = 0; k < nA; ++k) {
                    if (k == bi) newA.push_back(v);
                    else if (k == bi + 1) continue;
                    else newA.push_back(A.nodes[k]);
                }
            } else {
                for (int k = 0; k <= nA; ++k) {
                    if (k == bp) newA.push_back(v);
                    if (k < nA && k != bi && k != bi + 1) newA.push_back(A.nodes[k]);
                }
            }

            if (bq == -2) {
                for (int k = 0; k < nB; ++k) {
                    if (k == bj) { newB.push_back(f_u); newB.push_back(s_u); }
                    else newB.push_back(B.nodes[k]);
                }
            } else {
                for (int k = 0; k <= nB; ++k) {
                    if (k == bq) { newB.push_back(f_u); newB.push_back(s_u); }
                    if (k < nB && k != bj) newB.push_back(B.nodes[k]);
                }
            }

            int64_t c_new = P.exact_route_cost(newA.data_, newA.size()) + P.exact_route_cost(newB.data_, newB.size());
            if (c_new < A.cost + B.cost) {
                A.nodes = static_cast<Vec<int>&&>(newA);
                B.nodes = static_cast<Vec<int>&&>(newB);
                sol.polish_and_sync_route(P, ra);
                sol.polish_and_sync_route(P, rb);
                return true;
            }
        }
        return false;
    };

    if (try_swap_star_2_1_dir(r1, r2)) return true;
    if (try_swap_star_2_1_dir(r2, r1)) return true;
    return false;
}

// Exact Taillard CROSS-Exchange CROSS(p, q) for 0 <= p, q <= 6 (both forward & reversed orientations!)
// Evaluates exchanging contiguous segment r1[i..i+p-1] with r2[j..j+q-1] in O(1) per window pair.
static bool try_cross_exchange_pair(const Problem& P, Solution& sol, int r1, int r2) {
    Route& rt1 = sol.routes[r1];
    Route& rt2 = sol.routes[r2];
    const int n1 = rt1.nodes.size();
    const int n2 = rt2.nodes.size();
    if (n1 == 0 || n2 == 0) return false;

    Vec<int32_t> pd1(n1 + 1), pd2(n2 + 1);
    pd1[0] = 0;
    for (int i = 0; i < n1; ++i) pd1[i + 1] = pd1[i] + P.dem[rt1.nodes[i]];
    pd2[0] = 0;
    for (int j = 0; j < n2; ++j) pd2[j + 1] = pd2[j] + P.dem[rt2.nodes[j]];

    // Build granular proximity mask on positions j in r2 near each i in r1 so even len=200 routes run in < 15 us!
    const bool dense = (n1 * n2 <= 2500);
    Vec<int> near_j_list;
    Vec<int> near_j_ofs;
    if (!dense) {
        near_j_ofs.resize(n1 + 1);
        near_j_list.reserve(n1 * 16);
        int lim = P.k_nn < 16 ? P.k_nn : 16;
        for (int i = 0; i < n1; ++i) {
            near_j_ofs[i] = near_j_list.size();
            int u = rt1.nodes[i];
            const int32_t* row = P.nn + (size_t)u * P.k_nn;
            for (int k = 0; k < lim; ++k) {
                int v = row[k];
                if (v >= 1 && v <= P.n && sol.route_of[v] == r2) {
                    int j0 = sol.pos_of[v];
                    for (int dj = -2; dj <= 2; ++dj) {
                        int jc = j0 + dj;
                        if (jc >= 0 && jc <= n2) {
                            bool dup = false;
                            for (int t = near_j_ofs[i]; t < near_j_list.size(); ++t) {
                                if (near_j_list[t] == jc) { dup = true; break; }
                            }
                            if (!dup) near_j_list.push_back(jc);
                        }
                    }
                }
            }
        }
        near_j_ofs[n1] = near_j_list.size();
        if (near_j_list.empty()) return false;
    }

    const int P_MAX = 6;
    int32_t best_delta = 0;
    int best_i = -1, best_p = 0, best_j = -1, best_q = 0;
    bool best_rev1 = false, best_rev2 = false; // rev1: reverse S1 when placed in r2; rev2: reverse S2 when placed in r1

    for (int i = 0; i <= n1; ++i) {
        int p_hi = (n1 - i) < P_MAX ? (n1 - i) : P_MAX;
        if (!dense && i < n1 && near_j_ofs[i] == near_j_ofs[i + 1]) continue;

        for (int p = 0; p <= p_hi; ++p) {
            // Avoid emptying an entire route inside CROSS unless p < n1 or q > 0
            int32_t d_s1 = pd1[i + p] - pd1[i];
            int prev1 = (i == 0) ? 0 : rt1.nodes[i - 1];
            int next1 = (i + p == n1) ? 0 : rt1.nodes[i + p];
            int first1 = (p > 0) ? rt1.nodes[i] : 0;
            int last1 = (p > 0) ? rt1.nodes[i + p - 1] : 0;
            int32_t old1 = (p == 0) ? P.dist(prev1, next1) : (P.dist(prev1, first1) + P.dist(last1, next1));

            int j_cnt = dense ? (n2 + 1) : ((i < n1) ? (near_j_ofs[i + 1] - near_j_ofs[i]) : 0);
            for (int jj = 0; jj < j_cnt; ++jj) {
                int j = dense ? jj : near_j_list[near_j_ofs[i] + jj];
                int q_hi = (n2 - j) < P_MAX ? (n2 - j) : P_MAX;
                for (int q = 0; q <= q_hi; ++q) {
                    if (p == 0 && q == 0) continue;
                    int32_t d_s2 = pd2[j + q] - pd2[j];
                    if (rt1.load - d_s1 + d_s2 > P.Q) continue;
                    if (rt2.load - d_s2 + d_s1 > P.Q) continue;

                    int prev2 = (j == 0) ? 0 : rt2.nodes[j - 1];
                    int next2 = (j + q == n2) ? 0 : rt2.nodes[j + q];
                    int first2 = (q > 0) ? rt2.nodes[j] : 0;
                    int last2 = (q > 0) ? rt2.nodes[j + q - 1] : 0;
                    int32_t old2 = (q == 0) ? P.dist(prev2, next2) : (P.dist(prev2, first2) + P.dist(last2, next2));

                    int32_t new1;
                    bool rev2 = false;
                    if (q == 0) {
                        new1 = P.dist(prev1, next1);
                    } else {
                        int32_t f2 = P.dist(prev1, first2) + P.dist(last2, next1);
                        new1 = f2;
                        if (q >= 2) {
                            int32_t r2c = P.dist(prev1, last2) + P.dist(first2, next1);
                            if (r2c < new1) { new1 = r2c; rev2 = true; }
                        }
                    }

                    int32_t new2;
                    bool rev1 = false;
                    if (p == 0) {
                        new2 = P.dist(prev2, next2);
                    } else {
                        int32_t f1 = P.dist(prev2, first1) + P.dist(last1, next2);
                        new2 = f1;
                        if (p >= 2) {
                            int32_t r1c = P.dist(prev2, last1) + P.dist(first1, next2);
                            if (r1c < new2) { new2 = r1c; rev1 = true; }
                        }
                    }

                    int32_t delta = (new1 + new2) - (old1 + old2);
                    if (delta < best_delta) {
                        best_delta = delta;
                        best_i = i; best_p = p;
                        best_j = j; best_q = q;
                        best_rev1 = rev1; best_rev2 = rev2;
                    }
                }
            }
        }
    }

    if (best_delta < 0) {
        Vec<int> new1, new2;
        new1.reserve(n1 - best_p + best_q);
        new2.reserve(n2 - best_q + best_p);
        for (int t = 0; t < best_i; ++t) new1.push_back(rt1.nodes[t]);
        if (!best_rev2) {
            for (int t = 0; t < best_q; ++t) new1.push_back(rt2.nodes[best_j + t]);
        } else {
            for (int t = best_q - 1; t >= 0; --t) new1.push_back(rt2.nodes[best_j + t]);
        }
        for (int t = best_i + best_p; t < n1; ++t) new1.push_back(rt1.nodes[t]);

        for (int t = 0; t < best_j; ++t) new2.push_back(rt2.nodes[t]);
        if (!best_rev1) {
            for (int t = 0; t < best_p; ++t) new2.push_back(rt1.nodes[best_i + t]);
        } else {
            for (int t = best_p - 1; t >= 0; --t) new2.push_back(rt1.nodes[best_i + t]);
        }
        for (int t = best_j + best_q; t < n2; ++t) new2.push_back(rt2.nodes[t]);

        rt1.nodes = static_cast<Vec<int>&&>(new1);
        rt2.nodes = static_cast<Vec<int>&&>(new2);
        if (rt1.nodes.empty() || rt2.nodes.empty()) {
            if (!rt1.nodes.empty()) intra_route_polish(P, rt1);
            if (!rt2.nodes.empty()) intra_route_polish(P, rt2);
            sol.sync_all(P);
        } else {
            sol.polish_and_sync_route(P, r1);
            sol.polish_and_sync_route(P, r2);
        }
        return true;
    }
    return false;
}

// Multi-Route Negative-Cycle & Slack-Path Ejection Chains (3..5 routes)
static bool ejection_cycle_search(const Problem& P, Solution& sol) {
    const int R = sol.routes.size();
    if (R < 3) return false;
    int32_t e_scale = (int32_t)(sol.total_cost / (int64_t)(P.n + R > 0 ? P.n + R : 1));
    if (e_scale < 8) e_scale = 8;
    const int32_t thr_arc = e_scale;
    const int32_t thr_2 = (e_scale * 3) / 4;
    const int32_t thr_3 = (e_scale * 3) / 5;
    const int32_t thr_4 = e_scale / 3;

    struct Arc {
        int to_r;
        int cust;
        int32_t dem;
        int32_t delta; // rem_delta(cust in from_r) + best_ins_delta(cust in to_r)
    };
    Vec<Vec<Arc>> adj;
    adj.resize(R);

    int k_scan = P.k_nn < 20 ? P.k_nn : 20;
    Vec<int> seen_r;
    seen_r.reserve(24);

    for (int r = 0; r < R; ++r) {
        const Route& rt = sol.routes[r];
        const int sz = rt.nodes.size();
        for (int i = 0; i < sz; ++i) {
            int u = rt.nodes[i];
            int prev_u = (i == 0) ? 0 : rt.nodes[i - 1];
            int next_u = (i + 1 == sz) ? 0 : rt.nodes[i + 1];
            int32_t rem_u = P.dist(prev_u, next_u) - P.dist(prev_u, u) - P.dist(u, next_u);

            seen_r.clear();
            const int32_t* row = P.nn + (size_t)u * P.k_nn;
            for (int k = 0; k < k_scan; ++k) {
                int v = row[k];
                if (v < 1 || v > P.n) continue;
                int rb = sol.route_of[v];
                if (rb < 0 || rb == r) continue;
                bool dup = false;
                for (int s = 0; s < seen_r.size(); ++s) {
                    if (seen_r[s] == rb) { dup = true; break; }
                }
                if (dup) continue;
                seen_r.push_back(rb);

                // Find best insertion of u in rb (check edges around granular neighbors or full route if short)
                const Route& rtb = sol.routes[rb];
                const int szb = rtb.nodes.size();
                int32_t best_ins = 0x3FFFFFFF;
                if (szb <= 40) {
                    for (int q = 0; q <= szb; ++q) {
                        int a = (q == 0) ? 0 : rtb.nodes[q - 1];
                        int b = (q == szb) ? 0 : rtb.nodes[q];
                        int32_t d = P.dist(a, u) + P.dist(u, b) - P.dist(a, b);
                        if (d < best_ins) best_ins = d;
                    }
                } else {
                    int pv = sol.pos_of[v];
                    int lo = pv - 3 < 0 ? 0 : pv - 3;
                    int hi = pv + 4 > szb ? szb : pv + 4;
                    for (int q = lo; q <= hi; ++q) {
                        int a = (q == 0) ? 0 : rtb.nodes[q - 1];
                        int b = (q == szb) ? 0 : rtb.nodes[q];
                        int32_t d = P.dist(a, u) + P.dist(u, b) - P.dist(a, b);
                        if (d < best_ins) best_ins = d;
                    }
                }
                int32_t w = rem_u + best_ins;
                if (w < thr_arc) { // Scale-invariant transfer arc filter
                    adj[r].push_back({rb, u, P.dem[u], w});
                }
            }
        }
        // Sort arcs out of r by delta ascending and cap at top 12 to keep cycle search ultra-fast (< 2 ms)
        if (adj[r].size() > 1) {
            quicksort(adj[r].data_, 0, adj[r].size() - 1, [](const Arc& a, const Arc& b) {
                return a.delta < b.delta;
            });
            if (adj[r].size() > 12) adj[r].resize(12);
        }
    }

    // Apply & exactly verify a candidate chain:
    // If is_cycle: r_seq[0..L-1] sends u_seq[t] from r_seq[t] -> r_seq[(t+1)%L]
    // If !is_cycle (slack path): r_seq[0..L-1] sends u_seq[t] from r_seq[t] -> r_seq[t+1] for t=0..L-2
    auto try_apply_chain = [&](const int* r_seq, const int* u_seq, int L, bool is_cycle) -> bool {
        // Verify exact capacity at every route
        for (int t = 0; t < L; ++t) {
            int rt_idx = r_seq[t];
            int32_t ld = sol.routes[rt_idx].load;
            if (is_cycle || t < L - 1) ld -= P.dem[u_seq[t]];
            if (is_cycle) ld += P.dem[u_seq[(t + L - 1) % L]];
            else if (t > 0) ld += P.dem[u_seq[t - 1]];
            if (ld > P.Q) return false;
        }
        // Build exact modified routes and check exact true cost delta!
        int64_t old_sum = 0;
        int64_t new_sum = 0;
        Route cand_routes[6];
        for (int t = 0; t < L; ++t) {
            int rt_idx = r_seq[t];
            const Route& orig = sol.routes[rt_idx];
            old_sum += orig.cost;
            int rem_c = (is_cycle || t < L - 1) ? u_seq[t] : -1;
            int add_c = is_cycle ? u_seq[(t + L - 1) % L] : (t > 0 ? u_seq[t - 1] : -1);

            Route& nr = cand_routes[t];
            nr.nodes.clear();
            nr.nodes.reserve(orig.nodes.size() + 1);
            for (int k = 0; k < orig.nodes.size(); ++k) {
                if (orig.nodes[k] != rem_c) nr.nodes.push_back(orig.nodes[k]);
            }
            if (add_c != -1) {
                int best_p = 0;
                int32_t best_d = 0x3FFFFFFF;
                int sz = nr.nodes.size();
                for (int p = 0; p <= sz; ++p) {
                    int a = (p == 0) ? 0 : nr.nodes[p - 1];
                    int b = (p == sz) ? 0 : nr.nodes[p];
                    int32_t d = P.dist(a, add_c) + P.dist(add_c, b) - P.dist(a, b);
                    if (d < best_d) { best_d = d; best_p = p; }
                }
                nr.nodes.push_back(0);
                for (int k = sz; k > best_p; --k) nr.nodes[k] = nr.nodes[k - 1];
                nr.nodes[best_p] = add_c;
            }
            intra_route_polish(P, nr);
            new_sum += nr.cost;
        }
        if (new_sum < old_sum) {
            for (int t = 0; t < L; ++t) {
                int rt_idx = r_seq[t];
                int64_t oc = sol.routes[rt_idx].cost;
                sol.routes[rt_idx].nodes = static_cast<Vec<int>&&>(cand_routes[t].nodes);
                sol.routes[rt_idx].cost = cand_routes[t].cost;
                sol.total_cost += (cand_routes[t].cost - oc);
                sol.sync_route(P, rt_idx);
            }
            // Remove any emptied route
            for (int t = 0; t < L; ++t) {
                if (sol.routes[r_seq[t]].nodes.empty()) {
                    sol.sync_all(P);
                    break;
                }
            }
            return true;
        }
        return false;
    };

    // Depth-bounded DFS (depths 2..5) from each start route s
    int r_stk[6];
    int u_stk[6];
    Vec<uint8_t> in_stk(R);
    in_stk.assign(R, 0);

    for (int s = 0; s < R; ++s) {
        if (adj[s].empty()) continue;
        r_stk[0] = s;
        in_stk[s] = 1;
        for (int a0 = 0; a0 < adj[s].size(); ++a0) {
            const Arc& e0 = adj[s][a0];
            if (e0.delta > thr_2) break;
            int r1 = e0.to_r;
            u_stk[0] = e0.cust;
            r_stk[1] = r1;

            // Check 2-step slack path s -> r1 -> r2 (where r2 absorbs without ejecting)
            in_stk[r1] = 1;
            for (int a1 = 0; a1 < adj[r1].size(); ++a1) {
                const Arc& e1 = adj[r1][a1];
                if (sol.routes[r1].load - e1.dem + e0.dem > P.Q) continue;
                int32_t sum2 = e0.delta + e1.delta;
                if (sum2 > thr_2) continue;
                int r2 = e1.to_r;
                u_stk[1] = e1.cust;

                if (r2 == s) {
                    // 2-cycle (covered by Swap*, skip unless negative)
                    continue;
                }
                if (in_stk[r2]) continue;
                r_stk[2] = r2;

                // Can r2 absorb e1.cust directly as a 3-route slack path (s -> r1 -> r2)?
                if (sum2 < 0 && sol.routes[r2].load + e1.dem <= P.Q) {
                    if (try_apply_chain(r_stk, u_stk, 3, false)) {
                        in_stk[r1] = 0; in_stk[s] = 0;
                        return true;
                    }
                }

                in_stk[r2] = 1;
                for (int a2 = 0; a2 < adj[r2].size(); ++a2) {
                    const Arc& e2 = adj[r2][a2];
                    if (sol.routes[r2].load - e2.dem + e1.dem > P.Q) continue;
                    int32_t sum3 = sum2 + e2.delta;
                    int r3 = e2.to_r;
                    u_stk[2] = e2.cust;

                    if (r3 == s) {
                        // 3-route cycle s -> r1 -> r2 -> s!
                        if (sum3 < 4 && sol.routes[s].load - e0.dem + e2.dem <= P.Q) {
                            if (try_apply_chain(r_stk, u_stk, 3, true)) {
                                in_stk[r2] = 0; in_stk[r1] = 0; in_stk[s] = 0;
                                return true;
                            }
                        }
                        continue;
                    }
                    if (in_stk[r3] || sum3 > thr_3) continue;
                    r_stk[3] = r3;
                    if (sum3 < 0 && sol.routes[r3].load + e2.dem <= P.Q) {
                        if (try_apply_chain(r_stk, u_stk, 4, false)) {
                            in_stk[r2] = 0; in_stk[r1] = 0; in_stk[s] = 0;
                            return true;
                        }
                    }

                    in_stk[r3] = 1;
                    for (int a3 = 0; a3 < adj[r3].size(); ++a3) {
                        const Arc& e3 = adj[r3][a3];
                        if (sol.routes[r3].load - e3.dem + e2.dem > P.Q) continue;
                        int32_t sum4 = sum3 + e3.delta;
                        int r4 = e3.to_r;
                        u_stk[3] = e3.cust;
                        if (r4 == s) {
                            // 4-route cycle s -> r1 -> r2 -> r3 -> s!
                            if (sum4 < 4 && sol.routes[s].load - e0.dem + e3.dem <= P.Q) {
                                if (try_apply_chain(r_stk, u_stk, 4, true)) {
                                    in_stk[r3] = 0; in_stk[r2] = 0; in_stk[r1] = 0; in_stk[s] = 0;
                                    return true;
                                }
                            }
                        } else if (!in_stk[r4] && sum4 <= thr_4) {
                            // Check 5-route cycle closing back to s!
                            r_stk[4] = r4;
                            for (int a4 = 0; a4 < adj[r4].size(); ++a4) {
                                const Arc& e4 = adj[r4][a4];
                                if (e4.to_r != s) continue;
                                if (sol.routes[r4].load - e4.dem + e3.dem > P.Q) continue;
                                if (sol.routes[s].load - e0.dem + e4.dem > P.Q) continue;
                                if (sum4 + e4.delta < 4) {
                                    u_stk[4] = e4.cust;
                                    if (try_apply_chain(r_stk, u_stk, 5, true)) {
                                        in_stk[r3] = 0; in_stk[r2] = 0; in_stk[r1] = 0; in_stk[s] = 0;
                                        return true;
                                    }
                                }
                            }
                        }
                    }
                    in_stk[r3] = 0;
                }
                in_stk[r2] = 0;
            }
            in_stk[r1] = 0;
        }
        in_stk[s] = 0;
    }
    return false;
}

// Granular Inter-Route Local Search (Relocate 1&2, Swap 1-1 & 2-1, 2-opt* both orientations, Swap*, Ejection Cycles)
static void granular_local_search(const Problem& P, Solution& sol, Rng& rng, int32_t min_dirty_stamp, bool run_ejection) {
    int k_ls = P.k_nn < 24 ? P.k_nn : 24;
    Vec<int> order;
    order.reserve(P.n);
    // Collect ONLY customers residing in dirty routes OR having a neighbor in dirty routes when min_dirty_stamp > 0!
    if (min_dirty_stamp <= 0) {
        order.resize(P.n);
        for (int i = 0; i < P.n; ++i) order[i] = i + 1;
    } else {
        Vec<uint8_t> active_c(P.n + 1);
        active_c.assign(P.n + 1, 0);
        for (int r = 0; r < sol.routes.size(); ++r) {
            if (sol.routes[r].stamp >= min_dirty_stamp) {
                const Route& rt = sol.routes[r];
                for (int i = 0; i < rt.nodes.size(); ++i) {
                    int u = rt.nodes[i];
                    if (!active_c[u]) { active_c[u] = 1; order.push_back(u); }
                    const int32_t* row = P.nn + (size_t)u * P.k_nn;
                    for (int k = 0; k < k_ls; ++k) {
                        int v = row[k];
                        if (v >= 1 && v <= P.n && !active_c[v]) {
                            active_c[v] = 1;
                            order.push_back(v);
                        }
                    }
                }
            }
        }
    }
    if (order.empty()) return;

    Vec<int> tmp1, tmp2;
    int32_t pass_cutoff = min_dirty_stamp;

    for (int pass = 0; pass < 8; ++pass) {
        bool improved = false;
        int32_t next_cutoff = sol.global_stamp + 1;
        rng.shuffle(order.data_, order.size());

        for (int idx = 0; idx < order.size(); ++idx) {
            int u = order[idx];
            int r1 = sol.route_of[u];
            if (r1 < 0) continue;
            if (sol.routes[r1].nodes.empty()) continue;

            const int32_t* row = P.nn + (size_t)u * P.k_nn;
            for (int k = 0; k < k_ls; ++k) {
                int v = row[k];
                if (v < 1 || v > P.n) continue;
                int r2 = sol.route_of[v];
                if (r2 < 0 || r2 == r1) continue;
                if (sol.routes[r2].nodes.empty()) continue;
                if (sol.routes[r1].stamp < pass_cutoff && sol.routes[r2].stamp < pass_cutoff) continue;

                Route& rt1 = sol.routes[r1];
                Route& rt2 = sol.routes[r2];
                int iu = sol.pos_of[u];
                int iv = sol.pos_of[v];
                int n1 = rt1.nodes.size();
                int n2 = rt2.nodes.size();

                int prev_u = (iu == 0) ? 0 : rt1.nodes[iu - 1];
                int next_u = (iu + 1 == n1) ? 0 : rt1.nodes[iu + 1];
                int prev_v = (iv == 0) ? 0 : rt2.nodes[iv - 1];
                int next_v = (iv + 1 == n2) ? 0 : rt2.nodes[iv + 1];

                // 1. Relocate(1, 0): move u into r2 before v or after v
                if (rt2.load + P.dem[u] <= P.Q) {
                    int32_t rem_u = P.dist(prev_u, next_u) - P.dist(prev_u, u) - P.dist(u, next_u);
                    int32_t ins_before = P.dist(prev_v, u) + P.dist(u, v) - P.dist(prev_v, v);
                    int32_t ins_after = P.dist(v, u) + P.dist(u, next_v) - P.dist(v, next_v);
                    int ins_pos = (ins_before <= ins_after) ? iv : (iv + 1);
                    int32_t best_ins = (ins_before <= ins_after) ? ins_before : ins_after;
                    if (rem_u + best_ins < 0) {
                        for (int t = iu; t + 1 < n1; ++t) rt1.nodes[t] = rt1.nodes[t + 1];
                        rt1.nodes.pop_back();
                        rt2.nodes.push_back(0);
                        for (int t = n2; t > ins_pos; --t) rt2.nodes[t] = rt2.nodes[t - 1];
                        rt2.nodes[ins_pos] = u;
                        sol.polish_and_sync_route(P, r1);
                        sol.polish_and_sync_route(P, r2);
                        improved = true;
                        break;
                    }
                }

                // 2. Relocate(2, 0): move (u, next_u) (fwd or rev) into r2 near v
                if (iu + 1 < n1) {
                    int u2 = rt1.nodes[iu + 1];
                    int32_t d_pair = P.dem[u] + P.dem[u2];
                    if (rt2.load + d_pair <= P.Q) {
                        int after_u2 = (iu + 2 == n1) ? 0 : rt1.nodes[iu + 2];
                        int32_t rem_2 = P.dist(prev_u, after_u2) - P.dist(prev_u, u) - P.dist(u2, after_u2);
                        // note internal edge d(u, u2) is symmetric so unchanged under reversal!
                        int best_pos = -1;
                        bool best_rev = false;
                        int32_t best_d = 0;
                        for (int side = 0; side < 2; ++side) {
                            int a = (side == 0) ? prev_v : v;
                            int b = (side == 0) ? v : next_v;
                            int p = (side == 0) ? iv : (iv + 1);
                            int32_t dab = P.dist(a, b);
                            int32_t df = rem_2 + P.dist(a, u) + P.dist(u2, b) - dab;
                            if (df < best_d) { best_d = df; best_pos = p; best_rev = false; }
                            int32_t dr = rem_2 + P.dist(a, u2) + P.dist(u, b) - dab;
                            if (dr < best_d) { best_d = dr; best_pos = p; best_rev = true; }
                        }
                        if (best_d < 0) {
                            for (int t = iu; t + 2 < n1; ++t) rt1.nodes[t] = rt1.nodes[t + 2];
                            rt1.nodes.pop_back(); rt1.nodes.pop_back();
                            rt2.nodes.push_back(0); rt2.nodes.push_back(0);
                            for (int t = n2 + 1; t >= best_pos + 2; --t) rt2.nodes[t] = rt2.nodes[t - 2];
                            rt2.nodes[best_pos] = best_rev ? u2 : u;
                            rt2.nodes[best_pos + 1] = best_rev ? u : u2;
                            sol.polish_and_sync_route(P, r1);
                            sol.polish_and_sync_route(P, r2);
                            improved = true;
                            break;
                        }
                    }
                }

                // 3. In-place Swap(1, 1)
                if (rt1.load - P.dem[u] + P.dem[v] <= P.Q && rt2.load - P.dem[v] + P.dem[u] <= P.Q) {
                    int32_t delta =
                        (P.dist(prev_u, v) + P.dist(v, next_u) - P.dist(prev_u, u) - P.dist(u, next_u)) +
                        (P.dist(prev_v, u) + P.dist(u, next_v) - P.dist(prev_v, v) - P.dist(v, next_v));
                    if (delta < 0) {
                        rt1.nodes[iu] = v;
                        rt2.nodes[iv] = u;
                        sol.polish_and_sync_route(P, r1);
                        sol.polish_and_sync_route(P, r2);
                        improved = true;
                        break;
                    }
                }

                // 4. In-place Swap(2, 1): (u, u2) <-> v (both orientations of (u, u2))
                if (iu + 1 < n1) {
                    int u2 = rt1.nodes[iu + 1];
                    int32_t dem12 = P.dem[u] + P.dem[u2];
                    if (rt1.load - dem12 + P.dem[v] <= P.Q && rt2.load - P.dem[v] + dem12 <= P.Q) {
                        int after_u2 = (iu + 2 == n1) ? 0 : rt1.nodes[iu + 2];
                        int32_t d1 = P.dist(prev_u, v) + P.dist(v, after_u2)
                                   - P.dist(prev_u, u) - P.dist(u, u2) - P.dist(u2, after_u2);
                        int32_t base2 = -P.dist(prev_v, v) - P.dist(v, next_v) + P.dist(u, u2);
                        int32_t df = d1 + base2 + P.dist(prev_v, u) + P.dist(u2, next_v);
                        int32_t dr = d1 + base2 + P.dist(prev_v, u2) + P.dist(u, next_v);
                        if (df < 0 || dr < 0) {
                            bool rev = (dr < df);
                            rt1.nodes[iu] = v;
                            for (int t = iu + 1; t + 1 < n1; ++t) rt1.nodes[t] = rt1.nodes[t + 1];
                            rt1.nodes.pop_back();
                            rt2.nodes.push_back(0);
                            for (int t = n2; t > iv + 1; --t) rt2.nodes[t] = rt2.nodes[t - 1];
                            rt2.nodes[iv] = rev ? u2 : u;
                            rt2.nodes[iv + 1] = rev ? u : u2;
                            sol.polish_and_sync_route(P, r1);
                            sol.polish_and_sync_route(P, r2);
                            improved = true;
                            break;
                        }
                    }
                }

                // 5. 2-opt* (Both same-direction AND reversed-tail cross-exchange!)
                // Cut r1 after iu (prefix1 = 0..iu, suffix1 = iu+1..n1-1)
                // Cut r2 after iv (prefix2 = 0..iv, suffix2 = iv+1..n2-1) or before iv!
                {
                    int32_t lp1 = 0;
                    for (int t = 0; t <= iu; ++t) lp1 += P.dem[rt1.nodes[t]];
                    int32_t ls1 = rt1.load - lp1;

                    // Test cut in r2 at q_cut in {iv - 1, iv}: prefix2 = [0..q_cut], suffix2 = [q_cut+1..n2-1]
                    bool did_2opt_star = false;
                    for (int q_cut = iv - 1; q_cut <= iv; ++q_cut) {
                        if (q_cut < -1 || q_cut >= n2) continue;
                        int32_t lp2 = 0;
                        for (int t = 0; t <= q_cut; ++t) lp2 += P.dem[rt2.nodes[t]];
                        int32_t ls2 = rt2.load - lp2;

                        int end_p1 = u;
                        int start_s1 = next_u;
                        int end_p2 = (q_cut < 0) ? 0 : rt2.nodes[q_cut];
                        int start_s2 = (q_cut + 1 < n2) ? rt2.nodes[q_cut + 1] : 0;
                        int32_t old_edges = P.dist(end_p1, start_s1) + P.dist(end_p2, start_s2);

                        // Mode A: (p1 + s2) and (p2 + s1)
                        if (lp1 + ls2 <= P.Q && lp2 + ls1 <= P.Q) {
                            if (!((iu == n1 - 1 && q_cut == n2 - 1))) {
                                int32_t dA = P.dist(end_p1, start_s2) + P.dist(end_p2, start_s1) - old_edges;
                                if (dA < 0) {
                                    tmp1.clear(); tmp2.clear();
                                    for (int t = 0; t <= iu; ++t) tmp1.push_back(rt1.nodes[t]);
                                    for (int t = q_cut + 1; t < n2; ++t) tmp1.push_back(rt2.nodes[t]);
                                    for (int t = 0; t <= q_cut; ++t) tmp2.push_back(rt2.nodes[t]);
                                    for (int t = iu + 1; t < n1; ++t) tmp2.push_back(rt1.nodes[t]);
                                    rt1.nodes = static_cast<Vec<int>&&>(tmp1);
                                    rt2.nodes = static_cast<Vec<int>&&>(tmp2);
                                    sol.polish_and_sync_route(P, r1);
                                    sol.polish_and_sync_route(P, r2);
                                    did_2opt_star = true;
                                    break;
                                }
                            }
                        }
                        // Mode B: (p1 + rev(p2)) and (rev(s1) + s2)
                        if (lp1 + lp2 <= P.Q && ls1 + ls2 <= P.Q) {
                            int32_t dB = P.dist(end_p1, end_p2) + P.dist(start_s1, start_s2) - old_edges;
                            if (dB < 0) {
                                tmp1.clear(); tmp2.clear();
                                for (int t = 0; t <= iu; ++t) tmp1.push_back(rt1.nodes[t]);
                                for (int t = q_cut; t >= 0; --t) tmp1.push_back(rt2.nodes[t]);
                                for (int t = n1 - 1; t >= iu + 1; --t) tmp2.push_back(rt1.nodes[t]);
                                for (int t = q_cut + 1; t < n2; ++t) tmp2.push_back(rt2.nodes[t]);
                                rt1.nodes = static_cast<Vec<int>&&>(tmp1);
                                rt2.nodes = static_cast<Vec<int>&&>(tmp2);
                                sol.polish_and_sync_route(P, r1);
                                sol.polish_and_sync_route(P, r2);
                                did_2opt_star = true;
                                break;
                            }
                        }
                    }
                    if (did_2opt_star) {
                        improved = true;
                        break;
                    }
                }
            }
        }

        // Clean up any empty routes created by Relocate / 2-opt*
        bool has_empty = false;
        for (int r = 0; r < sol.routes.size(); ++r) {
            if (sol.routes[r].nodes.empty()) { has_empty = true; break; }
        }
        if (has_empty) sol.sync_all(P);

        // Run Swap* across dirty adjacent route pairs!
        if (!improved) {
            const int R = sol.routes.size();
            if (R <= 1650) {
                Vec<uint8_t> pair_seen(R * R);
                pair_seen.assign(R * R, 0);
                for (int oi = 0; oi < order.size(); ++oi) {
                    int u = order[oi];
                    int r1 = sol.route_of[u];
                    if (r1 < 0) continue;
                    const int32_t* row = P.nn + (size_t)u * P.k_nn;
                    int lim = P.k_nn < 10 ? P.k_nn : 10;
                    for (int k = 0; k < lim; ++k) {
                        int v = row[k];
                        if (v < 1 || v > P.n) continue;
                        int r2 = sol.route_of[v];
                        if (r2 < 0 || r2 == r1) continue;
                        int a = r1 < r2 ? r1 : r2;
                        int b = r1 < r2 ? r2 : r1;
                        if (pair_seen[a * R + b]) continue;
                        pair_seen[a * R + b] = 1;
                        if (sol.routes[a].stamp < pass_cutoff && sol.routes[b].stamp < pass_cutoff) continue;
                        if (try_cross_exchange_pair(P, sol, a, b)) {
                            improved = true;
                        } else if (!sol.routes[a].nodes.empty() && !sol.routes[b].nodes.empty() && try_swap_star_pair(P, sol, a, b)) {
                            improved = true;
                        }
                    }
                }
            }
        }

        // Run Multi-Route Negative-Cycle / Slack-Path Ejection Chains when 2-route LS settles!
        if (!improved && run_ejection) {
            if (ejection_cycle_search(P, sol)) {
                improved = true;
            }
        }

        pass_cutoff = next_cutoff;
        if (!improved) break;
    }

    // Final exact Or-opt(1,2,3) polish on any route touched during this LS call
    for (int r = 0; r < sol.routes.size(); ++r) {
        if (sol.routes[r].stamp >= min_dirty_stamp && sol.routes[r].nodes.size() > 24) {
            int64_t oc = sol.routes[r].cost;
            intra_route_polish(P, sol.routes[r]);
            sol.total_cost += (sol.routes[r].cost - oc);
            for (int i = 0; i < sol.routes[r].nodes.size(); ++i) {
                sol.pos_of[sol.routes[r].nodes[i]] = i;
            }
        }
    }
}

// Shared in-place Overload Repair (Relocate(1), Swap(1,1), Swap(2,1), Swap(1,2) + Kick Breathing)
static bool repair_overload_in_place(const Problem& P, Solution& cand, Rng& rng, int max_repair_steps) {
    auto total_overload = [&]() -> int64_t {
        int64_t ov = 0;
        for (int r = 0; r < cand.routes.size(); ++r) {
            if (cand.routes[r].load > P.Q) ov += (cand.routes[r].load - P.Q);
        }
        return ov;
    };
    if (total_overload() == 0) return true;

    for (int step = 0; step < max_repair_steps; ++step) {
        int64_t ov_now = total_overload();
        if (ov_now == 0) return true;
        int64_t pen = 500 + (int64_t)step * 150;

        int R = cand.routes.size();
        Vec<int> ov_routes;
        for (int r = 0; r < R; ++r) {
            if (cand.routes[r].load > P.Q) ov_routes.push_back(r);
        }
        int r1 = ov_routes[rng.randint(0, ov_routes.size() - 1)];
        Route& rt1 = cand.routes[r1];
        int n1 = rt1.nodes.size();

        int64_t best_sc = 0;
        int move_type = 0; // 1 = relocate u->r2@p, 2 = swap u<->v, 3 = swap (u,u2)<->v, 4 = swap u<->(v,v2)
        int best_iu = -1, best_r2 = -1, best_p2 = -1, best_iv = -1;

        for (int iu = 0; iu < n1; ++iu) {
            int u = rt1.nodes[iu];
            int prev_u = (iu == 0) ? 0 : rt1.nodes[iu - 1];
            int next_u = (iu + 1 == n1) ? 0 : rt1.nodes[iu + 1];
            int32_t rem_u = P.dist(prev_u, next_u) - P.dist(prev_u, u) - P.dist(u, next_u);

            int32_t ov1_old = rt1.load > P.Q ? (rt1.load - P.Q) : 0;
            int32_t ld1_rel = rt1.load - P.dem[u];
            int32_t ov1_rel = ld1_rel > P.Q ? (ld1_rel - P.Q) : 0;

            const int32_t* row = P.nn + (size_t)u * P.k_nn;
            int lim = P.k_nn < 40 ? P.k_nn : 40;
            for (int k = 0; k < lim; ++k) {
                int v = row[k];
                if (v < 1 || v > P.n) continue;
                int r2 = cand.route_of[v];
                if (r2 < 0 || r2 == r1) continue;
                Route& rt2 = cand.routes[r2];
                int n2 = rt2.nodes.size();
                int iv = cand.pos_of[v];
                int prev_v = (iv == 0) ? 0 : rt2.nodes[iv - 1];
                int next_v = (iv + 1 == n2) ? 0 : rt2.nodes[iv + 1];

                int32_t ov2_old = rt2.load > P.Q ? (rt2.load - P.Q) : 0;
                // 1. Relocate u -> r2 adjacent to v
                if (n1 > 1) {
                    int32_t ld2_rel = rt2.load + P.dem[u];
                    int32_t ov2_rel = ld2_rel > P.Q ? (ld2_rel - P.Q) : 0;
                    int64_t d_ov_rel = (int64_t)((ov1_rel + ov2_rel) - (ov1_old + ov2_old));
                    if (d_ov_rel <= 0) {
                        int32_t ins_b = P.dist(prev_v, u) + P.dist(u, v) - P.dist(prev_v, v);
                        int32_t ins_a = P.dist(v, u) + P.dist(u, next_v) - P.dist(v, next_v);
                        int p = (ins_b <= ins_a) ? iv : (iv + 1);
                        int32_t ins = (ins_b <= ins_a) ? ins_b : ins_a;
                        int64_t sc = d_ov_rel * pen + (rem_u + ins);
                        if (sc < best_sc) {
                            best_sc = sc; move_type = 1; best_iu = iu; best_r2 = r2; best_p2 = p;
                        }
                    }
                }
                // 2. Swap u <-> v (reduces overload in r1 if dem[v] < dem[u]!)
                if (P.dem[v] < P.dem[u]) {
                    int32_t ld1_sw = rt1.load - P.dem[u] + P.dem[v];
                    int32_t ld2_sw = rt2.load - P.dem[v] + P.dem[u];
                    int32_t ov1_sw = ld1_sw > P.Q ? (ld1_sw - P.Q) : 0;
                    int32_t ov2_sw = ld2_sw > P.Q ? (ld2_sw - P.Q) : 0;
                    int64_t d_ov_sw = (int64_t)((ov1_sw + ov2_sw) - (ov1_old + ov2_old));
                    if (d_ov_sw <= 0) {
                        int32_t d_dist =
                            (P.dist(prev_u, v) + P.dist(v, next_u) - P.dist(prev_u, u) - P.dist(u, next_u)) +
                            (P.dist(prev_v, u) + P.dist(u, next_v) - P.dist(prev_v, v) - P.dist(v, next_v));
                        int64_t sc = d_ov_sw * pen + d_dist;
                        if (sc < best_sc) {
                            best_sc = sc; move_type = 2; best_iu = iu; best_r2 = r2; best_iv = iv;
                        }
                    }
                }
                // 3. Swap (u, u2) <-> v (2-for-1 out of overloaded r1!)
                if (iu + 1 < n1) {
                    int u2 = rt1.nodes[iu + 1];
                    int32_t dem12 = P.dem[u] + P.dem[u2];
                    if (P.dem[v] < dem12) {
                        int32_t ld1_sw = rt1.load - dem12 + P.dem[v];
                        int32_t ld2_sw = rt2.load - P.dem[v] + dem12;
                        int32_t ov1_sw = ld1_sw > P.Q ? (ld1_sw - P.Q) : 0;
                        int32_t ov2_sw = ld2_sw > P.Q ? (ld2_sw - P.Q) : 0;
                        int64_t d_ov_sw = (int64_t)((ov1_sw + ov2_sw) - (ov1_old + ov2_old));
                        if (d_ov_sw <= 0) {
                            int after_u2 = (iu + 2 == n1) ? 0 : rt1.nodes[iu + 2];
                            int32_t d1 = P.dist(prev_u, v) + P.dist(v, after_u2)
                                       - P.dist(prev_u, u) - P.dist(u, u2) - P.dist(u2, after_u2);
                            int32_t d2 = P.dist(prev_v, u) + P.dist(u, u2) + P.dist(u2, next_v)
                                       - P.dist(prev_v, v) - P.dist(v, next_v);
                            int64_t sc = d_ov_sw * pen + (d1 + d2);
                            if (sc < best_sc) {
                                best_sc = sc; move_type = 3; best_iu = iu; best_r2 = r2; best_iv = iv;
                            }
                        }
                    }
                }
                // 4. Swap u <-> (v, v2) (1 heavy item in r1 <-> 2 lighter items in r2!)
                if (iv + 1 < n2) {
                    int v2 = rt2.nodes[iv + 1];
                    int32_t dem_v12 = P.dem[v] + P.dem[v2];
                    if (dem_v12 < P.dem[u]) {
                        int32_t ld1_sw = rt1.load - P.dem[u] + dem_v12;
                        int32_t ld2_sw = rt2.load - dem_v12 + P.dem[u];
                        int32_t ov1_sw = ld1_sw > P.Q ? (ld1_sw - P.Q) : 0;
                        int32_t ov2_sw = ld2_sw > P.Q ? (ld2_sw - P.Q) : 0;
                        int64_t d_ov_sw = (int64_t)((ov1_sw + ov2_sw) - (ov1_old + ov2_old));
                        if (d_ov_sw <= 0) {
                            int after_v2 = (iv + 2 == n2) ? 0 : rt2.nodes[iv + 2];
                            int32_t d1 = P.dist(prev_u, v) + P.dist(v, v2) + P.dist(v2, next_u)
                                       - P.dist(prev_u, u) - P.dist(u, next_u);
                            int32_t d2 = P.dist(prev_v, u) + P.dist(u, after_v2)
                                       - P.dist(prev_v, v) - P.dist(v, v2) - P.dist(v2, after_v2);
                            int64_t sc = d_ov_sw * pen + (d1 + d2);
                            if (sc < best_sc) {
                                best_sc = sc; move_type = 4; best_iu = iu; best_r2 = r2; best_iv = iv;
                            }
                        }
                    }
                }
            }
        }

        if (move_type == 1 && n1 > 1) {
            int u = rt1.nodes[best_iu];
            for (int t = best_iu; t + 1 < n1; ++t) rt1.nodes[t] = rt1.nodes[t + 1];
            rt1.nodes.pop_back();
            Route& rt2 = cand.routes[best_r2];
            int n2 = rt2.nodes.size();
            rt2.nodes.push_back(0);
            for (int t = n2; t > best_p2; --t) rt2.nodes[t] = rt2.nodes[t - 1];
            rt2.nodes[best_p2] = u;
            cand.sync_route(P, r1);
            cand.sync_route(P, best_r2);
        } else if (move_type == 2) {
            Route& rt2 = cand.routes[best_r2];
            int u = rt1.nodes[best_iu];
            int v = rt2.nodes[best_iv];
            rt1.nodes[best_iu] = v;
            rt2.nodes[best_iv] = u;
            cand.sync_route(P, r1);
            cand.sync_route(P, best_r2);
        } else if (move_type == 3) {
            Route& rt2 = cand.routes[best_r2];
            int n2 = rt2.nodes.size();
            int u = rt1.nodes[best_iu];
            int u2 = rt1.nodes[best_iu + 1];
            int v = rt2.nodes[best_iv];
            rt1.nodes[best_iu] = v;
            for (int t = best_iu + 1; t + 1 < n1; ++t) rt1.nodes[t] = rt1.nodes[t + 1];
            rt1.nodes.pop_back();
            rt2.nodes.push_back(0);
            for (int t = n2; t > best_iv + 1; --t) rt2.nodes[t] = rt2.nodes[t - 1];
            rt2.nodes[best_iv] = u;
            rt2.nodes[best_iv + 1] = u2;
            cand.sync_route(P, r1);
            cand.sync_route(P, best_r2);
        } else if (move_type == 4) {
            Route& rt2 = cand.routes[best_r2];
            int n2 = rt2.nodes.size();
            int u = rt1.nodes[best_iu];
            int v = rt2.nodes[best_iv];
            int v2 = rt2.nodes[best_iv + 1];
            rt2.nodes[best_iv] = u;
            for (int t = best_iv + 1; t + 1 < n2; ++t) rt2.nodes[t] = rt2.nodes[t + 1];
            rt2.nodes.pop_back();
            rt1.nodes.push_back(0);
            for (int t = n1; t > best_iu + 1; --t) rt1.nodes[t] = rt1.nodes[t - 1];
            rt1.nodes[best_iu] = v;
            rt1.nodes[best_iu + 1] = v2;
            cand.sync_route(P, r1);
            cand.sync_route(P, best_r2);
        } else {
            // Random kick out of overloaded route into one of the most underloaded routes
            if (n1 <= 1) continue;
            int iu = rng.randint(0, n1 - 1);
            int u = rt1.nodes[iu];
            int best_slack_r = -1;
            int32_t min_ld = INT_MAX;
            for (int r = 0; r < R; ++r) {
                if (r != r1 && cand.routes[r].load < min_ld) {
                    min_ld = cand.routes[r].load;
                    best_slack_r = r;
                }
            }
            if (best_slack_r >= 0) {
                for (int t = iu; t + 1 < n1; ++t) rt1.nodes[t] = rt1.nodes[t + 1];
                rt1.nodes.pop_back();
                Route& rt2 = cand.routes[best_slack_r];
                int sz2 = rt2.nodes.size();
                int bp = 0; int32_t bd = 0x3FFFFFFF;
                for (int p = 0; p <= sz2; ++p) {
                    int a = (p == 0) ? 0 : rt2.nodes[p - 1];
                    int b = (p == sz2) ? 0 : rt2.nodes[p];
                    int32_t d = P.dist(a, u) + P.dist(u, b) - P.dist(a, b);
                    if (d < bd) { bd = d; bp = p; }
                }
                rt2.nodes.push_back(0);
                for (int t = sz2; t > bp; --t) rt2.nodes[t] = rt2.nodes[t - 1];
                rt2.nodes[bp] = u;
                cand.sync_route(P, r1);
                cand.sync_route(P, best_slack_r);
            }
        }
    }
    return total_overload() == 0;
}

// SISR (Slack Induction by String Removals) + Blink Recreate
// Returns true if recreated solution is 100% capacity-feasible (always true when allow_new_route==true).
static bool sisr_ruin_recreate(const Problem& P, Solution& sol, Rng& rng,
                               int l_max, int c_bar, double blink_rate, bool allow_new_route,
                               int32_t& out_dirty_stamp) {
    out_dirty_stamp = sol.global_stamp + 1;
    const int orig_num_routes = sol.routes.size();
    if (sol.routes.empty() || P.n <= 2) return true;

    // Avg cardinality -> number of strings k_s
    double l_s_max = (double)l_max;
    double avg_len = (double)P.n / (double)sol.routes.size();
    if (avg_len < l_s_max) l_s_max = avg_len;
    if (l_s_max < 1.0) l_s_max = 1.0;
    double k_s_max = (4.0 * (double)c_bar) / (1.0 + l_s_max) - 1.0;
    if (k_s_max < 1.0) k_s_max = 1.0;
    int k_s = (int)(rng.uniform() * k_s_max) + 1;
    if (k_s > sol.routes.size()) k_s = sol.routes.size();

    int seed_c = rng.randint(1, P.n);
    // 80% Seam-Boundary Focus: pick a customer on an inter-route boundary seam so ruin never wastes compute on interior bulk!
    if (sol.routes.size() >= 2 && P.k_nn >= 1 && rng.uniform() < 0.80) {
        int lim_b = P.k_nn < 6 ? P.k_nn : 6;
        for (int tries = 0; tries < 16; ++tries) {
            int cand_c = rng.randint(1, P.n);
            int rc = sol.route_of[cand_c];
            const int32_t* row = P.nn + (size_t)cand_c * P.k_nn;
            bool on_seam = false;
            for (int k = 0; k < lim_b; ++k) {
                int nb = row[k];
                if (nb >= 1 && nb <= P.n && sol.route_of[nb] != rc) {
                    on_seam = true;
                    break;
                }
            }
            if (on_seam) {
                seed_c = cand_c;
                break;
            }
        }
    }
    Vec<uint8_t> ruined_route(sol.routes.size());
    ruined_route.assign(sol.routes.size(), 0);
    Vec<uint8_t> is_removed(P.n + 1);
    is_removed.assign(P.n + 1, 0);
    Vec<int> absent;
    absent.reserve(c_bar * 3);

    // Walk seed_c and its spatial neighbors to pick k_s distinct routes
    int picked = 0;
    for (int step = -1; step < P.k_nn && picked < k_s; ++step) {
        int c = (step < 0) ? seed_c : P.nn[(size_t)seed_c * P.k_nn + step];
        if (c < 1 || c > P.n || is_removed[c]) continue;
        int r = sol.route_of[c];
        if (r < 0 || ruined_route[r]) continue;
        ruined_route[r] = 1;
        ++picked;

        Route& rt = sol.routes[r];
        int rt_len = rt.nodes.size();
        if (rt_len == 0) continue;
        double m_max = rt_len < l_max ? (double)rt_len : (double)l_max;
        int l_t = (int)(rng.uniform() * m_max) + 1;
        int pos_c = sol.pos_of[c];

        // 50% contiguous string removal, 50% split-string removal (preserves middle bridge!)
        bool use_split = (l_t < rt_len && rt_len >= 4 && rng.uniform() < 0.5);
        int m_keep = 0;
        if (use_split) {
            m_keep = 1;
            while (l_t + m_keep < rt_len && m_keep < 4 && rng.uniform() < 0.5) ++m_keep;
        }
        int span = l_t + m_keep;
        if (span > rt_len) span = rt_len;
        int lo_start = pos_c - span + 1;
        if (lo_start < 0) lo_start = 0;
        int hi_start = pos_c;
        if (hi_start + span > rt_len) hi_start = rt_len - span;
        int start = rng.randint(lo_start, hi_start);
        int keep_start = -1;
        if (m_keep > 0 && span > m_keep) {
            keep_start = start + rng.randint(1, span - m_keep - 1 > 1 ? span - m_keep - 1 : 1);
            if (keep_start + m_keep >= start + span) keep_start = start + 1;
        }

        Vec<int> kept;
        kept.reserve(rt_len);
        for (int i = 0; i < rt_len; ++i) {
            bool in_win = (i >= start && i < start + span);
            bool in_pres = (m_keep > 0 && i >= keep_start && i < keep_start + m_keep);
            if (in_win && !in_pres) {
                int u = rt.nodes[i];
                is_removed[u] = 1;
                absent.push_back(u);
                sol.route_of[u] = -1;
                sol.pos_of[u] = -1;
            } else {
                kept.push_back(rt.nodes[i]);
            }
        }
        rt.nodes = static_cast<Vec<int>&&>(kept);
        sol.sync_route(P, r);
    }

    // Compact any emptied routes before recreate
    {
        int w = 0;
        for (int r = 0; r < sol.routes.size(); ++r) {
            if (!sol.routes[r].nodes.empty()) {
                if (w != r) {
                    sol.routes[w] = static_cast<Route&&>(sol.routes[r]);
                    for (int i = 0; i < sol.routes[w].nodes.size(); ++i) {
                        sol.route_of[sol.routes[w].nodes[i]] = w;
                        sol.pos_of[sol.routes[w].nodes[i]] = i;
                    }
                }
                ++w;
            }
        }
        sol.routes.resize(w);
    }

    // Order absent customers: when !allow_new_route (fixed fleet), prioritize demand-descending 70% of the time so tight bins pack cleanly!
    int ord_mode = (!allow_new_route && rng.uniform() < 0.70) ? 3 : rng.randint(0, 5);
    if (ord_mode <= 2) {
        rng.shuffle(absent.data_, absent.size());
    } else if (ord_mode == 3) {
        rng.shuffle(absent.data_, absent.size());
        if (absent.size() > 1) {
            quicksort(absent.data_, 0, absent.size() - 1, [&](int a, int b) {
                return P.dem[a] > P.dem[b];
            });
        }
    } else if (ord_mode == 4) {
        if (absent.size() > 1) {
            quicksort(absent.data_, 0, absent.size() - 1, [&](int a, int b) {
                return P.dist(0, a) > P.dist(0, b);
            });
        }
    } else {
        if (absent.size() > 1) {
            quicksort(absent.data_, 0, absent.size() - 1, [&](int a, int b) {
                return P.dist(0, a) < P.dist(0, b);
            });
        }
    }

    // Blink Recreate (scan candidate routes via granular neighbors + slack routes)
    bool had_overload = false;
    Vec<int> cand_routes;
    Vec<uint8_t> r_seen;
    for (int idx = 0; idx < absent.size(); ++idx) {
        int u = absent[idx];
        int32_t du = P.dem[u];

        int best_r = -1;
        int best_pos = -1;
        int32_t best_delta = 0x3FFFFFFF;

        int R = sol.routes.size();
        if (R <= 80) {
            // Check all routes directly
            for (int r = 0; r < R; ++r) {
                const Route& rt = sol.routes[r];
                if (rt.load + du > P.Q) continue;
                int sz = rt.nodes.size();
                for (int p = 0; p <= sz; ++p) {
                    if (blink_rate > 0.0 && rng.uniform() < blink_rate) continue;
                    int a = (p == 0) ? 0 : rt.nodes[p - 1];
                    int b = (p == sz) ? 0 : rt.nodes[p];
                    int32_t d = P.dist(a, u) + P.dist(u, b) - P.dist(a, b);
                    if (d < best_delta) {
                        best_delta = d;
                        best_r = r;
                        best_pos = p;
                    }
                }
            }
        } else {
            // Check routes of granular neighbors first
            cand_routes.clear();
            r_seen.assign(R, 0);
            const int32_t* row = P.nn + (size_t)u * P.k_nn;
            for (int k = 0; k < P.k_nn; ++k) {
                int v = row[k];
                if (v < 1 || v > P.n) continue;
                int rv = sol.route_of[v];
                if (rv >= 0 && !r_seen[rv]) {
                    r_seen[rv] = 1;
                    if (sol.routes[rv].load + du <= P.Q) cand_routes.push_back(rv);
                }
            }
            if (cand_routes.empty()) {
                // Fallback scan all feasible routes
                for (int r = 0; r < R; ++r) {
                    if (sol.routes[r].load + du <= P.Q) cand_routes.push_back(r);
                }
            }
            for (int ci = 0; ci < cand_routes.size(); ++ci) {
                int r = cand_routes[ci];
                const Route& rt = sol.routes[r];
                int sz = rt.nodes.size();
                for (int p = 0; p <= sz; ++p) {
                    if (blink_rate > 0.0 && rng.uniform() < blink_rate) continue;
                    int a = (p == 0) ? 0 : rt.nodes[p - 1];
                    int b = (p == sz) ? 0 : rt.nodes[p];
                    int32_t d = P.dist(a, u) + P.dist(u, b) - P.dist(a, b);
                    if (d < best_delta) {
                        best_delta = d;
                        best_r = r;
                        best_pos = p;
                    }
                }
            }
        }

        // Fallback without blink if blink skipped everything feasible
        if (best_r == -1) {
            for (int r = 0; r < R; ++r) {
                const Route& rt = sol.routes[r];
                if (rt.load + du > P.Q) continue;
                int sz = rt.nodes.size();
                for (int p = 0; p <= sz; ++p) {
                    int a = (p == 0) ? 0 : rt.nodes[p - 1];
                    int b = (p == sz) ? 0 : rt.nodes[p];
                    int32_t d = P.dist(a, u) + P.dist(u, b) - P.dist(a, b);
                    if (d < best_delta) {
                        best_delta = d;
                        best_r = r;
                        best_pos = p;
                    }
                }
            }
        }

        // Check opening a new singleton route [u] (allowed under fixed-fleet cap whenever a route was emptied during ruin!)
        int32_t new_rt_cost = 2 * P.dist(0, u);
        bool can_open_under_cap = allow_new_route || (sol.routes.size() < orig_num_routes);
        int32_t amort_open_cost = (!allow_new_route && sol.routes.size() < orig_num_routes && avg_len >= 3.0)
            ? (int32_t)((double)new_rt_cost * 0.58)
            : new_rt_cost;
        if ((best_r == -1 && can_open_under_cap) ||
            (can_open_under_cap && amort_open_cost < best_delta && (blink_rate == 0.0 || rng.uniform() >= blink_rate))) {
            Route nr;
            nr.nodes.push_back(u);
            nr.load = du;
            nr.cost = new_rt_cost;
            nr.stamp = ++sol.global_stamp;
            int r_id = sol.routes.size();
            sol.routes.push_back(static_cast<Route&&>(nr));
            sol.route_of[u] = r_id;
            sol.pos_of[u] = 0;
            sol.total_cost += new_rt_cost;
        } else if (best_r != -1) {
            Route& rt = sol.routes[best_r];
            int sz = rt.nodes.size();
            rt.nodes.push_back(0);
            for (int t = sz; t > best_pos; --t) rt.nodes[t] = rt.nodes[t - 1];
            rt.nodes[best_pos] = u;
            sol.sync_route(P, best_r);
        } else {
            // Strict fixed-fleet mode (!allow_new_route && R >= orig_num_routes) with tight knapsack lock:
            // temporarily insert into least-overload+distance route and repair overload!
            had_overload = true;
            int ov_r = 0, ov_p = 0;
            int64_t best_ov_sc = LLONG_MAX;
            for (int r = 0; r < R; ++r) {
                const Route& rt = sol.routes[r];
                int32_t old_ov = rt.load > P.Q ? (rt.load - P.Q) : 0;
                int32_t new_ov = (rt.load + du) > P.Q ? ((rt.load + du) - P.Q) : 0;
                int64_t ov_pen = (int64_t)(new_ov - old_ov) * 1800LL;
                int sz = rt.nodes.size();
                for (int p = 0; p <= sz; ++p) {
                    int a = (p == 0) ? 0 : rt.nodes[p - 1];
                    int b = (p == sz) ? 0 : rt.nodes[p];
                    int64_t sc = ov_pen + (P.dist(a, u) + P.dist(u, b) - P.dist(a, b));
                    if (sc < best_ov_sc) { best_ov_sc = sc; ov_r = r; ov_p = p; }
                }
            }
            Route& rt = sol.routes[ov_r];
            int sz = rt.nodes.size();
            rt.nodes.push_back(0);
            for (int t = sz; t > ov_p; --t) rt.nodes[t] = rt.nodes[t - 1];
            rt.nodes[ov_p] = u;
            sol.sync_route(P, ov_r);
        }
    }
    if (had_overload) {
        if (!repair_overload_in_place(P, sol, rng, 110)) {
            return false;
        }
    }
    return true;
}

// Fleet-Reduction Attempt (k -> k - 1) using Penalty-Breathing Capacity Repair!
static bool attempt_route_elimination(const Problem& P, Solution& sol, Rng& rng, int max_repair_steps) {
    int R = sol.routes.size();
    if (R <= 1) return false;
    int64_t tot_dem = 0;
    for (int i = 1; i <= P.n; ++i) tot_dem += P.dem[i];
    if ((int64_t)(R - 1) * (int64_t)P.Q < tot_dem) return false; // impossible by Pigeonhole!

    Solution cand = sol;
    // Pick one of the 6 lightest / lowest-utilization routes to dissolve
    Vec<int> r_idx(R);
    for (int r = 0; r < R; ++r) r_idx[r] = r;
    quicksort(r_idx.data_, 0, R - 1, [&](int a, int b) {
        return cand.routes[a].load < cand.routes[b].load;
    });
    int pick_pool = R < 8 ? R : 8;
    int victim = r_idx[rng.randint(0, pick_pool - 1)];

    Vec<int> orphans = cand.routes[victim].nodes;
    cand.routes[victim] = static_cast<Route&&>(cand.routes[R - 1]);
    cand.routes.pop_back();
    cand.sync_all(P);
    --R;

    int64_t pen = 2000;
    for (int oi = 0; oi < orphans.size(); ++oi) {
        int u = orphans[oi];
        int best_r = 0, best_p = 0;
        int64_t best_score = LLONG_MAX;
        for (int r = 0; r < R; ++r) {
            const Route& rt = cand.routes[r];
            int32_t old_ov = rt.load > P.Q ? (rt.load - P.Q) : 0;
            int32_t new_ld = rt.load + P.dem[u];
            int32_t new_ov = new_ld > P.Q ? (new_ld - P.Q) : 0;
            int64_t ov_pen = (int64_t)(new_ov - old_ov) * pen;

            int sz = rt.nodes.size();
            for (int p = 0; p <= sz; ++p) {
                int a = (p == 0) ? 0 : rt.nodes[p - 1];
                int b = (p == sz) ? 0 : rt.nodes[p];
                int64_t sc = ov_pen + (P.dist(a, u) + P.dist(u, b) - P.dist(a, b));
                if (sc < best_score) { best_score = sc; best_r = r; best_p = p; }
            }
        }
        Route& rt = cand.routes[best_r];
        int sz = rt.nodes.size();
        rt.nodes.push_back(0);
        for (int t = sz; t > best_p; --t) rt.nodes[t] = rt.nodes[t - 1];
        rt.nodes[best_p] = u;
        cand.sync_route(P, best_r);
    }

    if (repair_overload_in_place(P, cand, rng, max_repair_steps)) {
        for (int r = 0; r < cand.routes.size(); ++r) {
            intra_route_polish(P, cand.routes[r]);
        }
        cand.sync_all(P);
        granular_local_search(P, cand, rng, 0, true);
        sol = static_cast<Solution&&>(cand);
        return true;
    }
    return false;
}

} // namespace clss

// ========================= C ABI FOR PYTHON / HIGHS BRIDGE =========================

extern "C" {

// Full SISR + Granular LS + Swap* + Ejection-Cycle + Fleet-Elimination + Route-Pool Burst!
// If init_routes_len == 0: builds From-Scratch via multi-start Granular Savings (`Track A`)!
// Returns best total cost; writes best solution into out_routes_flat & out_route_lens & out_num_routes,
// and writes deduplicated Route Pool into out_pool_flat, out_pool_lens, out_pool_costs, out_pool_count.
int64_t clss_solve_burst(
    int n,
    int32_t Q,
    const double* xs,
    const double* ys,
    const int32_t* dem,
    const int32_t* nn,
    int k_nn,
    // Optional warm-start routes (0 for Track A From-Scratch!)
    const int32_t* init_flat,
    const int32_t* init_lens,
    int init_num_routes,
    // Search hyperparameters
    int num_iters,
    int max_ms,
    int l_max,
    int c_bar,
    double temp_start,
    int try_fleet_reduce,
    uint64_t seed,
    // Best solution output buffers (caller preallocates out_flat[n], out_lens[n])
    int32_t* out_flat,
    int32_t* out_lens,
    int32_t* out_num_routes,
    // Route-pool output buffers (caller preallocates max_pool_nodes, max_pool_routes)
    int32_t* out_pool_flat,
    int32_t* out_pool_lens,
    int64_t* out_pool_costs,
    int32_t max_pool_routes,
    int32_t max_pool_nodes,
    int32_t* out_pool_count
) {
    using namespace clss;
    int64_t t_start_ms = now_ms();
    int64_t deadline_ms = t_start_ms + (max_ms > 0 ? (int64_t)max_ms : 600000LL);
    Problem P;
    P.init(n, Q, xs, ys, dem, nn, k_nn, seed);
    Rng rng(seed);

    RoutePool pool;
    pool.init(262144, max_pool_routes > 0 ? max_pool_routes : 1);

    Solution best_sol;
    if (init_num_routes > 0 && init_flat != nullptr && init_lens != nullptr) {
        int off = 0;
        best_sol.routes.reserve(init_num_routes);
        for (int r = 0; r < init_num_routes; ++r) {
            int len = init_lens[r];
            if (len <= 0) continue;
            Route rt;
            rt.nodes.resize(len);
            for (int i = 0; i < len; ++i) rt.nodes[i] = init_flat[off + i];
            off += len;
            intra_route_polish(P, rt);
            best_sol.routes.push_back(static_cast<Route&&>(rt));
        }
        best_sol.sync_all(P);
        if (now_ms() < deadline_ms) {
            granular_local_search(P, best_sol, rng, 0, (n <= 1600));
        }
    } else {
        // TRACK A: Pure From-Scratch Multi-Start (Granular Savings + FFD + Tight BFD + Polar Angular Sweep!)
        best_sol.total_cost = LLONG_MAX;
        int n_starts = (n <= 1500) ? 8 : 5;
        for (int s = 0; s < n_starts; ++s) {
            if (s > 0 && now_ms() >= deadline_ms) break;
            Solution cand;
            int fam = s % 4;
            if (fam == 0) {
                double lam = 0.95 + 0.12 * (double)(s / 4);
                build_savings_solution(P, cand, rng, lam, s == 0 ? 0.0 : 0.05);
            } else if (fam == 1) {
                // Pure tight BFD bin-packing (slack_weight=1e5 packs down to k_min/k_bks routes!) with spatial tie-break
                build_bfd_solution(P, cand, rng, (s == 1) ? 1e5 : 250.0, 0.04);
            } else if (fam == 2) {
                double th0 = 6.283185307179586 * rng.uniform();
                build_sweep_solution(P, cand, rng, th0);
            } else {
                build_ffd_solution(P, cand, rng, 0.06);
            }
            granular_local_search(P, cand, rng, 0, (s < 3 && n <= 1600));
            for (int r = 0; r < cand.routes.size(); ++r) {
                pool.add_route(P, cand.routes[r].nodes.data_, cand.routes[r].nodes.size(), cand.routes[r].cost);
            }
            if (cand.total_cost < best_sol.total_cost) {
                best_sol = static_cast<Solution&&>(cand);
            }
        }
    }

    for (int r = 0; r < best_sol.routes.size(); ++r) {
        pool.add_route(P, best_sol.routes[r].nodes.data_, best_sol.routes[r].nodes.size(), best_sol.routes[r].cost);
    }

    // try_fleet_reduce modes:
    //   0: normal SISR (allow_new_route = true), no upfront route elimination
    //   1: 4 upfront route-elimination attempts, then normal SISR (allow_new_route = true)
    //   2: STRICT NON-INCREASING FLEET MODE (allow_new_route = false, preserves collapsed K!)
    //   3: AGGRESSIVE FLEET COLLAPSE (10 deep route-elimination attempts + strict allow_new_route = false!)
    const bool strict_fixed_fleet = (try_fleet_reduce == 2 || try_fleet_reduce == 3);
    if ((try_fleet_reduce == 1 || try_fleet_reduce == 3) && now_ms() < deadline_ms) {
        int n_att = (try_fleet_reduce == 3) ? 10 : 4;
        int rep_steps = (try_fleet_reduce == 3) ? 520 : 240;
        for (int att = 0; att < n_att; ++att) {
            if (now_ms() >= deadline_ms) break;
            Solution tmp = best_sol;
            if (attempt_route_elimination(P, tmp, rng, rep_steps)) {
                for (int r = 0; r < tmp.routes.size(); ++r) {
                    pool.add_route(P, tmp.routes[r].nodes.data_, tmp.routes[r].nodes.size(), tmp.routes[r].cost);
                }
                if (tmp.total_cost < best_sol.total_cost) {
                    best_sol = static_cast<Solution&&>(tmp);
                } else {
                    Solution cur = static_cast<Solution&&>(tmp);
                    for (int it = 0; it < 80 && now_ms() < deadline_ms; ++it) {
                        Solution nxt = cur;
                        int32_t ds = 0;
                        if (!sisr_ruin_recreate(P, nxt, rng, l_max, c_bar, 0.02, false, ds)) continue;
                        granular_local_search(P, nxt, rng, ds, false);
                        for (int r = 0; r < nxt.routes.size(); ++r) {
                            pool.add_route(P, nxt.routes[r].nodes.data_, nxt.routes[r].nodes.size(), nxt.routes[r].cost);
                        }
                        if (nxt.total_cost <= cur.total_cost + 40) cur = static_cast<Solution&&>(nxt);
                        if (cur.total_cost < best_sol.total_cost) best_sol = cur;
                    }
                }
            }
        }
    }

    Solution cur_sol = best_sol;
    int stag = 0;

    for (int it = 0; it < num_iters; ++it) {
        if ((it & 7) == 0 && now_ms() >= deadline_ms) break;
        double time_frac = (max_ms > 0) ? ((double)(now_ms() - t_start_ms) / (double)max_ms) : 0.0;
        double iter_frac = (num_iters > 1) ? ((double)it / (double)(num_iters - 1)) : 1.0;
        double progress = time_frac > iter_frac ? time_frac : iter_frac;
        if (progress > 1.0) progress = 1.0;
        double temp = temp_start * (1.0 - progress);
        if (temp < 0.5) temp = 0.5;

        Solution cand = cur_sol;
        int32_t dirty_stamp = 0;
        int cur_cbar = c_bar;
        if (it % 7 == 0) cur_cbar = c_bar * 2;
        double blink = (it % 4 == 0) ? 0.0 : 0.02;

        if (!sisr_ruin_recreate(P, cand, rng, l_max, cur_cbar, blink, !strict_fixed_fleet, dirty_stamp)) {
            continue;
        }
        bool do_ej = (n <= 1250 && it % 16 == 0);
        granular_local_search(P, cand, rng, dirty_stamp, do_ej);

        double e_cur = (double)best_sol.total_cost / (double)(P.n + best_sol.routes.size() > 0 ? P.n + best_sol.routes.size() : 1);
        if (max_pool_routes > 0 && cand.total_cost <= best_sol.total_cost + (int64_t)(temp * 6.0 + 2.0 * e_cur)) {
            for (int r = 0; r < cand.routes.size(); ++r) {
                if (cand.routes[r].stamp >= dirty_stamp) {
                    pool.add_route(P, cand.routes[r].nodes.data_, cand.routes[r].nodes.size(), cand.routes[r].cost);
                }
            }
        }

        if (cand.total_cost < best_sol.total_cost) {
            if (now_ms() < deadline_ms) {
                granular_local_search(P, cand, rng, dirty_stamp, (n <= 1200));
            }
            for (int r = 0; r < cand.routes.size(); ++r) {
                pool.add_route(P, cand.routes[r].nodes.data_, cand.routes[r].nodes.size(), cand.routes[r].cost);
            }
            best_sol = cand;
            cur_sol = static_cast<Solution&&>(cand);
            stag = 0;
        } else {
            int64_t diff = cand.total_cost - cur_sol.total_cost;
            // Record-to-record / SA acceptance
            bool accept = (diff <= 0);
            if (!accept && temp > 0.0) {
                double u = rng.uniform();
                if (u > 1e-12 && (double)diff < -temp * log(u)) accept = true;
            }
            if (accept) {
                cur_sol = static_cast<Solution&&>(cand);
            }
            ++stag;
            if (stag > 250 && stag % 250 == 0) {
                cur_sol = best_sol; // restart from best basin
            }
        }
    }

    // Export best_sol (re-verifying exact hypot cost!)
    best_sol.sync_all(P);
    int64_t verified_total = 0;
    int off = 0;
    *out_num_routes = best_sol.routes.size();
    for (int r = 0; r < best_sol.routes.size(); ++r) {
        const Route& rt = best_sol.routes[r];
        int len = rt.nodes.size();
        out_lens[r] = len;
        int64_t rc = P.dist_hypot(0, rt.nodes[0]);
        for (int i = 0; i < len; ++i) {
            out_flat[off + i] = rt.nodes[i];
            if (i + 1 < len) rc += P.dist_hypot(rt.nodes[i], rt.nodes[i + 1]);
        }
        rc += P.dist_hypot(rt.nodes[len - 1], 0);
        verified_total += rc;
        off += len;
    }

    // Export deduplicated route pool
    int exported = 0;
    int poff = 0;
    if (max_pool_routes > 0 && out_pool_flat != nullptr) {
        for (int i = 0; i < pool.entries.size(); ++i) {
            const PoolEntry& e = pool.entries[i];
            if (exported >= max_pool_routes) break;
            if (poff + e.len > max_pool_nodes) break;
            out_pool_lens[exported] = e.len;
            out_pool_costs[exported] = e.cost;
            for (int k = 0; k < e.len; ++k) {
                out_pool_flat[poff + k] = pool.flat_nodes[e.offset + k];
            }
            poff += e.len;
            ++exported;
        }
    }
    if (out_pool_count) *out_pool_count = exported;
    return verified_total;
}

// Dual-Guided Reduced-Cost Beam Column Generator for Short/Medium-Route Wedges (CLSS-4 + HiGHS LP Duals)
int32_t clss_price_columns(
    int n,
    int32_t Q,
    const double* xs,
    const double* ys,
    const int32_t* dem,
    const int32_t* nn,
    int k_nn,
    const double* dual_pi, // length n + 1 (dual_pi[1..n])
    int beam_width,
    int max_route_len,
    uint64_t seed,
    int32_t* out_pool_flat,
    int32_t* out_pool_lens,
    int64_t* out_pool_costs,
    int32_t max_pool_routes,
    int32_t max_pool_nodes
) {
    using namespace clss;
    if (n <= 0 || max_route_len <= 0) return 0;
    if (max_route_len > 24) max_route_len = 24;
    Problem P;
    P.init(n, Q, xs, ys, dem, nn, k_nn, seed);
    RoutePool pool;
    pool.init(131072, max_pool_routes);

    struct Partial {
        int nodes[24];
        int len;
        int32_t load;
        int64_t path_cost; // depot -> nodes[0] -> ... -> nodes[len-1]
        double dual_sum;
        double score;      // path_cost + d(last, 0) - dual_sum
    };

    Vec<Partial> beam, next_beam;
    beam.reserve(beam_width * 2);
    next_beam.reserve(beam_width * 16);

    int k_ext = k_nn < 20 ? k_nn : 20;

    for (int s = 1; s <= n; ++s) {
        if (dem[s] > Q) continue;
        beam.clear();
        Partial p0;
        p0.nodes[0] = s;
        p0.len = 1;
        p0.load = dem[s];
        p0.path_cost = P.dist(0, s);
        p0.dual_sum = dual_pi[s];
        p0.score = (double)(p0.path_cost + P.dist(s, 0)) - p0.dual_sum;
        beam.push_back(p0);

        if (p0.score < -1e-5) {
            pool.add_route(P, p0.nodes, 1, 2 * P.dist(0, s));
        }

        for (int depth = 1; depth < max_route_len && !beam.empty(); ++depth) {
            next_beam.clear();
            for (int bi = 0; bi < beam.size(); ++bi) {
                const Partial& cur = beam[bi];
                int last = cur.nodes[cur.len - 1];
                const int32_t* row = nn + (size_t)last * k_nn;
                for (int k = 0; k < k_ext; ++k) {
                    int v = row[k];
                    if (v < 1 || v > n) continue;
                    if (cur.load + dem[v] > Q) continue;
                    bool vis = false;
                    for (int t = 0; t < cur.len; ++t) {
                        if (cur.nodes[t] == v) { vis = true; break; }
                    }
                    if (vis) continue;

                    Partial nxt = cur;
                    nxt.nodes[nxt.len] = v;
                    nxt.len = cur.len + 1;
                    nxt.load = cur.load + dem[v];
                    nxt.path_cost = cur.path_cost + P.dist(last, v);
                    nxt.dual_sum = cur.dual_sum + dual_pi[v];
                    nxt.score = (double)(nxt.path_cost + P.dist(v, 0)) - nxt.dual_sum;
                    next_beam.push_back(nxt);
                }
            }
            if (next_beam.empty()) break;
            quicksort(next_beam.data_, 0, next_beam.size() - 1, [](const Partial& a, const Partial& b) {
                return a.score < b.score;
            });
            // Deduplicate beam states by customer set & evaluate top negative-reduced-cost routes with Held-Karp!
            beam.clear();
            Vec<uint64_t> seen_sets;
            seen_sets.reserve(beam_width);
            for (int ni = 0; ni < next_beam.size() && beam.size() < beam_width; ++ni) {
                const Partial& cand = next_beam[ni];
                uint64_t h = 0;
                for (int t = 0; t < cand.len; ++t) h ^= P.zobrist[cand.nodes[t]];
                bool dup = false;
                for (int si = 0; si < seen_sets.size(); ++si) {
                    if (seen_sets[si] == h) { dup = true; break; }
                }
                if (dup) continue;
                seen_sets.push_back(h);
                beam.push_back(cand);

                // Scale-aware pre-filter: Held-Karp / 2-opt reordering can shave substantial tour/stem distance!
                double stem_pad = 0.40 * (double)(P.dist(0, cand.nodes[0]) + P.dist(cand.nodes[cand.len - 1], 0)) + 60.0;
                if (cand.score < stem_pad) {
                    Route rt;
                    rt.nodes.resize(cand.len);
                    for (int t = 0; t < cand.len; ++t) rt.nodes[t] = cand.nodes[t];
                    intra_route_polish(P, rt);
                    if ((double)rt.cost - cand.dual_sum < -1e-5) {
                        pool.add_route(P, rt.nodes.data_, rt.nodes.size(), rt.cost);
                    }
                }
            }
        }
    }

    int exported = 0;
    int poff = 0;
    for (int i = 0; i < pool.entries.size(); ++i) {
        const PoolEntry& e = pool.entries[i];
        if (exported >= max_pool_routes) break;
        if (poff + e.len > max_pool_nodes) break;
        out_pool_lens[exported] = e.len;
        out_pool_costs[exported] = e.cost;
        for (int k = 0; k < e.len; ++k) {
            out_pool_flat[poff + k] = pool.flat_nodes[e.offset + k];
        }
        poff += e.len;
        ++exported;
    }
    return exported;
}

// ========================= WAVE 6: EXACT BIDIRECTIONAL HALF-CAPACITY ng-ROUTE DP PRICER =========================
// Solves the exact (or bounded-bucket) ng-route pricing problem for discrete capacities Q <= 256 via:
//   1. Exact Half-Capacity Meet-in-the-Middle split at H = floor(Q / 2) using a SINGLE symmetric forward DP table.
//   2. Exact 1D-Knapsack completion lower bound rho_max[0..Q] + lossless O(n^2) pre-sort arc elimination.
//   3. uint16_t ng-memory masks (up to 16 neighbors/node) with exact subset dominance + Dynamic ng-Augmentation (DNG).
//   4. Exact Held-Karp (len <= 12) / 2-opt+Or-opt (len > 12) polishing on all negative-RC elementary columns.
int32_t clss_ng_price_columns(
    int n,
    int32_t Q,
    const double* xs,
    const double* ys,
    const int32_t* dem,
    const int32_t* nn,
    int k_nn,
    const double* dual_pi,       // length n + 1: dual_pi[0] = fleet dual, dual_pi[1..n] = customer duals
    int ng_size,                 // initial |N_i| in 8..15
    int dng_rounds,              // dynamic ng-set augmentation passes (1..5)
    int max_labels_per_bucket,   // 0 = unbounded 100% exact, >0 = bucket beam cap
    int max_arcs_per_node,       // 0 or >= n-1 = all n-1 arcs (100% exact!), else top-K sorted by alpha_u(v)
    double rc_threshold,         // reduced-cost cutoff (typically -1e-4, or +band for Baldacci enumeration)
    int max_ms,                  // wall-clock deadline in ms
    uint64_t seed,
    int32_t* out_pool_flat,
    int32_t* out_pool_lens,
    int64_t* out_pool_costs,
    int32_t max_pool_routes,
    int32_t max_pool_nodes,
    double* out_min_ng_rc,
    int32_t* out_is_exact
) {
    using namespace clss;
    if (out_min_ng_rc) *out_min_ng_rc = 0.0;
    if (out_is_exact) *out_is_exact = 0;
    if (n <= 0 || Q <= 0 || Q > 256 || n > 4500) return 0;

    int64_t t0_ms = now_ms();
    int64_t deadline = t0_ms + (max_ms > 0 ? (int64_t)max_ms : 60000LL);

    Problem P;
    P.init(n, Q, xs, ys, dem, nn, k_nn, seed);
    const double pi0 = dual_pi[0];

    // Precompute shortest incident edge e1[0..n], min demand d_min, and 1D knapsack dual profit bound rho_max[0..Q]
    Vec<int32_t> e1(n + 1);
    int32_t e1_0 = 0x3FFFFFFF;
    int32_t d_min = Q;
    for (int u = 1; u <= n; ++u) {
        int32_t d0u = P.dist(0, u);
        if (d0u < e1_0) e1_0 = d0u;
        if (dem[u] < d_min) d_min = dem[u];
        int32_t best_e = d0u;
        for (int v = 1; v <= n; ++v) {
            if (v == u) continue;
            int32_t duv = P.dist(u, v);
            if (duv < best_e) best_e = duv;
        }
        e1[u] = best_e;
    }
    if (d_min < 1) d_min = 1;
    e1[0] = e1_0;

    Vec<double> sigma(n + 1);
    sigma[0] = 0.0;
    for (int u = 1; u <= n; ++u) {
        double s = dual_pi[u] - (double)e1[u];
        sigma[u] = s > 0.0 ? s : 0.0;
    }
    double rho_max[258];
    rho_max[0] = 0.0;
    for (int r = 1; r <= Q; ++r) {
        double best = rho_max[r - 1];
        for (int u = 1; u <= n; ++u) {
            int32_t du = dem[u];
            if (du <= r) {
                double cand = rho_max[r - du] + sigma[u];
                if (cand > best) best = cand;
            }
        }
        rho_max[r] = best;
    }

    // Build exact arc lists sorted ascending by alpha_u(v) = d(u, v) - pi[v] + e1[v]
    struct NgArc {
        int32_t v;
        int32_t dist_uv;
        double alpha;    // d(u,v) - pi[v] + e1[v]
        double step_rc;  // d(u,v) - 0.5*(pi[u] + pi[v])
    };
    bool full_arcs = (max_arcs_per_node <= 0 || max_arcs_per_node >= n - 1);
    Vec<Vec<NgArc>> adj(n + 1);
    Vec<NgArc> tmp_arcs;
    tmp_arcs.reserve(n);
    for (int u = 1; u <= n; ++u) {
        int32_t du = dem[u];
        if (du >= Q) continue;
        tmp_arcs.clear();
        double piu = dual_pi[u];
        for (int v = 1; v <= n; ++v) {
            if (v == u) continue;
            int32_t dv = dem[v];
            if (du + dv > Q) continue;
            int32_t duv = P.dist(u, v);
            // Exact global arc lower bound: any route using directed arc u -> v has
            //   rc >= -pi0 + e1[0] + (d(u,v) - pi[u]) + (e1[v] - pi[v]) - rho_max[Q - du - dv]
            double arc_lb = -pi0 + (double)e1_0 + ((double)duv - piu) + ((double)e1[v] - dual_pi[v]) - rho_max[Q - du - dv];
            if (arc_lb >= rc_threshold - 1e-9) continue;
            NgArc a;
            a.v = v;
            a.dist_uv = duv;
            a.alpha = (double)duv - dual_pi[v] + (double)e1[v];
            a.step_rc = (double)duv - 0.5 * (piu + dual_pi[v]);
            tmp_arcs.push_back(a);
        }
        if (tmp_arcs.size() > 1) {
            quicksort(tmp_arcs.data_, 0, tmp_arcs.size() - 1, [](const NgArc& x, const NgArc& y) {
                return x.alpha < y.alpha;
            });
        }
        int keep = tmp_arcs.size();
        if (!full_arcs && keep > max_arcs_per_node) keep = max_arcs_per_node;
        adj[u].resize(keep);
        for (int i = 0; i < keep; ++i) adj[u][i] = tmp_arcs[i];
    }

    // Initialize ng-sets N_u (uint16_t bitmask, max 16 neighbors per node)
    const int MAX_NG = 16;
    if (ng_size < 4) ng_size = 4;
    if (ng_size > MAX_NG) ng_size = MAX_NG;
    int init_ng = ng_size < (n - 1) ? ng_size : (n - 1);
    if (dng_rounds > 1 && init_ng > 12) init_ng = 12; // reserve 4 dynamic slots for DNG augmentation!

    const int n_stride = n + 1;
    Vec<int32_t> ng_list(n_stride * MAX_NG);
    Vec<int32_t> ng_cnt(n_stride);
    ng_cnt.assign(n_stride, 0);
    Vec<int8_t> ng_bit_of(n_stride * n_stride);
    ng_bit_of.assign(n_stride * n_stride, (int8_t)-1);

    for (int u = 1; u <= n; ++u) {
        int added = 0;
        const int32_t* row = nn + (size_t)u * k_nn;
        int euclid_cap = init_ng > 8 ? 8 : init_ng;
        for (int k = 0; k < k_nn && added < euclid_cap; ++k) {
            int v = row[k];
            if (v >= 1 && v <= n && v != u && ng_bit_of[u * n_stride + v] < 0) {
                ng_list[u * MAX_NG + added] = v;
                ng_bit_of[u * n_stride + v] = (int8_t)added;
                ++added;
            }
        }
        // Fill remaining initial slots (up to init_ng) with top dual-active neighbors from adj[u] (lowest step_rc)!
        // First pick lowest step_rc arcs from adj[u] so negative-RC 2-cycles are captured in N_u bitmask immediately.
        const Vec<NgArc>& ua = adj[u];
        while (added < init_ng) {
            int best_v = -1;
            double best_src = 1e30;
            for (int ai = 0; ai < ua.size(); ++ai) {
                int v = ua[ai].v;
                if (ng_bit_of[u * n_stride + v] < 0 && ua[ai].step_rc < best_src) {
                    best_src = ua[ai].step_rc;
                    best_v = v;
                }
            }
            if (best_v < 0) break;
            ng_list[u * MAX_NG + added] = best_v;
            ng_bit_of[u * n_stride + best_v] = (int8_t)added;
            ++added;
        }
        for (int k = 0; k < k_nn && added < init_ng; ++k) {
            int v = row[k];
            if (v >= 1 && v <= n && v != u && ng_bit_of[u * n_stride + v] < 0) {
                ng_list[u * MAX_NG + added] = v;
                ng_bit_of[u * n_stride + v] = (int8_t)added;
                ++added;
            }
        }
        ng_cnt[u] = added;
    }

    // Extended deduplicated elementary route pool storing exact reduced cost for final ranking
    struct ElemEntry {
        uint64_t hash;
        int64_t cost;
        double rc;
        int32_t len;
        int32_t offset;
    };
    const int HT_CAP = 262144;
    const int HT_MASK = HT_CAP - 1;
    Vec<int32_t> elem_ht(HT_CAP);
    elem_ht.assign(HT_CAP, -1);
    Vec<ElemEntry> elem_entries;
    elem_entries.reserve(16384);
    Vec<int32_t> elem_nodes;
    elem_nodes.reserve(131072);

    auto add_elem_route = [&](const int* seq, int len, int64_t cost, double dual_sum) {
        if (len <= 0) return;
        double rc = (double)cost - dual_sum - pi0;
        if (rc >= rc_threshold - 1e-9) return;
        uint64_t h = (uint64_t)len * 0x9E3779B97F4A7C15ULL;
        for (int i = 0; i < len; ++i) h ^= P.zobrist[seq[i]];
        int slot = (int)(h & (uint64_t)HT_MASK);
        while (true) {
            int idx = elem_ht[slot];
            if (idx == -1) {
                if (elem_entries.size() >= 131072) return;
                ElemEntry e;
                e.hash = h;
                e.cost = cost;
                e.rc = rc;
                e.len = len;
                e.offset = elem_nodes.size();
                for (int i = 0; i < len; ++i) elem_nodes.push_back(seq[i]);
                elem_ht[slot] = elem_entries.size();
                elem_entries.push_back(e);
                return;
            }
            ElemEntry& ex = elem_entries[idx];
            if (ex.hash == h && ex.len == len) {
                if (cost < ex.cost) {
                    ex.cost = cost;
                    ex.rc = rc;
                    for (int i = 0; i < len; ++i) elem_nodes[ex.offset + i] = seq[i];
                }
                return;
            }
            slot = (slot + 1) & HT_MASK;
        }
    };

    struct NgLabel {
        double rc_half;
        int32_t parent;
        uint16_t mask;
        uint16_t node;
        uint16_t prev;
        uint8_t load;
    };

    struct CycleRecord {
        double rc;
        int rep_v;
        int len;
        int mids[32];
    };

    if (dng_rounds < 1) dng_rounds = 1;
    if (dng_rounds > 5) dng_rounds = 5;

    const int H = Q / 2;
    const int q_stride = Q + 1;
    const int total_buckets = n_stride * q_stride;

    Vec<NgLabel> arena;
    arena.reserve(65536);
    Vec<Vec<int32_t>> buckets(total_buckets);
    Vec<double> best_empty_rc(total_buckets);
    Vec<uint32_t> seen_pos(n_stride);
    seen_pos.assign(n_stride, 0);
    uint32_t cur_stamp = 1;

    double final_min_ng_rc = 0.0;
    int32_t final_exact = 0;

    for (int dng_it = 0; dng_it < dng_rounds; ++dng_it) {
        if (dng_it > 0 && now_ms() >= deadline) break;

        arena.clear();
        for (int b = 0; b < total_buckets; ++b) {
            buckets[b].clear();
            best_empty_rc[b] = 1e30;
        }

        bool hit_trunc_or_timeout = !full_arcs;

        // 1. Seed 1-node labels (0 -> u) at load q = dem[u], mask = 0
        for (int u = 1; u <= n; ++u) {
            int32_t du = dem[u];
            if (du > Q) continue;
            double rc_h = (double)P.dist(0, u) - 0.5 * dual_pi[u];
            // Completion bound check for 1-node seed (0 -> u):
            // min completion >= rc_h - 0.5*pi[u] + e1[u] - rho_max[Q - du] - pi0
            double lb0 = rc_h - 0.5 * dual_pi[u] + (double)e1[u] - rho_max[Q - du] - pi0;
            if (lb0 >= rc_threshold - 1e-9) continue;

            int32_t idx = arena.size();
            NgLabel L;
            L.rc_half = rc_h;
            L.parent = -1;
            L.mask = 0;
            L.node = (uint16_t)u;
            L.prev = 0;
            L.load = (uint8_t)du;
            arena.push_back(L);
            buckets[u * q_stride + du].push_back(idx);
            for (int qq = du; qq <= Q; ++qq) {
                if (rc_h < best_empty_rc[u * q_stride + qq]) {
                    best_empty_rc[u * q_stride + qq] = rc_h;
                }
            }
        }

        // 2. Forward Half-Capacity DP for q = 1 .. H = floor(Q / 2)
        for (int q = 1; q <= H; ++q) {
            if (now_ms() >= deadline) {
                hit_trunc_or_timeout = true;
                break;
            }
            int rem_max_idx = Q - q - d_min;
            double rho_rem_bound = (rem_max_idx >= 0) ? rho_max[rem_max_idx] : 0.0;

            for (int u = 1; u <= n; ++u) {
                if ((u & 31) == 0 && now_ms() >= deadline) {
                    hit_trunc_or_timeout = true;
                    break;
                }
                Vec<int32_t>& b_uq = buckets[u * q_stride + q];
                if (b_uq.empty()) continue;

                // Sort frozen bucket (u, q) ascending by rc_half so best labels expand first!
                if (b_uq.size() > 1) {
                    const NgLabel* ar_ptr = arena.data_;
                    quicksort(b_uq.data_, 0, b_uq.size() - 1, [ar_ptr](int32_t a, int32_t b) {
                        return ar_ptr[a].rc_half < ar_ptr[b].rc_half;
                    });
                }

                const Vec<NgArc>& u_arcs = adj[u];
                const int n_arcs = u_arcs.size();
                if (n_arcs == 0) continue;
                const double half_piu = 0.5 * dual_pi[u];
                const int32_t* u_ng = ng_list.data_ + u * MAX_NG;
                const int8_t* u_bit_row = ng_bit_of.data_ + u * n_stride;

                for (int li = 0; li < b_uq.size(); ++li) {
                    const int32_t lab_idx = b_uq[li];
                    const double cur_rc = arena[lab_idx].rc_half;
                    const uint16_t cur_mask = arena[lab_idx].mask;
                    const uint16_t cur_prev = arena[lab_idx].prev;
                    // Exact sorted-alpha early exit threshold!
                    const double alpha_cutoff = rc_threshold + pi0 - (cur_rc - half_piu) + rho_rem_bound;

                    for (int ai = 0; ai < n_arcs; ++ai) {
                        const NgArc& arc = u_arcs[ai];
                        if (arc.alpha >= alpha_cutoff - 1e-9) break; // 100% exact early exit!
                        const int v = arc.v;
                        if ((uint16_t)v == cur_prev) continue; // Exact 2-cycle elimination (u -> v == cur_prev)
                        const int q_new = q + dem[v];
                        if (q_new > Q) continue;

                        // Check if v is forbidden in cur_mask (at u)
                        int8_t bv = u_bit_row[v];
                        if (bv >= 0 && (cur_mask & (uint16_t)(1u << bv))) continue;

                        // Exact completion bound at exact remaining load Q - q_new
                        const double new_rc = cur_rc + arc.step_rc;
                        const double exact_lb = new_rc - 0.5 * dual_pi[v] + (double)e1[v] - rho_max[Q - q_new] - pi0;
                        if (exact_lb >= rc_threshold - 1e-9) continue;

                        // O(1) dominance check against 1-node depot seed (mask == 0, prev == 0) at (v, <= q_new)
                        const int v_base = v * q_stride;
                        if (new_rc >= best_empty_rc[v_base + q_new] - 1e-9) continue;

                        // Project cur_mask onto N_v and insert u if u in N_v
                        const int8_t* v_bit_row = ng_bit_of.data_ + v * n_stride;
                        uint16_t new_mask = 0;
                        uint32_t tmp_m = cur_mask;
                        while (tmp_m) {
                            int b = __builtin_ctz(tmp_m);
                            tmp_m &= (tmp_m - 1);
                            int z = u_ng[b];
                            int8_t bz = v_bit_row[z];
                            if (bz >= 0) new_mask |= (uint16_t)(1u << bz);
                        }
                        int8_t bu = v_bit_row[u];
                        if (bu >= 0) new_mask |= (uint16_t)(1u << bu);

                        // Exact 2C-ng dominance helper: L1 dominates L2 at v iff rc1 <= rc2 && M1 <= M2 &&
                        // (L1.prev == 0 || L1.prev in N_v || L1.prev == L2.prev)
                        const uint16_t cand_prev = (uint16_t)u;
                        const bool cand_prev_in_nv = (bu >= 0);

                        // Cross-load dominance check against frozen buckets (v, q_prev) for up to 2 lower loads <= q
                        // Christofides-Mingozzi-Toth Top-2 Prev Theorem: TWO labels with distinct prev and M_i <= new_mask
                        // jointly dominate cand for ALL possible next steps!
                        bool dominated = false;
                        int first_dom_prev = -1;
                        for (int dq = d_min; dq <= 2 * d_min; dq += d_min) {
                            int qp = q_new - dq;
                            if (qp >= 1 && qp <= q) {
                                const Vec<int32_t>& b_prev = buckets[v_base + qp];
                                for (int pi_idx = 0; pi_idx < b_prev.size(); ++pi_idx) {
                                    const NgLabel& Lp = arena[b_prev[pi_idx]];
                                    if (Lp.rc_half > new_rc + 1e-9) break; // b_prev is sorted!
                                    if ((Lp.mask & new_mask) == Lp.mask) {
                                        if (Lp.prev == 0 || v_bit_row[Lp.prev] >= 0 || Lp.prev == cand_prev) {
                                            dominated = true;
                                            break;
                                        }
                                        if (first_dom_prev < 0) {
                                            first_dom_prev = (int)Lp.prev;
                                        } else if ((int)Lp.prev != first_dom_prev) {
                                            dominated = true;
                                            break;
                                        }
                                    }
                                }
                                if (dominated) break;
                            }
                        }
                        if (dominated) continue;

                        // Intra-bucket exact 2C-ng subset dominance in bucket (v, q_new) with Top-2 Prev rule
                        Vec<int32_t>& b_vq = buckets[v_base + q_new];
                        int write_k = 0;
                        for (int ki = 0; ki < b_vq.size(); ++ki) {
                            int32_t ex_id = b_vq[ki];
                            const NgLabel& Lex = arena[ex_id];
                            if (!dominated && Lex.rc_half <= new_rc + 1e-9 && (Lex.mask & new_mask) == Lex.mask) {
                                if (Lex.prev == 0 || v_bit_row[Lex.prev] >= 0 || Lex.prev == cand_prev) {
                                    dominated = true;
                                } else if (first_dom_prev < 0) {
                                    first_dom_prev = (int)Lex.prev;
                                } else if ((int)Lex.prev != first_dom_prev) {
                                    dominated = true;
                                }
                            }
                            if (!dominated && new_rc <= Lex.rc_half + 1e-9 && (new_mask & Lex.mask) == new_mask) {
                                if (cand_prev_in_nv || cand_prev == Lex.prev) {
                                    continue; // cand dominates Lex -> drop Lex!
                                }
                            }
                            b_vq[write_k++] = ex_id;
                        }
                        b_vq.size_ = write_k;
                        if (dominated) continue;

                        if (max_labels_per_bucket > 0 && b_vq.size() >= max_labels_per_bucket) {
                            hit_trunc_or_timeout = true;
                            int worst_pos = 0;
                            double worst_rc = arena[b_vq[0]].rc_half;
                            for (int ki = 1; ki < b_vq.size(); ++ki) {
                                double rck = arena[b_vq[ki]].rc_half;
                                if (rck > worst_rc) {
                                    worst_rc = rck;
                                    worst_pos = ki;
                                }
                            }
                            if (new_rc >= worst_rc - 1e-9) continue;
                            int32_t new_id = arena.size();
                            NgLabel NL;
                            NL.rc_half = new_rc;
                            NL.parent = lab_idx;
                            NL.mask = new_mask;
                            NL.node = (uint16_t)v;
                            NL.prev = cand_prev;
                            NL.load = (uint8_t)q_new;
                            arena.push_back(NL);
                            b_vq[worst_pos] = new_id;
                        } else {
                            int32_t new_id = arena.size();
                            NgLabel NL;
                            NL.rc_half = new_rc;
                            NL.parent = lab_idx;
                            NL.mask = new_mask;
                            NL.node = (uint16_t)v;
                            NL.prev = cand_prev;
                            NL.load = (uint8_t)q_new;
                            arena.push_back(NL);
                            b_vq.push_back(new_id);
                        }

                        // Safety cap on arena size (3.2M labels = ~76 MB max RAM)
                        if (arena.size() >= 3200000) {
                            hit_trunc_or_timeout = true;
                            break;
                        }
                    }
                    if (arena.size() >= 3200000) break;
                }
                if (arena.size() >= 3200000) break;
            }
            if (hit_trunc_or_timeout && (now_ms() >= deadline || arena.size() >= 3200000)) break;
        }

        // 3. Meet-in-the-Middle Join across all pivots u = 1..n
        double pass_min_ng_rc = 0.0;
        Vec<int32_t> u_labs;
        u_labs.reserve(512);
        Vec<CycleRecord> cycles;
        cycles.reserve(128);

        int fwd_buf[260];
        int seq_buf[524];
        int uniq_buf[260];
        Route polish_rt;
        polish_rt.nodes.reserve(260);

        for (int u = 1; u <= n; ++u) {
            if ((u & 31) == 0 && now_ms() >= deadline) {
                hit_trunc_or_timeout = true;
                break;
            }
            u_labs.clear();
            const int u_base = u * q_stride;
            const int32_t du = dem[u];
            for (int q = du; q <= Q; ++q) {
                const Vec<int32_t>& b = buckets[u_base + q];
                for (int i = 0; i < b.size(); ++i) u_labs.push_back(b[i]);
            }
            if (u_labs.empty()) continue;

            const NgLabel* ar_ptr = arena.data_;
            if (u_labs.size() > 1) {
                quicksort(u_labs.data_, 0, u_labs.size() - 1, [ar_ptr](int32_t a, int32_t b) {
                    return ar_ptr[a].rc_half < ar_ptr[b].rc_half;
                });
            }

            const double best0 = ar_ptr[u_labs[0]].rc_half;
            if (2.0 * best0 - pi0 >= rc_threshold - 1e-9 && 2.0 * best0 - pi0 >= pass_min_ng_rc - 1e-9) {
                continue;
            }

            int pivot_elem_added = 0;
            int pivot_cyc_logged = 0;
            const int MAX_PIVOT_ELEM = 20;

            for (int i = 0; i < u_labs.size(); ++i) {
                const NgLabel& Li = ar_ptr[u_labs[i]];
                double active_cut = (pivot_elem_added < MAX_PIVOT_ELEM) ? rc_threshold : pass_min_ng_rc;
                if (Li.rc_half + best0 - pi0 >= active_cut - 1e-9) break;

                for (int j = i; j < u_labs.size(); ++j) {
                    const NgLabel& Lj = ar_ptr[u_labs[j]];
                    double rc_join = Li.rc_half + Lj.rc_half - pi0;
                    active_cut = (pivot_elem_added < MAX_PIVOT_ELEM) ? rc_threshold : pass_min_ng_rc;
                    if (rc_join >= active_cut - 1e-9) break;

                    if ((int)Li.load + (int)Lj.load - du > Q) continue;
                    if ((Li.mask & Lj.mask) != 0) continue;
                    if (Li.prev != 0 && Li.prev == Lj.prev) continue; // Exact pivot 2-cycle elimination (prev -> u -> prev)

                    // Valid ng-route! Update exact minimum ng reduced cost
                    if (rc_join < pass_min_ng_rc) pass_min_ng_rc = rc_join;
                    if (pivot_elem_added >= MAX_PIVOT_ELEM) continue;

                    // Reconstruct sequence: rev(Li) + tail(Lj)
                    int flen = 0;
                    int32_t cur = u_labs[i];
                    while (cur >= 0 && flen < 258) {
                        fwd_buf[flen++] = (int)ar_ptr[cur].node;
                        cur = ar_ptr[cur].parent;
                    }
                    int slen = 0;
                    for (int t = flen - 1; t >= 0; --t) seq_buf[slen++] = fwd_buf[t];

                    cur = Lj.parent;
                    while (cur >= 0 && slen < 520) {
                        seq_buf[slen++] = (int)ar_ptr[cur].node;
                        cur = ar_ptr[cur].parent;
                    }

                    // Check elementarity in O(slen) via stamp array
                    ++cur_stamp;
                    if (cur_stamp == 0) {
                        seen_pos.assign(n_stride, 0);
                        cur_stamp = 1;
                    }
                    int cyc_start = -1, cyc_end = -1;
                    int ulen = 0;
                    double uniq_dual = 0.0;
                    int32_t uniq_load = 0;
                    for (int t = 0; t < slen; ++t) {
                        int nd = seq_buf[t];
                        // Store (cur_stamp << 10) | (t + 1)
                        uint32_t prev_tag = seen_pos[nd];
                        if ((prev_tag >> 10) == cur_stamp) {
                            if (cyc_start < 0) {
                                cyc_start = (int)(prev_tag & 1023u) - 1;
                                cyc_end = t;
                            }
                        } else {
                            seen_pos[nd] = (cur_stamp << 10) | (uint32_t)(t + 1);
                            if (ulen < 258) {
                                uniq_buf[ulen++] = nd;
                                uniq_dual += dual_pi[nd];
                                uniq_load += dem[nd];
                            }
                        }
                    }

                    if (cyc_start < 0) {
                        // 100% Elementary route! Polish with exact Held-Karp (s <= 12) or 2-opt/Or-opt (s > 12)
                        polish_rt.nodes.resize(slen);
                        for (int t = 0; t < slen; ++t) polish_rt.nodes[t] = seq_buf[t];
                        intra_route_polish(P, polish_rt);
                        add_elem_route(polish_rt.nodes.data_, slen, polish_rt.cost, uniq_dual);
                        ++pivot_elem_added;
                    } else {
                        // Non-elementary ng-route:
                        // (a) Record cycle for Dynamic ng-Augmentation (DNG)
                        if (dng_it + 1 < dng_rounds && pivot_cyc_logged < 2 && cycles.size() < 256) {
                            int clen = cyc_end - cyc_start - 1;
                            if (clen >= 1 && clen <= 32) {
                                CycleRecord cr;
                                cr.rc = rc_join;
                                cr.rep_v = seq_buf[cyc_start];
                                cr.len = clen;
                                for (int t = 0; t < clen; ++t) cr.mids[t] = seq_buf[cyc_start + 1 + t];
                                cycles.push_back(cr);
                                ++pivot_cyc_logged;
                            }
                        }
                        // (b) Also test deduplicated unique customer subset (guaranteed load <= Q!)
                        if (ulen >= 2 && uniq_load <= Q) {
                            polish_rt.nodes.resize(ulen);
                            for (int t = 0; t < ulen; ++t) polish_rt.nodes[t] = uniq_buf[t];
                            intra_route_polish(P, polish_rt);
                            if ((double)polish_rt.cost - uniq_dual - pi0 < rc_threshold - 1e-9) {
                                add_elem_route(polish_rt.nodes.data_, ulen, polish_rt.cost, uniq_dual);
                            }
                        }
                    }
                }
            }
        }

        final_min_ng_rc = pass_min_ng_rc;
        final_exact = hit_trunc_or_timeout ? 0 : 1;

        // Dynamic ng-Set Augmentation (Roberti & Mingozzi 2014): trigger extra DNG pass ONLY when cycles
        // are starving elementary route discovery (elem_entries < 160), otherwise update Master LP immediately!
        if (dng_it + 1 >= dng_rounds || cycles.empty() || elem_entries.size() >= 160) break;
        if (cycles.size() > 1) {
            quicksort(cycles.data_, 0, cycles.size() - 1, [](const CycleRecord& a, const CycleRecord& b) {
                return a.rc < b.rc;
            });
        }
        int augmented = 0;
        int take_c = cycles.size() < 48 ? cycles.size() : 48;
        for (int ci = 0; ci < take_c; ++ci) {
            const CycleRecord& cr = cycles[ci];
            int rv = cr.rep_v;
            for (int t = 0; t < cr.len; ++t) {
                int mid = cr.mids[t];
                if (mid != rv && ng_bit_of[mid * n_stride + rv] < 0 && ng_cnt[mid] < MAX_NG) {
                    int slot = ng_cnt[mid];
                    ng_list[mid * MAX_NG + slot] = rv;
                    ng_bit_of[mid * n_stride + rv] = (int8_t)slot;
                    ng_cnt[mid] = slot + 1;
                    ++augmented;
                }
            }
        }
        if (augmented == 0) break;
    }

    if (out_min_ng_rc) *out_min_ng_rc = final_min_ng_rc;
    if (out_is_exact) *out_is_exact = final_exact;

    // Sort all unique elementary columns ascending by true reduced cost (most negative first!)
    if (elem_entries.size() > 1) {
        quicksort(elem_entries.data_, 0, elem_entries.size() - 1, [](const ElemEntry& a, const ElemEntry& b) {
            return a.rc < b.rc;
        });
    }

    // Two-pass stratified customer-diversity export so 1 high-dual cluster never starves the rest of the map!
    Vec<uint8_t> taken(elem_entries.size());
    taken.assign(elem_entries.size(), 0);
    Vec<int32_t> cust_cov(n_stride);
    cust_cov.assign(n_stride, 0);

    int exported = 0;
    int poff = 0;
    for (int pass = 0; pass < 2 && exported < max_pool_routes; ++pass) {
        for (int i = 0; i < elem_entries.size(); ++i) {
            if (taken[i]) continue;
            const ElemEntry& e = elem_entries[i];
            if (exported >= max_pool_routes) break;
            if (poff + e.len > max_pool_nodes) break;
            if (pass == 0) {
                bool helps_under = false;
                for (int k = 0; k < e.len; ++k) {
                    if (cust_cov[elem_nodes[e.offset + k]] < 5) {
                        helps_under = true;
                        break;
                    }
                }
                if (!helps_under) continue;
            }
            taken[i] = 1;
            out_pool_lens[exported] = e.len;
            out_pool_costs[exported] = e.cost;
            for (int k = 0; k < e.len; ++k) {
                int nd = elem_nodes[e.offset + k];
                out_pool_flat[poff + k] = nd;
                cust_cov[nd] += 1;
            }
            poff += e.len;
            ++exported;
        }
    }
    return exported;
}

// ========================= OP-M2: FIXED-ANCHOR OPEN-WINDOW SEAM SURGERY =========================
// Optimizes M heterogeneous open paths: vehicle p starts at (ax[p], ay[p]), ends at (bx[p], by[p]),
// has residual capacity Q_p[p], and visits a subset of customers 1..n (each customer visited once).
int64_t clss_solve_open_window(
    int n,                      // window customers 1..n
    int M,                      // number of open vehicles 0..M-1
    const double* xs,           // customer x[1..n] (index 0 unused)
    const double* ys,           // customer y[1..n]
    const int32_t* dem,         // customer dem[1..n]
    const double* ax,           // start anchor x[0..M-1]
    const double* ay,           // start anchor y[0..M-1]
    const double* bx,           // end anchor x[0..M-1]
    const double* by,           // end anchor y[0..M-1]
    const int32_t* Q_p,         // residual capacity[0..M-1]
    const int32_t* nn,          // [n + 1][k_nn] in 1..n
    int k_nn,
    const int32_t* init_flat,   // initial sub-paths concatenated (length n)
    const int32_t* init_lens,   // length M (may include 0-length)
    int num_iters,
    int max_ms,
    int l_max,
    int c_bar,
    double temp_start,
    uint64_t seed,
    // Best window solution output (exactly M paths, some possibly length 0)
    int32_t* out_flat,          // size >= n
    int32_t* out_lens,          // size M
    // Open-path pool output for HiGHS Multi-Anchor Set Partitioning
    int32_t* out_pool_veh,      // size max_pool_routes (0..M-1)
    int32_t* out_pool_flat,     // size max_pool_nodes
    int32_t* out_pool_lens,     // size max_pool_routes (0 allowed!)
    int64_t* out_pool_costs,    // size max_pool_routes
    int32_t max_pool_routes,
    int32_t max_pool_nodes,
    int32_t* out_pool_count
) {
    using namespace clss;
    int64_t t0_ms = now_ms();
    int64_t deadline = t0_ms + (max_ms > 0 ? (int64_t)max_ms : 60000LL);
    Rng rng(seed);

    // Build unified node coordinate arrays of size tot = n + 1 + 2*M:
    // 1..n: customers; sa(p) = n + 1 + p; ea(p) = n + 1 + M + p
    const int tot = n + 1 + 2 * M;
    Vec<double> all_x(tot), all_y(tot);
    all_x[0] = 0.0; all_y[0] = 0.0;
    for (int i = 1; i <= n; ++i) { all_x[i] = xs[i]; all_y[i] = ys[i]; }
    for (int p = 0; p < M; ++p) {
        all_x[n + 1 + p] = ax[p];
        all_y[n + 1 + p] = ay[p];
        all_x[n + 1 + M + p] = bx[p];
        all_y[n + 1 + M + p] = by[p];
    }
    Vec<int32_t> D(tot * tot);
    for (int i = 0; i < tot; ++i) {
        D[i * tot + i] = 0;
        for (int j = i + 1; j < tot; ++j) {
            int32_t d = (int32_t)(int64_t)(hypot(all_x[i] - all_x[j], all_y[i] - all_y[j]) + 0.5);
            D[i * tot + j] = d;
            D[j * tot + i] = d;
        }
    }
    auto d_of = [&](int u, int v) -> int32_t { return D[u * tot + v]; };
    auto sa_of = [&](int p) -> int { return n + 1 + p; };
    auto ea_of = [&](int p) -> int { return n + 1 + M + p; };

    auto calc_open_cost = [&](int p, const int* seq, int len) -> int64_t {
        int sa = sa_of(p), ea = ea_of(p);
        if (len <= 0) return (int64_t)d_of(sa, ea);
        int64_t c = d_of(sa, seq[0]);
        for (int i = 0; i + 1 < len; ++i) c += d_of(seq[i], seq[i + 1]);
        c += d_of(seq[len - 1], ea);
        return c;
    };

    // Exact Open-Endpoint Held-Karp DP for 1 <= len <= 10
    auto polish_open_path = [&](int p, Route& rt) {
        int s = rt.nodes.size();
        int sa = sa_of(p), ea = ea_of(p);
        if (s == 0) {
            rt.cost = d_of(sa, ea);
            return;
        }
        if (s == 1) {
            rt.cost = (int64_t)d_of(sa, rt.nodes[0]) + (int64_t)d_of(rt.nodes[0], ea);
            return;
        }
        if (s <= 10) {
            int nodes[10];
            for (int i = 0; i < s; ++i) nodes[i] = rt.nodes[i];
            const int full = (1 << s) - 1;
            const int32_t INF = 0x3FFFFFFF;
            int32_t dp[1024][10];
            uint8_t par[1024][10];
            for (int m = 1; m <= full; ++m)
                for (int i = 0; i < s; ++i) dp[m][i] = INF;
            for (int i = 0; i < s; ++i) {
                dp[1 << i][i] = d_of(sa, nodes[i]);
                par[1 << i][i] = 255;
            }
            for (int m = 1; m < full; ++m) {
                for (int u = 0; u < s; ++u) {
                    int32_t cur = dp[m][u];
                    if (cur == INF) continue;
                    int rem = (~m) & full;
                    while (rem) {
                        int v = __builtin_ctz((unsigned int)rem);
                        rem &= (rem - 1);
                        int nm = m | (1 << v);
                        int32_t cand = cur + d_of(nodes[u], nodes[v]);
                        if (cand < dp[nm][v]) {
                            dp[nm][v] = cand;
                            par[nm][v] = (uint8_t)u;
                        }
                    }
                }
            }
            int32_t best_c = INF;
            int best_last = 0;
            for (int u = 0; u < s; ++u) {
                int32_t cand = dp[full][u] + d_of(nodes[u], ea);
                if (cand < best_c) { best_c = cand; best_last = u; }
            }
            int64_t cur_c = calc_open_cost(p, rt.nodes.data_, s);
            if ((int64_t)best_c < cur_c) {
                int m = full, cur = best_last;
                for (int idx = s - 1; idx >= 0; --idx) {
                    rt.nodes[idx] = nodes[cur];
                    uint8_t pr = par[m][cur];
                    m ^= (1 << cur);
                    cur = (int)pr;
                }
                rt.cost = best_c;
            } else {
                rt.cost = cur_c;
            }
            return;
        }

        // Open-path 2-opt + Or-opt(1,2,3, fwd & rev) for s > 10
        rt.cost = calc_open_cost(p, rt.nodes.data_, s);
        Vec<int> buf;
        buf.reserve(s + 2);
        bool loop = true;
        int guard = 0;
        while (loop && guard < 20) {
            loop = false;
            ++guard;
            bool imp2 = true;
            while (imp2) {
                imp2 = false;
                int* nd = rt.nodes.data_;
                for (int i = -1; i < s - 1; ++i) {
                    int a = (i < 0) ? sa : nd[i];
                    int b = nd[i + 1];
                    int32_t dab = d_of(a, b);
                    for (int j = i + 1; j < s; ++j) {
                        if (j == i + 1 && i >= 0) {
                            // length-2 swap (nd[i+1], nd[j]) is empty if j==i+1! Need j >= i + 2
                        }
                        if (j < i + 2) continue;
                        int c = nd[j];
                        int d = (j + 1 < s) ? nd[j + 1] : ea;
                        int32_t delta = d_of(a, c) + d_of(b, d) - dab - d_of(c, d);
                        if (delta < 0) {
                            int l = i + 1, h = j;
                            while (l < h) { swap_val(nd[l], nd[h]); ++l; --h; }
                            rt.cost += delta;
                            imp2 = true;
                            break;
                        }
                    }
                    if (imp2) break;
                }
            }
            for (int seg_len = 1; seg_len <= 3; ++seg_len) {
                if (s <= seg_len) continue;
                int* nd = rt.nodes.data_;
                bool moved = false;
                for (int i = 0; i <= s - seg_len; ++i) {
                    int prev_i = (i == 0) ? sa : nd[i - 1];
                    int first_s = nd[i];
                    int last_s = nd[i + seg_len - 1];
                    int next_i = (i + seg_len == s) ? ea : nd[i + seg_len];
                    int32_t rem_gain = d_of(prev_i, first_s) + d_of(last_s, next_i) - d_of(prev_i, next_i);

                    int32_t best_d = 0;
                    int best_j = -2;
                    bool best_rev = false;
                    for (int j = -1; j < s; ++j) {
                        if (j >= i - 1 && j <= i + seg_len - 1) continue;
                        int u = (j < 0) ? sa : nd[j];
                        int v = (j + 1 < s) ? nd[j + 1] : ea;
                        int32_t duv = d_of(u, v);
                        int32_t df = d_of(u, first_s) + d_of(last_s, v) - duv - rem_gain;
                        if (df < best_d) { best_d = df; best_j = j; best_rev = false; }
                        if (seg_len >= 2) {
                            int32_t dr = d_of(u, last_s) + d_of(first_s, v) - duv - rem_gain;
                            if (dr < best_d) { best_d = dr; best_j = j; best_rev = true; }
                        }
                    }
                    if (best_d < 0) {
                        int seg[3];
                        for (int t = 0; t < seg_len; ++t)
                            seg[t] = best_rev ? nd[i + seg_len - 1 - t] : nd[i + t];
                        buf.clear();
                        if (best_j == -1) {
                            for (int t = 0; t < seg_len; ++t) buf.push_back(seg[t]);
                        }
                        for (int k = 0; k < s; ++k) {
                            if (k >= i && k < i + seg_len) continue;
                            buf.push_back(nd[k]);
                            if (k == best_j) {
                                for (int t = 0; t < seg_len; ++t) buf.push_back(seg[t]);
                            }
                        }
                        memcpy(nd, buf.data_, (size_t)s * sizeof(int));
                        rt.cost += best_d;
                        moved = true;
                        loop = true;
                        break;
                    }
                }
                if (moved) break;
            }
        }
        rt.cost = calc_open_cost(p, rt.nodes.data_, s);
    };

    // Zobrist hash table keyed by (veh_p, customer_subset)
    Vec<uint64_t> zob(n + 1);
    Rng zr(seed ^ 0x517CC1B727220A95ULL);
    for (int i = 1; i <= n; ++i) zob[i] = zr.next_u64();

    struct OpenPoolEntry {
        uint64_t hash;
        int32_t veh;
        int32_t len;
        int32_t offset;
        int64_t cost;
    };
    const int HT_SZ = 131072;
    const int HT_MSK = HT_SZ - 1;
    Vec<int32_t> htab(HT_SZ);
    htab.assign(HT_SZ, -1);
    Vec<OpenPoolEntry> pentries;
    pentries.reserve(8192);
    Vec<int32_t> pnodes;
    pnodes.reserve(65536);

    auto add_open_pool = [&](int veh, const int* nd, int len, int64_t cost) {
        if (max_pool_routes <= 0) return;
        uint64_t h = (uint64_t)(veh + 1) * 0x9E3779B97F4A7C15ULL ^ ((uint64_t)len * 0xBF58476D1CE4E5B9ULL);
        for (int i = 0; i < len; ++i) h ^= zob[nd[i]];
        int slot = (int)(h & (uint64_t)HT_MSK);
        while (true) {
            int idx = htab[slot];
            if (idx == -1) {
                if (pentries.size() >= max_pool_routes) return;
                if (pnodes.size() + len > max_pool_nodes) return;
                OpenPoolEntry e;
                e.hash = h; e.veh = veh; e.len = len; e.offset = pnodes.size(); e.cost = cost;
                for (int i = 0; i < len; ++i) pnodes.push_back(nd[i]);
                htab[slot] = pentries.size();
                pentries.push_back(e);
                return;
            }
            OpenPoolEntry& ex = pentries[idx];
            if (ex.hash == h && ex.veh == veh && ex.len == len) {
                if (cost < ex.cost) {
                    ex.cost = cost;
                    for (int i = 0; i < len; ++i) pnodes[ex.offset + i] = nd[i];
                }
                return;
            }
            slot = (slot + 1) & HT_MSK;
        }
    };

    // Always seed empty-shortcut column (veh p, len 0) for every vehicle p!
    for (int p = 0; p < M; ++p) {
        add_open_pool(p, nullptr, 0, d_of(sa_of(p), ea_of(p)));
    }

    struct WinSol {
        Vec<Route> paths; // length M fixed!
        Vec<int32_t> veh_of; // 1..n -> 0..M-1
        Vec<int32_t> pos_of; // 1..n -> index in paths[p].nodes
        int64_t total_cost = 0;
    };

    auto sync_win = [&](WinSol& ws) {
        ws.veh_of.assign(n + 1, -1);
        ws.pos_of.assign(n + 1, -1);
        ws.total_cost = 0;
        for (int p = 0; p < M; ++p) {
            Route& rt = ws.paths[p];
            rt.load = 0;
            for (int i = 0; i < rt.nodes.size(); ++i) {
                int c = rt.nodes[i];
                rt.load += dem[c];
                ws.veh_of[c] = p;
                ws.pos_of[c] = i;
            }
            rt.cost = calc_open_cost(p, rt.nodes.data_, rt.nodes.size());
            ws.total_cost += rt.cost;
        }
    };

    WinSol best_ws;
    best_ws.paths.resize(M);
    int ioff = 0;
    for (int p = 0; p < M; ++p) {
        int ln = init_lens[p];
        best_ws.paths[p].nodes.resize(ln);
        for (int i = 0; i < ln; ++i) best_ws.paths[p].nodes[i] = init_flat[ioff + i];
        ioff += ln;
        polish_open_path(p, best_ws.paths[p]);
    }
    sync_win(best_ws);

    // Open-Path CROSS(p_len, q_len) (0 <= p_len, q_len <= 7, both orientations) + Swap* across all M*(M-1)/2 vehicle pairs!
    auto open_local_search = [&](WinSol& ws) {
        Vec<int32_t> pd1, pd2;
        Vec<int> new1, new2;
        for (int pass = 0; pass < 8; ++pass) {
            bool imp = false;
            for (int p1 = 0; p1 < M; ++p1) {
                for (int p2 = p1 + 1; p2 < M; ++p2) {
                    Route& r1 = ws.paths[p1];
                    Route& r2 = ws.paths[p2];
                    int n1 = r1.nodes.size();
                    int n2 = r2.nodes.size();
                    if (n1 == 0 && n2 == 0) continue;

                    pd1.resize(n1 + 1); pd1[0] = 0;
                    for (int i = 0; i < n1; ++i) pd1[i + 1] = pd1[i] + dem[r1.nodes[i]];
                    pd2.resize(n2 + 1); pd2[0] = 0;
                    for (int j = 0; j < n2; ++j) pd2[j + 1] = pd2[j] + dem[r2.nodes[j]];

                    int sa1 = sa_of(p1), ea1 = ea_of(p1);
                    int sa2 = sa_of(p2), ea2 = ea_of(p2);
                    const int PMAX = 7;

                    int32_t best_d = 0;
                    int bi = -1, bp = 0, bj = -1, bq = 0;
                    bool brev1 = false, brev2 = false;

                    for (int i = 0; i <= n1; ++i) {
                        int phi = (n1 - i) < PMAX ? (n1 - i) : PMAX;
                        for (int pl = 0; pl <= phi; ++pl) {
                            int32_t ds1 = pd1[i + pl] - pd1[i];
                            int prev1 = (i == 0) ? sa1 : r1.nodes[i - 1];
                            int next1 = (i + pl == n1) ? ea1 : r1.nodes[i + pl];
                            int f1 = (pl > 0) ? r1.nodes[i] : 0;
                            int l1 = (pl > 0) ? r1.nodes[i + pl - 1] : 0;
                            int32_t old1 = (pl == 0) ? d_of(prev1, next1) : (d_of(prev1, f1) + d_of(l1, next1));

                            for (int j = 0; j <= n2; ++j) {
                                int qhi = (n2 - j) < PMAX ? (n2 - j) : PMAX;
                                for (int ql = 0; ql <= qhi; ++ql) {
                                    if (pl == 0 && ql == 0) continue;
                                    int32_t ds2 = pd2[j + ql] - pd2[j];
                                    if (r1.load - ds1 + ds2 > Q_p[p1]) continue;
                                    if (r2.load - ds2 + ds1 > Q_p[p2]) continue;

                                    int prev2 = (j == 0) ? sa2 : r2.nodes[j - 1];
                                    int next2 = (j + ql == n2) ? ea2 : r2.nodes[j + ql];
                                    int f2 = (ql > 0) ? r2.nodes[j] : 0;
                                    int l2 = (ql > 0) ? r2.nodes[j + ql - 1] : 0;
                                    int32_t old2 = (ql == 0) ? d_of(prev2, next2) : (d_of(prev2, f2) + d_of(l2, next2));

                                    int32_t nw1; bool rv2 = false;
                                    if (ql == 0) nw1 = d_of(prev1, next1);
                                    else {
                                        nw1 = d_of(prev1, f2) + d_of(l2, next1);
                                        if (ql >= 2) {
                                            int32_t rc = d_of(prev1, l2) + d_of(f2, next1);
                                            if (rc < nw1) { nw1 = rc; rv2 = true; }
                                        }
                                    }
                                    int32_t nw2; bool rv1 = false;
                                    if (pl == 0) nw2 = d_of(prev2, next2);
                                    else {
                                        nw2 = d_of(prev2, f1) + d_of(l1, next2);
                                        if (pl >= 2) {
                                            int32_t rc = d_of(prev2, l1) + d_of(f1, next2);
                                            if (rc < nw2) { nw2 = rc; rv1 = true; }
                                        }
                                    }
                                    int32_t delta = (nw1 + nw2) - (old1 + old2);
                                    if (delta < best_d) {
                                        best_d = delta;
                                        bi = i; bp = pl; bj = j; bq = ql;
                                        brev1 = rv1; brev2 = rv2;
                                    }
                                }
                            }
                        }
                    }

                    if (best_d < 0) {
                        new1.clear(); new2.clear();
                        for (int t = 0; t < bi; ++t) new1.push_back(r1.nodes[t]);
                        if (!brev2) { for (int t = 0; t < bq; ++t) new1.push_back(r2.nodes[bj + t]); }
                        else { for (int t = bq - 1; t >= 0; --t) new1.push_back(r2.nodes[bj + t]); }
                        for (int t = bi + bp; t < n1; ++t) new1.push_back(r1.nodes[t]);

                        for (int t = 0; t < bj; ++t) new2.push_back(r2.nodes[t]);
                        if (!brev1) { for (int t = 0; t < bp; ++t) new2.push_back(r1.nodes[bi + t]); }
                        else { for (int t = bp - 1; t >= 0; --t) new2.push_back(r1.nodes[bi + t]); }
                        for (int t = bj + bq; t < n2; ++t) new2.push_back(r2.nodes[t]);

                        r1.nodes = static_cast<Vec<int>&&>(new1);
                        r2.nodes = static_cast<Vec<int>&&>(new2);
                        polish_open_path(p1, r1);
                        polish_open_path(p2, r2);
                        sync_win(ws);
                        imp = true;
                    }
                }
            }
            if (!imp) break;
        }
    };

    open_local_search(best_ws);
    for (int p = 0; p < M; ++p) {
        add_open_pool(p, best_ws.paths[p].nodes.data_, best_ws.paths[p].nodes.size(), best_ws.paths[p].cost);
    }

    WinSol cur_ws = best_ws;
    int stag = 0;
    Vec<uint8_t> rem_mask(n + 1);
    Vec<uint8_t> v_ruined(M);
    Vec<int> absent;

    for (int it = 0; it < num_iters; ++it) {
        if ((it & 7) == 0 && now_ms() >= deadline) break;
        double tf = (max_ms > 0) ? ((double)(now_ms() - t0_ms) / (double)max_ms) : 0.0;
        double inf = (num_iters > 1) ? ((double)it / (double)(num_iters - 1)) : 1.0;
        double prog = tf > inf ? tf : inf;
        if (prog > 1.0) prog = 1.0;
        double temp = temp_start * (1.0 - prog);
        if (temp < 0.4) temp = 0.4;

        WinSol cand = cur_ws;
        // Open-Window SISR Ruin across M vehicles
        int cb_use = (it % 6 == 0) ? (c_bar * 2) : c_bar;
        if (cb_use > n - 1) cb_use = n - 1;
        if (cb_use < 2) cb_use = 2;

        rem_mask.assign(n + 1, 0);
        v_ruined.assign(M, 0);
        absent.clear();

        int seed_c = rng.randint(1, n);
        int k_s = rng.randint(2, M);
        int picked = 0;
        for (int st = -1; st < k_nn && picked < k_s; ++st) {
            int c = (st < 0) ? seed_c : nn[(size_t)seed_c * k_nn + st];
            if (c < 1 || c > n || rem_mask[c]) continue;
            int vp = cand.veh_of[c];
            if (vp < 0 || v_ruined[vp]) continue;
            v_ruined[vp] = 1;
            ++picked;
            Route& rt = cand.paths[vp];
            int rlen = rt.nodes.size();
            if (rlen == 0) continue;
            int lt = rng.randint(1, rlen < l_max ? rlen : l_max);
            int pc = cand.pos_of[c];
            int lo = pc - lt + 1 < 0 ? 0 : pc - lt + 1;
            int hi = pc + lt > rlen ? rlen - lt : pc;
            if (hi < lo) hi = lo;
            int start = rng.randint(lo, hi);
            Vec<int> kept;
            kept.reserve(rlen);
            for (int i = 0; i < rlen; ++i) {
                if (i >= start && i < start + lt && absent.size() < cb_use * 2) {
                    rem_mask[rt.nodes[i]] = 1;
                    absent.push_back(rt.nodes[i]);
                } else {
                    kept.push_back(rt.nodes[i]);
                }
            }
            rt.nodes = static_cast<Vec<int>&&>(kept);
        }
        sync_win(cand);

        // Order absent (random or demand descending)
        rng.shuffle(absent.data_, absent.size());
        if (it % 3 == 0 && absent.size() > 1) {
            quicksort(absent.data_, 0, absent.size() - 1, [&](int a, int b) {
                return dem[a] > dem[b];
            });
        }

        // Blink Recreate into the M heterogeneous open vehicles (if infeasible due to tight packing, abort iter & retry)
        bool ok_ins = true;
        double blink = (it % 4 == 0) ? 0.0 : 0.03;
        for (int ai = 0; ai < absent.size(); ++ai) {
            int u = absent[ai];
            int32_t du = dem[u];
            int bp = -1, bpos = -1;
            int32_t bd = 0x3FFFFFFF;
            for (int p = 0; p < M; ++p) {
                const Route& rt = cand.paths[p];
                if (rt.load + du > Q_p[p]) continue;
                int sz = rt.nodes.size();
                int sa = sa_of(p), ea = ea_of(p);
                for (int q = 0; q <= sz; ++q) {
                    if (blink > 0.0 && rng.uniform() < blink) continue;
                    int a = (q == 0) ? sa : rt.nodes[q - 1];
                    int b = (q == sz) ? ea : rt.nodes[q];
                    int32_t d = d_of(a, u) + d_of(u, b) - d_of(a, b);
                    if (d < bd) { bd = d; bp = p; bpos = q; }
                }
            }
            if (bp == -1) {
                // Retry without blink
                for (int p = 0; p < M; ++p) {
                    const Route& rt = cand.paths[p];
                    if (rt.load + du > Q_p[p]) continue;
                    int sz = rt.nodes.size();
                    int sa = sa_of(p), ea = ea_of(p);
                    for (int q = 0; q <= sz; ++q) {
                        int a = (q == 0) ? sa : rt.nodes[q - 1];
                        int b = (q == sz) ? ea : rt.nodes[q];
                        int32_t d = d_of(a, u) + d_of(u, b) - d_of(a, b);
                        if (d < bd) { bd = d; bp = p; bpos = q; }
                    }
                }
            }
            if (bp == -1) { ok_ins = false; break; }
            Route& rt = cand.paths[bp];
            int sz = rt.nodes.size();
            rt.nodes.push_back(0);
            for (int t = sz; t > bpos; --t) rt.nodes[t] = rt.nodes[t - 1];
            rt.nodes[bpos] = u;
            rt.load += du;
        }
        if (!ok_ins) continue;

        for (int p = 0; p < M; ++p) polish_open_path(p, cand.paths[p]);
        sync_win(cand);
        open_local_search(cand);

        if (cand.total_cost <= best_ws.total_cost + (int64_t)(temp * 5.0 + 80)) {
            for (int p = 0; p < M; ++p) {
                add_open_pool(p, cand.paths[p].nodes.data_, cand.paths[p].nodes.size(), cand.paths[p].cost);
            }
        }
        if (cand.total_cost < best_ws.total_cost) {
            best_ws = cand;
            cur_ws = static_cast<WinSol&&>(cand);
            stag = 0;
        } else {
            int64_t diff = cand.total_cost - cur_ws.total_cost;
            bool acc = (diff <= 0);
            if (!acc && temp > 0.0) {
                double u = rng.uniform();
                if (u > 1e-12 && (double)diff < -temp * log(u)) acc = true;
            }
            if (acc) cur_ws = static_cast<WinSol&&>(cand);
            ++stag;
            if (stag > 120 && stag % 120 == 0) cur_ws = best_ws;
        }
    }

    sync_win(best_ws);
    int off = 0;
    for (int p = 0; p < M; ++p) {
        const Route& rt = best_ws.paths[p];
        out_lens[p] = rt.nodes.size();
        for (int i = 0; i < rt.nodes.size(); ++i) out_flat[off + i] = rt.nodes[i];
        off += rt.nodes.size();
    }

    int exported = 0;
    int poff = 0;
    for (int i = 0; i < pentries.size(); ++i) {
        const OpenPoolEntry& e = pentries[i];
        if (exported >= max_pool_routes) break;
        if (poff + e.len > max_pool_nodes) break;
        out_pool_veh[exported] = e.veh;
        out_pool_lens[exported] = e.len;
        out_pool_costs[exported] = e.cost;
        for (int k = 0; k < e.len; ++k) out_pool_flat[poff + k] = pnodes[e.offset + k];
        poff += e.len;
        ++exported;
    }
    if (out_pool_count) *out_pool_count = exported;
    return best_ws.total_cost;
}

// ========================= WAVE 7 (OP 7A + 7B + 7C): POLYTOPE-LIFT lm-SRC + RCC + NEGATION-TUNNEL 2C-ng PRICER =========================
// Lifts exact bidirectional half-capacity 2C-ng DP up to Q <= 1024 with:
//   1. Operator 7A: Up to 24 active 3-Customer Limited-Memory Subset-Row Cuts (lm-SRC, uint32_t parity mask)
//      with 3-cycle L1 LUT Jepsen dominance & exact 4-case reversal-symmetric Meet-in-the-Middle pivot join,
//      PLUS arbitrary symmetric Rounded Capacity Cut (RCC) edge duals mu_{u,v} >= 0 (0 extra DP state bits).
//   2. Operator 7B: Negation Flow-Tunnel Corridor Mask (`allowed_arc_mask`), sealing void walls while keeping
//      100% of active fractional LP tunnels open.
//   3. Operator 7C: Optional `ext_dmat` lower-bound super-node terminal metric for Meso Swendsen-Wang Quotient CG.
int32_t clss_ng_price_cut_tunnel(
    int n,
    int32_t Q,
    const double* xs,
    const double* ys,
    const int32_t* dem,
    const int32_t* nn,
    int k_nn,
    const int32_t* ext_dmat,         // optional (n+1)*(n+1) integer dmat (nullptr = EUC_2D nint)
    const double* dual_pi,           // length n + 1: dual_pi[0] = fleet dual, dual_pi[1..n] = node duals
    const double* edge_dual_mu,      // optional (n+1)*(n+1) symmetric RCC edge duals >= 0 (nullptr = none)
    const uint8_t* allowed_arc_mask, // optional (n+1)*(n+1) Negation Tunnel mask (nullptr = all open)
    int num_src_cuts,                // 0..24 active 3-customer lm-SRC cuts
    const uint32_t* node_S_mask,     // optional length n + 1 (bit c: u in S_c)
    const uint32_t* node_M_mask,     // optional length n + 1 (bit c: u in M_c, S_c <= M_c)
    const double* src_dual_eta,      // optional length num_src_cuts (eta_c >= 0)
    int ng_size,
    int dng_rounds,
    int max_labels_per_bucket,
    int max_arcs_per_node,
    double rc_threshold,
    int max_ms,
    uint64_t seed,
    int32_t* out_pool_flat,
    int32_t* out_pool_lens,
    int64_t* out_pool_costs,
    int32_t max_pool_routes,
    int32_t max_pool_nodes,
    double* out_min_ng_rc,
    int32_t* out_is_exact
) {
    using namespace clss;
    if (out_min_ng_rc) *out_min_ng_rc = 0.0;
    if (out_is_exact) *out_is_exact = 0;
    if (n <= 0 || Q <= 0 || Q > 1024 || n > 4500) return 0;

    int64_t t0_ms = now_ms();
    int64_t deadline = t0_ms + (max_ms > 0 ? (int64_t)max_ms : 60000LL);

    Problem P;
    P.init(n, Q, xs, ys, dem, nn, k_nn, seed, ext_dmat);
    const double pi0 = dual_pi[0];
    const int n_stride = n + 1;

    if (num_src_cuts < 0) num_src_cuts = 0;
    if (num_src_cuts > 24) num_src_cuts = 24;
    if (!node_S_mask || !node_M_mask || !src_dual_eta) num_src_cuts = 0;
    const uint32_t active_src_bits = (num_src_cuts > 0) ? ((num_src_cuts == 24) ? 0x00FFFFFFu : ((1u << num_src_cuts) - 1u)) : 0u;

    // Precompute 3-byte L1 lookup tables for O(1) Jepsen lm-SRC penalty evaluation sum_{c in mask} eta_c
    double eta_lut0[256];
    double eta_lut1[256];
    double eta_lut2[256];
    for (int m = 0; m < 256; ++m) {
        double s0 = 0.0, s1 = 0.0, s2 = 0.0;
        if (num_src_cuts > 0) {
            for (int b = 0; b < 8; ++b) {
                if (m & (1 << b)) {
                    if (b < num_src_cuts && src_dual_eta[b] > 0.0) s0 += src_dual_eta[b];
                    if (b + 8 < num_src_cuts && src_dual_eta[b + 8] > 0.0) s1 += src_dual_eta[b + 8];
                    if (b + 16 < num_src_cuts && src_dual_eta[b + 16] > 0.0) s2 += src_dual_eta[b + 16];
                }
            }
        }
        eta_lut0[m] = s0;
        eta_lut1[m] = s1;
        eta_lut2[m] = s2;
    }
    auto sum_eta = [&](uint32_t m) -> double {
        if (m == 0u) return 0.0;
        return eta_lut0[m & 255u] + eta_lut1[(m >> 8) & 255u] + eta_lut2[(m >> 16) & 255u];
    };

    auto eff_dist = [&](int a, int b) -> double {
        double d = (double)P.dist(a, b);
        if (edge_dual_mu != nullptr) {
            d -= edge_dual_mu[(size_t)a * n_stride + (size_t)b];
        }
        return d;
    };

    // Precompute shortest effective incident edge e1_eff[0..n], d_min, and exact 1D-knapsack bound rho_max[0..Q]
    Vec<double> e1_eff(n + 1);
    double e1_0 = 1e30;
    int32_t d_min = Q;
    for (int u = 1; u <= n; ++u) {
        if (dem[u] < d_min && dem[u] > 0) d_min = dem[u];
        double best_e = 1e30;
        if (!allowed_arc_mask || allowed_arc_mask[u] != 0) {
            double d0u = eff_dist(0, u);
            if (d0u < e1_0) e1_0 = d0u;
            best_e = d0u;
        }
        for (int v = 1; v <= n; ++v) {
            if (v == u) continue;
            if (allowed_arc_mask && allowed_arc_mask[(size_t)u * n_stride + v] == 0) continue;
            double duv = eff_dist(u, v);
            if (duv < best_e) best_e = duv;
        }
        if (best_e > 1e29) best_e = eff_dist(0, u);
        e1_eff[u] = best_e;
    }
    if (e1_0 > 1e29) e1_0 = 0.0;
    if (d_min < 1) d_min = 1;
    e1_eff[0] = e1_0;

    Vec<double> sigma(n + 1);
    sigma[0] = 0.0;
    for (int u = 1; u <= n; ++u) {
        double s = dual_pi[u] - e1_eff[u];
        sigma[u] = s > 0.0 ? s : 0.0;
    }
    Vec<double> rho_max(Q + 2);
    rho_max[0] = 0.0;
    for (int r = 1; r <= Q; ++r) {
        double best = rho_max[r - 1];
        for (int u = 1; u <= n; ++u) {
            int32_t du = dem[u];
            if (du >= 1 && du <= r) {
                double cand = rho_max[r - du] + sigma[u];
                if (cand > best) best = cand;
            }
        }
        rho_max[r] = best;
    }

    struct NgCutArc {
        int32_t v;
        double alpha;    // eff_dist(u,v) - pi[v] + e1_eff[v]
        double step_rc;  // eff_dist(u,v) - 0.5*(pi[u] + pi[v])
    };
    bool full_arcs = (max_arcs_per_node <= 0 || max_arcs_per_node >= n - 1) && (allowed_arc_mask == nullptr);
    Vec<Vec<NgCutArc>> adj(n + 1);
    Vec<NgCutArc> tmp_arcs;
    tmp_arcs.reserve(n);
    for (int u = 1; u <= n; ++u) {
        int32_t du = dem[u];
        if (du >= Q) continue;
        tmp_arcs.clear();
        double piu = dual_pi[u];
        for (int v = 1; v <= n; ++v) {
            if (v == u) continue;
            if (allowed_arc_mask && allowed_arc_mask[(size_t)u * n_stride + v] == 0) continue;
            int32_t dv = dem[v];
            if (du + dv > Q) continue;
            double duv = eff_dist(u, v);
            double arc_lb = -pi0 + e1_0 + (duv - piu) + (e1_eff[v] - dual_pi[v]) - rho_max[Q - du - dv];
            if (arc_lb >= rc_threshold - 1e-9) continue;
            NgCutArc a;
            a.v = v;
            a.alpha = duv - dual_pi[v] + e1_eff[v];
            a.step_rc = duv - 0.5 * (piu + dual_pi[v]);
            tmp_arcs.push_back(a);
        }
        if (tmp_arcs.size() > 1) {
            quicksort(tmp_arcs.data_, 0, tmp_arcs.size() - 1, [](const NgCutArc& x, const NgCutArc& y) {
                return x.alpha < y.alpha;
            });
        }
        int keep = tmp_arcs.size();
        if (max_arcs_per_node > 0 && max_arcs_per_node < keep) keep = max_arcs_per_node;
        adj[u].resize(keep);
        for (int i = 0; i < keep; ++i) adj[u][i] = tmp_arcs[i];
    }

    const int MAX_NG = 16;
    if (ng_size < 4) ng_size = 4;
    if (ng_size > MAX_NG) ng_size = MAX_NG;
    int init_ng = ng_size < (n - 1) ? ng_size : (n - 1);
    if (dng_rounds > 1 && init_ng > 12) init_ng = 12;

    Vec<int32_t> ng_list(n_stride * MAX_NG);
    Vec<int32_t> ng_cnt(n_stride);
    ng_cnt.assign(n_stride, 0);
    Vec<int8_t> ng_bit_of(n_stride * n_stride);
    ng_bit_of.assign(n_stride * n_stride, (int8_t)-1);

    for (int u = 1; u <= n; ++u) {
        int added = 0;
        const int32_t* row = nn + (size_t)u * k_nn;
        int euclid_cap = init_ng > 8 ? 8 : init_ng;
        for (int k = 0; k < k_nn && added < euclid_cap; ++k) {
            int v = row[k];
            if (v >= 1 && v <= n && v != u && ng_bit_of[u * n_stride + v] < 0) {
                ng_list[u * MAX_NG + added] = v;
                ng_bit_of[u * n_stride + v] = (int8_t)added;
                ++added;
            }
        }
        const Vec<NgCutArc>& ua = adj[u];
        while (added < init_ng) {
            int best_v = -1;
            double best_src = 1e30;
            for (int ai = 0; ai < ua.size(); ++ai) {
                int v = ua[ai].v;
                if (ng_bit_of[u * n_stride + v] < 0 && ua[ai].step_rc < best_src) {
                    best_src = ua[ai].step_rc;
                    best_v = v;
                }
            }
            if (best_v < 0) break;
            ng_list[u * MAX_NG + added] = best_v;
            ng_bit_of[u * n_stride + best_v] = (int8_t)added;
            ++added;
        }
        for (int k = 0; k < k_nn && added < init_ng; ++k) {
            int v = row[k];
            if (v >= 1 && v <= n && v != u && ng_bit_of[u * n_stride + v] < 0) {
                ng_list[u * MAX_NG + added] = v;
                ng_bit_of[u * n_stride + v] = (int8_t)added;
                ++added;
            }
        }
        ng_cnt[u] = added;
    }

    auto eval_true_cut_rc = [&](const int* seq, int len, int64_t& out_cost) -> double {
        out_cost = P.exact_route_cost(seq, len);
        double rc = (double)out_cost - pi0;
        for (int t = 0; t < len; ++t) rc -= dual_pi[seq[t]];
        if (edge_dual_mu != nullptr) {
            rc -= edge_dual_mu[seq[0]];
            for (int t = 0; t + 1 < len; ++t) {
                rc -= edge_dual_mu[(size_t)seq[t] * n_stride + seq[t + 1]];
            }
            rc -= edge_dual_mu[(size_t)seq[len - 1] * n_stride + 0];
        }
        if (num_src_cuts > 0) {
            uint32_t par = 0u;
            for (int t = 0; t < len; ++t) {
                int nd = seq[t];
                par &= (node_M_mask[nd] & active_src_bits);
                uint32_t sh = (node_S_mask[nd] & active_src_bits);
                uint32_t tr = par & sh;
                if (tr) rc += sum_eta(tr);
                par ^= sh;
            }
        }
        return rc;
    };

    struct ElemCutEntry {
        uint64_t hash;
        int64_t cost;
        double rc;
        int32_t len;
        int32_t offset;
    };
    const int HT_CAP = 262144;
    const int HT_MASK = HT_CAP - 1;
    Vec<int32_t> elem_ht(HT_CAP);
    elem_ht.assign(HT_CAP, -1);
    Vec<ElemCutEntry> elem_entries;
    elem_entries.reserve(16384);
    Vec<int32_t> elem_nodes;
    elem_nodes.reserve(131072);

    auto add_elem_cut_route = [&](const int* seq, int len) {
        if (len <= 0) return;
        int64_t cost = 0;
        double rc = eval_true_cut_rc(seq, len, cost);
        if (rc >= rc_threshold - 1e-9) return;
        uint64_t h = (uint64_t)len * 0x9E3779B97F4A7C15ULL;
        for (int i = 0; i < len; ++i) h ^= P.zobrist[seq[i]];
        int slot = (int)(h & (uint64_t)HT_MASK);
        while (true) {
            int idx = elem_ht[slot];
            if (idx == -1) {
                if (elem_entries.size() >= 131072) return;
                ElemCutEntry e;
                e.hash = h;
                e.cost = cost;
                e.rc = rc;
                e.len = len;
                e.offset = elem_nodes.size();
                for (int i = 0; i < len; ++i) elem_nodes.push_back(seq[i]);
                elem_ht[slot] = elem_entries.size();
                elem_entries.push_back(e);
                return;
            }
            ElemCutEntry& ex = elem_entries[idx];
            if (ex.hash == h && ex.len == len) {
                if (rc < ex.rc - 1e-11 || (rc <= ex.rc + 1e-11 && cost < ex.cost)) {
                    ex.cost = cost;
                    ex.rc = rc;
                    for (int i = 0; i < len; ++i) elem_nodes[ex.offset + i] = seq[i];
                }
                return;
            }
            slot = (slot + 1) & HT_MASK;
        }
    };

    struct NgCutLabel {
        double rc_half;
        int32_t parent;
        uint32_t src_mask;
        uint16_t mask;
        uint16_t node;
        uint16_t prev;
        uint16_t load;
    };

    struct CycleRecord {
        double rc;
        int rep_v;
        int len;
        int mids[32];
    };

    if (dng_rounds < 1) dng_rounds = 1;
    if (dng_rounds > 5) dng_rounds = 5;

    const int H = Q / 2;
    const int q_stride = Q + 1;
    const int total_buckets = n_stride * q_stride;

    Vec<NgCutLabel> arena;
    arena.reserve(65536);
    Vec<Vec<int32_t>> buckets(total_buckets);
    Vec<double> best_empty_rc(total_buckets);
    Vec<uint32_t> seen_pos(n_stride);
    seen_pos.assign(n_stride, 0);
    uint32_t cur_stamp = 1;

    double final_min_ng_rc = 0.0;
    int32_t final_exact = 0;

    for (int dng_it = 0; dng_it < dng_rounds; ++dng_it) {
        if (dng_it > 0 && now_ms() >= deadline) break;

        arena.clear();
        for (int b = 0; b < total_buckets; ++b) {
            buckets[b].clear();
            best_empty_rc[b] = 1e30;
        }

        bool hit_trunc_or_timeout = !full_arcs;

        // 1. Seed 1-node labels (0 -> u)
        for (int u = 1; u <= n; ++u) {
            int32_t du = dem[u];
            if (du > Q) continue;
            if (allowed_arc_mask && allowed_arc_mask[u] == 0) continue;
            double rc_h = eff_dist(0, u) - 0.5 * dual_pi[u];
            double lb0 = rc_h - 0.5 * dual_pi[u] + e1_eff[u] - rho_max[Q - du] - pi0;
            if (lb0 >= rc_threshold - 1e-9) continue;

            int32_t idx = arena.size();
            NgCutLabel L;
            L.rc_half = rc_h;
            L.parent = -1;
            L.src_mask = (num_src_cuts > 0) ? (node_S_mask[u] & active_src_bits) : 0u;
            L.mask = 0;
            L.node = (uint16_t)u;
            L.prev = 0;
            L.load = (uint16_t)du;
            arena.push_back(L);
            buckets[u * q_stride + du].push_back(idx);
            for (int qq = du; qq <= Q; ++qq) {
                if (rc_h < best_empty_rc[u * q_stride + qq]) {
                    best_empty_rc[u * q_stride + qq] = rc_h;
                }
            }
        }

        // 2. Forward Half-Capacity DP for q = 1 .. H = floor(Q / 2)
        for (int q = 1; q <= H; ++q) {
            if (now_ms() >= deadline) {
                hit_trunc_or_timeout = true;
                break;
            }
            int rem_max_idx = Q - q - d_min;
            double rho_rem_bound = (rem_max_idx >= 0) ? rho_max[rem_max_idx] : 0.0;

            for (int u = 1; u <= n; ++u) {
                if ((u & 31) == 0 && now_ms() >= deadline) {
                    hit_trunc_or_timeout = true;
                    break;
                }
                Vec<int32_t>& b_uq = buckets[u * q_stride + q];
                if (b_uq.empty()) continue;

                if (b_uq.size() > 1) {
                    const NgCutLabel* ar_ptr = arena.data_;
                    quicksort(b_uq.data_, 0, b_uq.size() - 1, [ar_ptr](int32_t a, int32_t b) {
                        return ar_ptr[a].rc_half < ar_ptr[b].rc_half;
                    });
                }

                const Vec<NgCutArc>& u_arcs = adj[u];
                const int n_arcs = u_arcs.size();
                if (n_arcs == 0) continue;
                const double half_piu = 0.5 * dual_pi[u];
                const int32_t* u_ng = ng_list.data_ + u * MAX_NG;
                const int8_t* u_bit_row = ng_bit_of.data_ + u * n_stride;

                for (int li = 0; li < b_uq.size(); ++li) {
                    const int32_t lab_idx = b_uq[li];
                    const double cur_rc = arena[lab_idx].rc_half;
                    const uint32_t cur_src = arena[lab_idx].src_mask;
                    const uint16_t cur_mask = arena[lab_idx].mask;
                    const uint16_t cur_prev = arena[lab_idx].prev;
                    const double alpha_cutoff = rc_threshold + pi0 - (cur_rc - half_piu) + rho_rem_bound;

                    for (int ai = 0; ai < n_arcs; ++ai) {
                        const NgCutArc& arc = u_arcs[ai];
                        if (arc.alpha >= alpha_cutoff - 1e-9) break;
                        const int v = arc.v;
                        if ((uint16_t)v == cur_prev) continue;
                        const int q_new = q + dem[v];
                        if (q_new > Q) continue;

                        int8_t bv = u_bit_row[v];
                        if (bv >= 0 && (cur_mask & (uint16_t)(1u << bv))) continue;

                        uint32_t new_src = 0u;
                        double src_pen = 0.0;
                        uint32_t v_S = 0u;
                        if (num_src_cuts > 0) {
                            uint32_t m_keep = cur_src & (node_M_mask[v] & active_src_bits);
                            v_S = node_S_mask[v] & active_src_bits;
                            uint32_t trig = m_keep & v_S;
                            if (trig) src_pen = sum_eta(trig);
                            new_src = m_keep ^ v_S;
                        }

                        const double new_rc = cur_rc + arc.step_rc + src_pen;
                        const double exact_lb = new_rc - 0.5 * dual_pi[v] + e1_eff[v] - rho_max[Q - q_new] - pi0;
                        if (exact_lb >= rc_threshold - 1e-9) continue;

                        const int v_base = v * q_stride;
                        double seed_dom_pen = (num_src_cuts > 0) ? sum_eta(v_S & (~new_src)) : 0.0;
                        if (new_rc >= best_empty_rc[v_base + q_new] + seed_dom_pen - 1e-9) continue;

                        const int8_t* v_bit_row = ng_bit_of.data_ + v * n_stride;
                        uint16_t new_mask = 0;
                        uint32_t tmp_m = cur_mask;
                        while (tmp_m) {
                            int b = __builtin_ctz(tmp_m);
                            tmp_m &= (tmp_m - 1);
                            int z = u_ng[b];
                            int8_t bz = v_bit_row[z];
                            if (bz >= 0) new_mask |= (uint16_t)(1u << bz);
                        }
                        int8_t bu = v_bit_row[u];
                        if (bu >= 0) new_mask |= (uint16_t)(1u << bu);

                        const uint16_t cand_prev = (uint16_t)u;
                        const bool cand_prev_in_nv = (bu >= 0);

                        // Exact Jepsen lm-SRC + 2C-ng Top-2 Prev cross-load dominance
                        bool dominated = false;
                        int first_dom_prev = -1;
                        for (int step_q = 1; step_q <= 2; ++step_q) {
                            int qp = q_new - step_q * d_min;
                            if (qp >= 1 && qp <= q) {
                                const Vec<int32_t>& b_prev = buckets[v_base + qp];
                                for (int pi_idx = 0; pi_idx < b_prev.size(); ++pi_idx) {
                                    const NgCutLabel& Lp = arena[b_prev[pi_idx]];
                                    if (Lp.rc_half > new_rc + 1e-9) break;
                                    if ((Lp.mask & new_mask) == Lp.mask) {
                                        double jep_pen = (num_src_cuts > 0) ? sum_eta(Lp.src_mask & (~new_src)) : 0.0;
                                        if (Lp.rc_half + jep_pen <= new_rc + 1e-9) {
                                            if (Lp.prev == 0 || v_bit_row[Lp.prev] >= 0 || Lp.prev == cand_prev) {
                                                dominated = true;
                                                break;
                                            }
                                            if (first_dom_prev < 0) {
                                                first_dom_prev = (int)Lp.prev;
                                            } else if ((int)Lp.prev != first_dom_prev) {
                                                dominated = true;
                                                break;
                                            }
                                        }
                                    }
                                }
                                if (dominated) break;
                            }
                        }
                        if (dominated) continue;

                        // Intra-bucket exact Jepsen lm-SRC + 2C-ng dominance
                        Vec<int32_t>& b_vq = buckets[v_base + q_new];
                        int write_k = 0;
                        for (int ki = 0; ki < b_vq.size(); ++ki) {
                            int32_t ex_id = b_vq[ki];
                            const NgCutLabel& Lex = arena[ex_id];
                            if (!dominated && Lex.rc_half <= new_rc + 1e-9 && (Lex.mask & new_mask) == Lex.mask) {
                                double jep_pen = (num_src_cuts > 0) ? sum_eta(Lex.src_mask & (~new_src)) : 0.0;
                                if (Lex.rc_half + jep_pen <= new_rc + 1e-9) {
                                    if (Lex.prev == 0 || v_bit_row[Lex.prev] >= 0 || Lex.prev == cand_prev) {
                                        dominated = true;
                                    } else if (first_dom_prev < 0) {
                                        first_dom_prev = (int)Lex.prev;
                                    } else if ((int)Lex.prev != first_dom_prev) {
                                        dominated = true;
                                    }
                                }
                            }
                            if (!dominated && new_rc <= Lex.rc_half + 1e-9 && (new_mask & Lex.mask) == new_mask) {
                                if (cand_prev_in_nv || cand_prev == Lex.prev) {
                                    double rev_pen = (num_src_cuts > 0) ? sum_eta(new_src & (~Lex.src_mask)) : 0.0;
                                    if (new_rc + rev_pen <= Lex.rc_half + 1e-9) {
                                        continue; // cand strictly dominates Lex
                                    }
                                }
                            }
                            b_vq[write_k++] = ex_id;
                        }
                        b_vq.size_ = write_k;
                        if (dominated) continue;

                        NgCutLabel NL;
                        NL.rc_half = new_rc;
                        NL.parent = lab_idx;
                        NL.src_mask = new_src;
                        NL.mask = new_mask;
                        NL.node = (uint16_t)v;
                        NL.prev = cand_prev;
                        NL.load = (uint16_t)q_new;

                        if (max_labels_per_bucket > 0 && b_vq.size() >= max_labels_per_bucket) {
                            hit_trunc_or_timeout = true;
                            int worst_pos = 0;
                            double worst_rc = arena[b_vq[0]].rc_half;
                            for (int ki = 1; ki < b_vq.size(); ++ki) {
                                double rck = arena[b_vq[ki]].rc_half;
                                if (rck > worst_rc) {
                                    worst_rc = rck;
                                    worst_pos = ki;
                                }
                            }
                            if (new_rc >= worst_rc - 1e-9) continue;
                            int32_t new_id = arena.size();
                            arena.push_back(NL);
                            b_vq[worst_pos] = new_id;
                        } else {
                            int32_t new_id = arena.size();
                            arena.push_back(NL);
                            b_vq.push_back(new_id);
                        }

                        if (arena.size() >= 3200000) {
                            hit_trunc_or_timeout = true;
                            break;
                        }
                    }
                    if (arena.size() >= 3200000) break;
                }
                if (arena.size() >= 3200000) break;
            }
            if (hit_trunc_or_timeout && (now_ms() >= deadline || arena.size() >= 3200000)) break;
        }

        // 3. Exact 4-Case Reversal-Symmetric Meet-in-the-Middle Join across all pivots u = 1..n
        double pass_min_ng_rc = 0.0;
        Vec<int32_t> u_labs;
        u_labs.reserve(512);
        Vec<CycleRecord> cycles;
        cycles.reserve(128);

        int fwd_buf[520];
        int seq_buf[1030];
        int uniq_buf[520];
        Route polish_rt;
        polish_rt.nodes.reserve(520);

        for (int u = 1; u <= n; ++u) {
            if (now_ms() >= deadline) {
                hit_trunc_or_timeout = true;
                break;
            }
            u_labs.clear();
            const int u_base = u * q_stride;
            const int32_t du = dem[u];
            for (int q = du; q <= Q; ++q) {
                const Vec<int32_t>& b = buckets[u_base + q];
                for (int i = 0; i < b.size(); ++i) u_labs.push_back(b[i]);
            }
            if (u_labs.empty()) continue;

            const NgCutLabel* ar_ptr = arena.data_;
            if (u_labs.size() > 1) {
                quicksort(u_labs.data_, 0, u_labs.size() - 1, [ar_ptr](int32_t a, int32_t b) {
                    return ar_ptr[a].rc_half < ar_ptr[b].rc_half;
                });
            }
            if (max_labels_per_bucket > 0 && u_labs.size() > 240) {
                hit_trunc_or_timeout = true;
                u_labs.resize(240);
            }

            const uint32_t u_S = (num_src_cuts > 0) ? (node_S_mask[u] & active_src_bits) : 0u;
            const uint32_t u_M_only = (num_src_cuts > 0) ? ((node_M_mask[u] & active_src_bits) & (~u_S)) : 0u;
            const double max_piv_disc = (u_S != 0u) ? sum_eta(u_S) : 0.0;

            const double best0 = ar_ptr[u_labs[0]].rc_half;
            if (2.0 * best0 - pi0 - max_piv_disc >= rc_threshold - 1e-9 &&
                2.0 * best0 - pi0 - max_piv_disc >= pass_min_ng_rc - 1e-9) {
                continue;
            }

            int pivot_elem_added = 0;
            int pivot_cyc_logged = 0;
            const int MAX_PIVOT_ELEM = 24;

            for (int i = 0; i < u_labs.size(); ++i) {
                if ((i & 31) == 0 && now_ms() >= deadline) {
                    hit_trunc_or_timeout = true;
                    break;
                }
                const NgCutLabel& Li = ar_ptr[u_labs[i]];
                double active_cut = (pivot_elem_added < MAX_PIVOT_ELEM) ? rc_threshold : pass_min_ng_rc;
                if (Li.rc_half + best0 - pi0 - max_piv_disc >= active_cut - 1e-9) break;

                for (int j = i; j < u_labs.size(); ++j) {
                    const NgCutLabel& Lj = ar_ptr[u_labs[j]];
                    active_cut = (pivot_elem_added < MAX_PIVOT_ELEM) ? rc_threshold : pass_min_ng_rc;
                    if (Li.rc_half + Lj.rc_half - pi0 - max_piv_disc >= active_cut - 1e-9) break;

                    if ((int)Li.load + (int)Lj.load - du > Q) continue;
                    if ((Li.mask & Lj.mask) != 0) continue;
                    if (Li.prev != 0 && Li.prev == Lj.prev) continue;

                    double rc_join = Li.rc_half + Lj.rc_half - pi0;
                    if (num_src_cuts > 0) {
                        uint32_t add_m = (Li.src_mask & Lj.src_mask) & u_M_only;
                        uint32_t sub_m = ((~Li.src_mask) & (~Lj.src_mask)) & u_S;
                        if (add_m) rc_join += sum_eta(add_m);
                        if (sub_m) rc_join -= sum_eta(sub_m);
                    }
                    if (rc_join >= active_cut - 1e-9) continue;

                    if (rc_join < pass_min_ng_rc) pass_min_ng_rc = rc_join;
                    if (pivot_elem_added >= MAX_PIVOT_ELEM) continue;

                    int flen = 0;
                    int32_t cur = u_labs[i];
                    while (cur >= 0 && flen < 516) {
                        fwd_buf[flen++] = (int)ar_ptr[cur].node;
                        cur = ar_ptr[cur].parent;
                    }
                    int slen = 0;
                    for (int t = flen - 1; t >= 0; --t) seq_buf[slen++] = fwd_buf[t];

                    cur = Lj.parent;
                    while (cur >= 0 && slen < 1024) {
                        seq_buf[slen++] = (int)ar_ptr[cur].node;
                        cur = ar_ptr[cur].parent;
                    }

                    ++cur_stamp;
                    if (cur_stamp == 0) {
                        seen_pos.assign(n_stride, 0);
                        cur_stamp = 1;
                    }
                    int cyc_start = -1, cyc_end = -1;
                    int ulen = 0;
                    int32_t uniq_load = 0;
                    for (int t = 0; t < slen; ++t) {
                        int nd = seq_buf[t];
                        uint32_t prev_tag = seen_pos[nd];
                        if ((prev_tag >> 11) == cur_stamp) {
                            if (cyc_start < 0) {
                                cyc_start = (int)(prev_tag & 2047u) - 1;
                                cyc_end = t;
                            }
                        } else {
                            seen_pos[nd] = (cur_stamp << 11) | (uint32_t)(t + 1);
                            if (ulen < 516) {
                                uniq_buf[ulen++] = nd;
                                uniq_load += dem[nd];
                            }
                        }
                    }

                    if (cyc_start < 0) {
                        // Elementary route: test both polished tour AND (if cuts active) original DP tour!
                        polish_rt.nodes.resize(slen);
                        for (int t = 0; t < slen; ++t) polish_rt.nodes[t] = seq_buf[t];
                        intra_route_polish(P, polish_rt);
                        add_elem_cut_route(polish_rt.nodes.data_, slen);
                        if (num_src_cuts > 0 || edge_dual_mu != nullptr) {
                            add_elem_cut_route(seq_buf, slen);
                        }
                        ++pivot_elem_added;
                    } else {
                        if (dng_it + 1 < dng_rounds && pivot_cyc_logged < 2 && cycles.size() < 256) {
                            int clen = cyc_end - cyc_start - 1;
                            if (clen >= 1 && clen <= 32) {
                                CycleRecord cr;
                                cr.rc = rc_join;
                                cr.rep_v = seq_buf[cyc_start];
                                cr.len = clen;
                                for (int t = 0; t < clen; ++t) cr.mids[t] = seq_buf[cyc_start + 1 + t];
                                cycles.push_back(cr);
                                ++pivot_cyc_logged;
                            }
                        }
                        if (ulen >= 2 && uniq_load <= Q) {
                            polish_rt.nodes.resize(ulen);
                            for (int t = 0; t < ulen; ++t) polish_rt.nodes[t] = uniq_buf[t];
                            intra_route_polish(P, polish_rt);
                            add_elem_cut_route(polish_rt.nodes.data_, ulen);
                        }
                    }
                }
            }
        }

        final_min_ng_rc = pass_min_ng_rc;
        final_exact = hit_trunc_or_timeout ? 0 : 1;

        if (dng_it + 1 >= dng_rounds || cycles.empty() || elem_entries.size() >= 160) break;
        if (cycles.size() > 1) {
            quicksort(cycles.data_, 0, cycles.size() - 1, [](const CycleRecord& a, const CycleRecord& b) {
                return a.rc < b.rc;
            });
        }
        int augmented = 0;
        int take_c = cycles.size() < 48 ? cycles.size() : 48;
        for (int ci = 0; ci < take_c; ++ci) {
            const CycleRecord& cr = cycles[ci];
            int rv = cr.rep_v;
            for (int t = 0; t < cr.len; ++t) {
                int mid = cr.mids[t];
                if (mid != rv && ng_bit_of[mid * n_stride + rv] < 0 && ng_cnt[mid] < MAX_NG) {
                    int slot = ng_cnt[mid];
                    ng_list[mid * MAX_NG + slot] = rv;
                    ng_bit_of[mid * n_stride + rv] = (int8_t)slot;
                    ng_cnt[mid] = slot + 1;
                    ++augmented;
                }
            }
        }
        if (augmented == 0) break;
    }

    if (out_min_ng_rc) *out_min_ng_rc = final_min_ng_rc;
    if (out_is_exact) *out_is_exact = final_exact;

    if (elem_entries.size() > 1) {
        quicksort(elem_entries.data_, 0, elem_entries.size() - 1, [](const ElemCutEntry& a, const ElemCutEntry& b) {
            return a.rc < b.rc;
        });
    }

    Vec<uint8_t> taken(elem_entries.size());
    taken.assign(elem_entries.size(), 0);
    Vec<int32_t> cust_cov(n_stride);
    cust_cov.assign(n_stride, 0);

    int exported = 0;
    int poff = 0;
    for (int pass = 0; pass < 2 && exported < max_pool_routes; ++pass) {
        for (int i = 0; i < elem_entries.size(); ++i) {
            if (taken[i]) continue;
            const ElemCutEntry& e = elem_entries[i];
            if (exported >= max_pool_routes) break;
            if (poff + e.len > max_pool_nodes) break;
            if (pass == 0) {
                bool helps_under = false;
                for (int k = 0; k < e.len; ++k) {
                    if (cust_cov[elem_nodes[e.offset + k]] < 5) {
                        helps_under = true;
                        break;
                    }
                }
                if (!helps_under) continue;
            }
            taken[i] = 1;
            out_pool_lens[exported] = e.len;
            out_pool_costs[exported] = e.cost;
            for (int k = 0; k < e.len; ++k) {
                int nd = elem_nodes[e.offset + k];
                out_pool_flat[poff + k] = nd;
                cust_cov[nd] += 1;
            }
            poff += e.len;
            ++exported;
        }
    }
    return exported;
}

// ========================= WAVE 7 (OP 7C): ALGEBRAIC MULTIGRID SWENDSEN-WANG QUOTIENT V-CYCLE ENGINE =========================
// Operates directly on N_c contracted 2-terminal super-nodes (each carrying head (hx, hy), tail (tx, ty),
// exact internal chain cost W_a, and summed demand D_a <= Q). Evaluates every super-node sequence with an
// O(m) exact dynamic program over all 2^m chain flip orientations (+a = fwd h->t, -a = rev t->h), guaranteeing
// ZERO Euclidean midpoint approximation error (every negative coarse delta is an exact fine-level improvement!).
int64_t clss_solve_quotient_vcycle(
    int n_super,
    int32_t Q,
    double depot_x,
    double depot_y,
    const double* hx,           // length n_super + 1 (1..n_super)
    const double* hy,
    const double* tx,
    const double* ty,
    const int64_t* int_cost,    // length n_super + 1 (1..n_super)
    const int32_t* dem,         // length n_super + 1 (1..n_super)
    const int32_t* init_flat,   // initial coarse routes (1..n_super, unsigned or signed)
    const int32_t* init_lens,
    int init_num_routes,
    int num_iters,
    int max_ms,
    int l_max,
    int c_bar,
    double temp_start,
    int max_vehicles,           // 0 = unconstrained, >0 = hard vehicle cap
    uint64_t seed,
    int32_t* out_flat,          // best signed super-node sequence (+a = fwd, -a = rev)
    int32_t* out_lens,
    int32_t* out_num_routes,
    int32_t* out_pool_flat,     // harvested coarse pool (signed +a / -a!)
    int32_t* out_pool_lens,
    int64_t* out_pool_costs,
    int32_t max_pool_routes,
    int32_t max_pool_nodes,
    int32_t* out_pool_count
) {
    using namespace clss;
    if (out_pool_count) *out_pool_count = 0;
    if (n_super <= 0 || init_num_routes <= 0 || n_super > 2500) return 0;

    int64_t t0_ms = now_ms();
    int64_t deadline = t0_ms + (max_ms > 0 ? (int64_t)max_ms : 60000LL);
    Rng rng(seed ^ 0x7C7C20261215ULL);

    const int S = n_super + 1;
    auto nint_d = [](double x1, double y1, double x2, double y2) -> int32_t {
        return (int32_t)(int64_t)(hypot(x1 - x2, y1 - y2) + 0.5);
    };

    // Precompute exact TSPLIB terminal-to-terminal distance tables (4 * S * S * 4 bytes; at S=500 -> 4 MB!)
    Vec<int32_t> d_0h(S), d_0t(S);
    Vec<int32_t> d_hh(S * S), d_ht(S * S), d_th(S * S), d_tt(S * S), d_lb(S * S);
    d_0h[0] = 0; d_0t[0] = 0;
    for (int a = 1; a <= n_super; ++a) {
        d_0h[a] = nint_d(depot_x, depot_y, hx[a], hy[a]);
        d_0t[a] = nint_d(depot_x, depot_y, tx[a], ty[a]);
    }
    for (int a = 1; a <= n_super; ++a) {
        for (int b = 1; b <= n_super; ++b) {
            if (a == b) {
                d_hh[a * S + b] = d_ht[a * S + b] = d_th[a * S + b] = d_tt[a * S + b] = d_lb[a * S + b] = 0;
                continue;
            }
            int32_t hh = nint_d(hx[a], hy[a], hx[b], hy[b]);
            int32_t ht = nint_d(hx[a], hy[a], tx[b], ty[b]);
            int32_t th = nint_d(tx[a], ty[a], hx[b], hy[b]);
            int32_t tt = nint_d(tx[a], ty[a], tx[b], ty[b]);
            d_hh[a * S + b] = hh;
            d_ht[a * S + b] = ht;
            d_th[a * S + b] = th;
            d_tt[a * S + b] = tt;
            int32_t m1 = hh < ht ? hh : ht;
            int32_t m2 = th < tt ? th : tt;
            d_lb[a * S + b] = m1 < m2 ? m1 : m2;
        }
    }

    // Build k_nn = min(44, n_super - 1) granular super-node neighbors ranked by d_lb
    const int k_nn = (n_super - 1) < 44 ? (n_super - 1) : 44;
    Vec<int32_t> nn(S * (k_nn > 0 ? k_nn : 1));
    struct NbPair { int v; int32_t d; };
    Vec<NbPair> tmp_nb;
    tmp_nb.reserve(n_super);
    for (int a = 1; a <= n_super && k_nn > 0; ++a) {
        tmp_nb.clear();
        for (int b = 1; b <= n_super; ++b) {
            if (b != a) tmp_nb.push_back({b, d_lb[a * S + b]});
        }
        if (tmp_nb.size() > 1) {
            quicksort(tmp_nb.data_, 0, tmp_nb.size() - 1, [](const NbPair& x, const NbPair& y) {
                return x.d < y.d;
            });
        }
        for (int k = 0; k < k_nn; ++k) nn[a * k_nn + k] = tmp_nb[k].v;
    }

    // Exact O(m) dynamic program optimizing all 2^m chain orientations simultaneously!
    // dirs[k] = 0 -> fwd (+nodes[k]: enter h, exit t); dirs[k] = 1 -> rev (-nodes[k]: enter t, exit h).
    Vec<uint8_t> dp_par0(n_super + 4), dp_par1(n_super + 4);
    auto eval_qroute = [&](const int* nodes, int len, uint8_t* out_dirs) -> int64_t {
        if (len <= 0) return 0;
        int a0 = nodes[0];
        int64_t c0 = (int64_t)d_0h[a0] + int_cost[a0];
        int64_t c1 = (int64_t)d_0t[a0] + int_cost[a0];
        for (int k = 1; k < len; ++k) {
            int u = nodes[k - 1];
            int v = nodes[k];
            int64_t wv = int_cost[v];
            // v fwd (enter at h_v): from u fwd (exit t_u -> d_th) or u rev (exit h_u -> d_hh)
            int64_t f_from0 = c0 + d_th[u * S + v];
            int64_t f_from1 = c1 + d_hh[u * S + v];
            int64_t nc0;
            if (f_from0 <= f_from1) { nc0 = f_from0 + wv; dp_par0[k] = 0; }
            else { nc0 = f_from1 + wv; dp_par0[k] = 1; }

            // v rev (enter at t_v): from u fwd (exit t_u -> d_tt) or u rev (exit h_u -> d_ht)
            int64_t r_from0 = c0 + d_tt[u * S + v];
            int64_t r_from1 = c1 + d_ht[u * S + v];
            int64_t nc1;
            if (r_from0 <= r_from1) { nc1 = r_from0 + wv; dp_par1[k] = 0; }
            else { nc1 = r_from1 + wv; dp_par1[k] = 1; }

            c0 = nc0;
            c1 = nc1;
        }
        int last = nodes[len - 1];
        int64_t tot0 = c0 + d_0t[last];
        int64_t tot1 = c1 + d_0h[last];
        uint8_t cur_d = (tot0 <= tot1) ? 0 : 1;
        int64_t best_tot = (tot0 <= tot1) ? tot0 : tot1;
        if (out_dirs) {
            for (int k = len - 1; k >= 1; --k) {
                out_dirs[k] = cur_d;
                cur_d = (cur_d == 0) ? dp_par0[k] : dp_par1[k];
            }
            out_dirs[0] = cur_d;
        }
        return best_tot;
    };

    // Helper: exact directed transition cost between signed super-nodes (0 = depot, +a = fwd, -a = rev)
    auto step_signed_d = [&](int su, int sv) -> int32_t {
        if (su == 0 && sv == 0) return 0;
        if (su == 0) {
            return (sv > 0) ? d_0h[sv] : d_0t[-sv];
        }
        if (sv == 0) {
            return (su > 0) ? d_0t[su] : d_0h[-su];
        }
        int u = su > 0 ? su : -su;
        int v = sv > 0 ? sv : -sv;
        if (su > 0) { // exit at t_u
            return (sv > 0) ? d_th[u * S + v] : d_tt[u * S + v];
        } else {      // exit at h_u
            return (sv > 0) ? d_hh[u * S + v] : d_ht[u * S + v];
        }
    };

    struct QRoute {
        Vec<int> nodes;      // 1..n_super
        Vec<uint8_t> dirs;   // 0 (+a) or 1 (-a)
        int32_t load = 0;
        int64_t cost = 0;
        inline int signed_at(int i) const { return dirs[i] == 0 ? nodes[i] : -nodes[i]; }
    };

    auto polish_qroute = [&](QRoute& rt) {
        int m = rt.nodes.size();
        rt.dirs.resize(m);
        if (m == 0) { rt.cost = 0; rt.load = 0; return; }
        rt.load = 0;
        for (int i = 0; i < m; ++i) rt.load += dem[rt.nodes[i]];
        rt.cost = eval_qroute(rt.nodes.data_, m, rt.dirs.data_);
        if (m == 1) return;

        Vec<int> cand_n(m);
        Vec<uint8_t> cand_d(m);
        bool imp = true;
        int guard = 0;
        while (imp && guard < 16) {
            imp = false;
            ++guard;
            // Super-node 2-opt (reversing segment [i..j] also flips orientations inside [i..j], then exact O(m) DP refines!)
            for (int i = 0; i < m - 1 && !imp; ++i) {
                int prev_s = (i == 0) ? 0 : rt.signed_at(i - 1);
                int first_s = rt.signed_at(i);
                for (int j = i + 1; j < m; ++j) {
                    int last_s = rt.signed_at(j);
                    int next_s = (j + 1 == m) ? 0 : rt.signed_at(j + 1);
                    // Quick signed-endpoint O(1) filter (reversing [i..j] flips last_s -> -last_s and first_s -> -first_s!)
                    int32_t old_b = step_signed_d(prev_s, first_s) + step_signed_d(last_s, next_s);
                    int32_t new_b = step_signed_d(prev_s, -last_s) + step_signed_d(-first_s, next_s);
                    if (new_b <= old_b + 25) {
                        for (int k = 0; k < i; ++k) cand_n[k] = rt.nodes[k];
                        for (int k = i; k <= j; ++k) cand_n[k] = rt.nodes[i + j - k];
                        for (int k = j + 1; k < m; ++k) cand_n[k] = rt.nodes[k];
                        int64_t nc = eval_qroute(cand_n.data_, m, cand_d.data_);
                        if (nc < rt.cost) {
                            for (int k = 0; k < m; ++k) { rt.nodes[k] = cand_n[k]; rt.dirs[k] = cand_d[k]; }
                            rt.cost = nc;
                            imp = true;
                            break;
                        }
                    }
                }
            }
            // Super-node Or-opt (len 1, 2)
            for (int sl = 1; sl <= 2 && !imp; ++sl) {
                if (m <= sl) continue;
                for (int i = 0; i <= m - sl && !imp; ++i) {
                    int prev_i = (i == 0) ? 0 : rt.signed_at(i - 1);
                    int fs = rt.signed_at(i);
                    int ls = rt.signed_at(i + sl - 1);
                    int next_i = (i + sl == m) ? 0 : rt.signed_at(i + sl);
                    int32_t rem_g = step_signed_d(prev_i, fs) + step_signed_d(ls, next_i) - step_signed_d(prev_i, next_i);
                    for (int j = -1; j < m; ++j) {
                        if (j >= i - 1 && j <= i + sl - 1) continue;
                        int u_s = (j < 0) ? 0 : rt.signed_at(j);
                        int v_s = (j + 1 == m) ? 0 : rt.signed_at(j + 1);
                        int32_t duv = step_signed_d(u_s, v_s);
                        int32_t df = step_signed_d(u_s, fs) + step_signed_d(ls, v_s) - duv - rem_g;
                        int32_t dr = step_signed_d(u_s, -ls) + step_signed_d(-fs, v_s) - duv - rem_g;
                        if (df < 18 || dr < 18) {
                            bool rev = (dr < df);
                            int seg[2];
                            for (int t = 0; t < sl; ++t) seg[t] = rev ? rt.nodes[i + sl - 1 - t] : rt.nodes[i + t];
                            int w = 0;
                            if (j == -1) { for (int t = 0; t < sl; ++t) cand_n[w++] = seg[t]; }
                            for (int k = 0; k < m; ++k) {
                                if (k >= i && k < i + sl) continue;
                                cand_n[w++] = rt.nodes[k];
                                if (k == j) { for (int t = 0; t < sl; ++t) cand_n[w++] = seg[t]; }
                            }
                            int64_t nc = eval_qroute(cand_n.data_, m, cand_d.data_);
                            if (nc < rt.cost) {
                                for (int k = 0; k < m; ++k) { rt.nodes[k] = cand_n[k]; rt.dirs[k] = cand_d[k]; }
                                rt.cost = nc;
                                imp = true;
                                break;
                            }
                        }
                    }
                }
            }
        }
    };

    // Zobrist pool over super-node sets (retaining minimum exact fine cost + signed orientation sequence)
    Vec<uint64_t> zob(S);
    Rng zr(seed ^ 0x1234FEDCBA987654ULL);
    for (int a = 1; a <= n_super; ++a) zob[a] = zr.next_u64();

    struct QPoolEntry {
        uint64_t hash;
        int64_t cost;
        int32_t len;
        int32_t offset;
    };
    const int HT_CAP = 131072;
    const int HT_MSK = HT_CAP - 1;
    Vec<int32_t> htab(HT_CAP);
    htab.assign(HT_CAP, -1);
    Vec<QPoolEntry> pentries;
    pentries.reserve(8192);
    Vec<int32_t> pnodes;
    pnodes.reserve(65536);

    auto add_qpool = [&](const QRoute& rt) {
        if (max_pool_routes <= 0 || rt.nodes.empty()) return;
        int len = rt.nodes.size();
        uint64_t h = (uint64_t)len * 0x9E3779B97F4A7C15ULL;
        for (int i = 0; i < len; ++i) h ^= zob[rt.nodes[i]];
        int slot = (int)(h & (uint64_t)HT_MSK);
        while (true) {
            int idx = htab[slot];
            if (idx == -1) {
                if (pentries.size() >= max_pool_routes || pnodes.size() + len > max_pool_nodes) return;
                QPoolEntry e;
                e.hash = h; e.cost = rt.cost; e.len = len; e.offset = pnodes.size();
                for (int i = 0; i < len; ++i) pnodes.push_back(rt.signed_at(i));
                htab[slot] = pentries.size();
                pentries.push_back(e);
                return;
            }
            QPoolEntry& ex = pentries[idx];
            if (ex.hash == h && ex.len == len) {
                if (rt.cost < ex.cost) {
                    ex.cost = rt.cost;
                    for (int i = 0; i < len; ++i) pnodes[ex.offset + i] = rt.signed_at(i);
                }
                return;
            }
            slot = (slot + 1) & HT_MSK;
        }
    };

    struct QSol {
        Vec<QRoute> routes;
        Vec<int32_t> r_of;
        Vec<int32_t> p_of;
        int64_t total_cost = 0;
    };

    auto sync_qsol = [&](QSol& qs) {
        int w = 0;
        for (int r = 0; r < qs.routes.size(); ++r) {
            if (!qs.routes[r].nodes.empty()) {
                if (w != r) qs.routes[w] = static_cast<QRoute&&>(qs.routes[r]);
                ++w;
            }
        }
        qs.routes.resize(w);
        qs.r_of.assign(S, -1);
        qs.p_of.assign(S, -1);
        qs.total_cost = 0;
        for (int r = 0; r < qs.routes.size(); ++r) {
            QRoute& rt = qs.routes[r];
            rt.load = 0;
            for (int i = 0; i < rt.nodes.size(); ++i) {
                int a = rt.nodes[i];
                rt.load += dem[a];
                qs.r_of[a] = r;
                qs.p_of[a] = i;
            }
            rt.dirs.resize(rt.nodes.size());
            rt.cost = eval_qroute(rt.nodes.data_, rt.nodes.size(), rt.dirs.data_);
            qs.total_cost += rt.cost;
        }
    };

    QSol best_qs;
    best_qs.routes.resize(init_num_routes);
    int ioff = 0;
    for (int r = 0; r < init_num_routes; ++r) {
        int ln = init_lens[r];
        best_qs.routes[r].nodes.resize(ln);
        for (int i = 0; i < ln; ++i) {
            int val = init_flat[ioff + i];
            best_qs.routes[r].nodes[i] = val > 0 ? val : -val;
        }
        ioff += ln;
        polish_qroute(best_qs.routes[r]);
    }
    sync_qsol(best_qs);
    for (int r = 0; r < best_qs.routes.size(); ++r) add_qpool(best_qs.routes[r]);

    // Granular Inter-Route Super-Node Local Search: Relocate(1), Swap(1,1), and CROSS(p,q) (0 <= p, q <= 4, fwd & rev)!
    auto q_local_search = [&](QSol& qs) {
        Vec<int32_t> pd1, pd2;
        Vec<int> n1_buf, n2_buf;
        Vec<uint8_t> d1_buf, d2_buf;
        Vec<uint8_t> pair_seen;
        for (int pass = 0; pass < 6; ++pass) {
            bool imp = false;
            int R = qs.routes.size();
            pair_seen.assign(R * R, 0);
            for (int u = 1; u <= n_super && k_nn > 0; ++u) {
                int r1_id = qs.r_of[u];
                if (r1_id < 0) continue;
                int k_chk = k_nn < 16 ? k_nn : 16;
                for (int k = 0; k < k_chk; ++k) {
                    int v = nn[u * k_nn + k];
                    int r2_id = qs.r_of[v];
                    if (r2_id < 0 || r2_id == r1_id) continue;
                    int a_r = r1_id < r2_id ? r1_id : r2_id;
                    int b_r = r1_id < r2_id ? r2_id : r1_id;
                    if (pair_seen[a_r * R + b_r]) continue;
                    pair_seen[a_r * R + b_r] = 1;

                    QRoute& r1 = qs.routes[a_r];
                    QRoute& r2 = qs.routes[b_r];
                    int m1 = r1.nodes.size();
                    int m2 = r2.nodes.size();
                    if (m1 == 0 || m2 == 0) continue;

                    pd1.resize(m1 + 1); pd1[0] = 0;
                    for (int i = 0; i < m1; ++i) pd1[i + 1] = pd1[i] + dem[r1.nodes[i]];
                    pd2.resize(m2 + 1); pd2[0] = 0;
                    for (int j = 0; j < m2; ++j) pd2[j + 1] = pd2[j] + dem[r2.nodes[j]];

                    const int PMAX = 4;
                    int32_t best_approx = 12; // allow slightly positive signed filter so chain-flip DP catches exact savings!
                    int bi = -1, bp = 0, bj = -1, bq = 0;
                    bool brev1 = false, brev2 = false;

                    for (int i = 0; i <= m1; ++i) {
                        int phi = (m1 - i) < PMAX ? (m1 - i) : PMAX;
                        for (int pl = 0; pl <= phi; ++pl) {
                            int32_t ds1 = pd1[i + pl] - pd1[i];
                            int prev1 = (i == 0) ? 0 : r1.signed_at(i - 1);
                            int next1 = (i + pl == m1) ? 0 : r1.signed_at(i + pl);
                            int f1 = (pl > 0) ? r1.signed_at(i) : 0;
                            int l1 = (pl > 0) ? r1.signed_at(i + pl - 1) : 0;
                            int32_t old1 = (pl == 0) ? step_signed_d(prev1, next1) : (step_signed_d(prev1, f1) + step_signed_d(l1, next1));

                            for (int j = 0; j <= m2; ++j) {
                                int qhi = (m2 - j) < PMAX ? (m2 - j) : PMAX;
                                for (int ql = 0; ql <= qhi; ++ql) {
                                    if (pl == 0 && ql == 0) continue;
                                    if (pl == m1 && ql == m2) continue;
                                    int32_t ds2 = pd2[j + ql] - pd2[j];
                                    if (r1.load - ds1 + ds2 > Q) continue;
                                    if (r2.load - ds2 + ds1 > Q) continue;

                                    int prev2 = (j == 0) ? 0 : r2.signed_at(j - 1);
                                    int next2 = (j + ql == m2) ? 0 : r2.signed_at(j + ql);
                                    int f2 = (ql > 0) ? r2.signed_at(j) : 0;
                                    int l2 = (ql > 0) ? r2.signed_at(j + ql - 1) : 0;
                                    int32_t old2 = (ql == 0) ? step_signed_d(prev2, next2) : (step_signed_d(prev2, f2) + step_signed_d(l2, next2));

                                    int32_t nw1; bool rv2 = false;
                                    if (ql == 0) nw1 = step_signed_d(prev1, next1);
                                    else {
                                        nw1 = step_signed_d(prev1, f2) + step_signed_d(l2, next1);
                                        int32_t rc = step_signed_d(prev1, -l2) + step_signed_d(-f2, next1);
                                        if (rc < nw1) { nw1 = rc; rv2 = true; }
                                    }
                                    int32_t nw2; bool rv1 = false;
                                    if (pl == 0) nw2 = step_signed_d(prev2, next2);
                                    else {
                                        nw2 = step_signed_d(prev2, f1) + step_signed_d(l1, next2);
                                        int32_t rc = step_signed_d(prev2, -l1) + step_signed_d(-f1, next2);
                                        if (rc < nw2) { nw2 = rc; rv1 = true; }
                                    }
                                    int32_t d_app = (nw1 + nw2) - (old1 + old2);
                                    if (d_app < best_approx) {
                                        best_approx = d_app;
                                        bi = i; bp = pl; bj = j; bq = ql;
                                        brev1 = rv1; brev2 = rv2;
                                    }
                                }
                            }
                        }
                    }

                    if (bi >= 0) {
                        n1_buf.clear(); n2_buf.clear();
                        for (int t = 0; t < bi; ++t) n1_buf.push_back(r1.nodes[t]);
                        if (!brev2) { for (int t = 0; t < bq; ++t) n1_buf.push_back(r2.nodes[bj + t]); }
                        else { for (int t = bq - 1; t >= 0; --t) n1_buf.push_back(r2.nodes[bj + t]); }
                        for (int t = bi + bp; t < m1; ++t) n1_buf.push_back(r1.nodes[t]);

                        for (int t = 0; t < bj; ++t) n2_buf.push_back(r2.nodes[t]);
                        if (!brev1) { for (int t = 0; t < bp; ++t) n2_buf.push_back(r1.nodes[bi + t]); }
                        else { for (int t = bp - 1; t >= 0; --t) n2_buf.push_back(r1.nodes[bi + t]); }
                        for (int t = bj + bq; t < m2; ++t) n2_buf.push_back(r2.nodes[t]);

                        d1_buf.resize(n1_buf.size());
                        d2_buf.resize(n2_buf.size());
                        int64_t nc1 = eval_qroute(n1_buf.data_, n1_buf.size(), d1_buf.data_);
                        int64_t nc2 = eval_qroute(n2_buf.data_, n2_buf.size(), d2_buf.data_);
                        if (nc1 + nc2 < r1.cost + r2.cost) {
                            r1.nodes = static_cast<Vec<int>&&>(n1_buf);
                            r2.nodes = static_cast<Vec<int>&&>(n2_buf);
                            polish_qroute(r1);
                            polish_qroute(r2);
                            sync_qsol(qs);
                            R = qs.routes.size();
                            pair_seen.assign(R * R, 0);
                            imp = true;
                            break;
                        }
                    }
                }
            }
            // Also try 2-opt* tail exchange across granular neighbor pairs!
            for (int u = 1; u <= n_super && k_nn > 0 && !imp; ++u) {
                int r1_id = qs.r_of[u];
                if (r1_id < 0) continue;
                int p1 = qs.p_of[u];
                for (int k = 0; k < (k_nn < 10 ? k_nn : 10); ++k) {
                    int v = nn[u * k_nn + k];
                    int r2_id = qs.r_of[v];
                    if (r2_id < 0 || r2_id <= r1_id) continue;
                    int p2 = qs.p_of[v];
                    QRoute& r1 = qs.routes[r1_id];
                    QRoute& r2 = qs.routes[r2_id];
                    int m1 = r1.nodes.size();
                    int m2 = r2.nodes.size();
                    // Split after p1 in r1 and after p2 in r2 (both same-dir and rev-tail)
                    int32_t ld1_pre = 0, ld2_pre = 0;
                    for (int t = 0; t <= p1; ++t) ld1_pre += dem[r1.nodes[t]];
                    for (int t = 0; t <= p2; ++t) ld2_pre += dem[r2.nodes[t]];
                    int32_t ld1_suf = r1.load - ld1_pre;
                    int32_t ld2_suf = r2.load - ld2_pre;

                    if (ld1_pre + ld2_suf <= Q && ld2_pre + ld1_suf <= Q) {
                        n1_buf.clear(); n2_buf.clear();
                        for (int t = 0; t <= p1; ++t) n1_buf.push_back(r1.nodes[t]);
                        for (int t = p2 + 1; t < m2; ++t) n1_buf.push_back(r2.nodes[t]);
                        for (int t = 0; t <= p2; ++t) n2_buf.push_back(r2.nodes[t]);
                        for (int t = p1 + 1; t < m1; ++t) n2_buf.push_back(r1.nodes[t]);
                        int64_t nc1 = eval_qroute(n1_buf.data_, n1_buf.size(), nullptr);
                        int64_t nc2 = eval_qroute(n2_buf.data_, n2_buf.size(), nullptr);
                        if (nc1 + nc2 < r1.cost + r2.cost) {
                            r1.nodes = static_cast<Vec<int>&&>(n1_buf);
                            r2.nodes = static_cast<Vec<int>&&>(n2_buf);
                            polish_qroute(r1);
                            polish_qroute(r2);
                            sync_qsol(qs);
                            imp = true;
                            break;
                        }
                    }
                    if (ld1_pre + ld2_pre <= Q && ld1_suf + ld2_suf <= Q && (p1 + 1 < m1 || p2 + 1 < m2)) {
                        n1_buf.clear(); n2_buf.clear();
                        for (int t = 0; t <= p1; ++t) n1_buf.push_back(r1.nodes[t]);
                        for (int t = p2; t >= 0; --t) n1_buf.push_back(r2.nodes[t]);
                        for (int t = m1 - 1; t > p1; --t) n2_buf.push_back(r1.nodes[t]);
                        for (int t = p2 + 1; t < m2; ++t) n2_buf.push_back(r2.nodes[t]);
                        int64_t nc1 = eval_qroute(n1_buf.data_, n1_buf.size(), nullptr);
                        int64_t nc2 = eval_qroute(n2_buf.data_, n2_buf.size(), nullptr);
                        if (nc1 + nc2 < r1.cost + r2.cost) {
                            r1.nodes = static_cast<Vec<int>&&>(n1_buf);
                            r2.nodes = static_cast<Vec<int>&&>(n2_buf);
                            polish_qroute(r1);
                            polish_qroute(r2);
                            sync_qsol(qs);
                            imp = true;
                            break;
                        }
                    }
                }
            }
            if (!imp) break;
        }
    };

    q_local_search(best_qs);
    for (int r = 0; r < best_qs.routes.size(); ++r) add_qpool(best_qs.routes[r]);

    QSol cur_qs = best_qs;
    int stag = 0;
    Vec<uint8_t> rem_mask(S);
    Vec<uint8_t> r_ruined;
    Vec<int> absent;

    if (l_max < 2) l_max = 2;
    if (c_bar < 4) c_bar = 4;

    for (int it = 0; it < num_iters; ++it) {
        if ((it & 7) == 0 && now_ms() >= deadline) break;
        double tf = (max_ms > 0) ? ((double)(now_ms() - t0_ms) / (double)max_ms) : 0.0;
        double inf = (num_iters > 1) ? ((double)it / (double)(num_iters - 1)) : 1.0;
        double prog = tf > inf ? tf : inf;
        if (prog > 1.0) prog = 1.0;
        double temp = temp_start * (1.0 - prog);
        if (temp < 0.5) temp = 0.5;

        QSol cand = cur_qs;
        int R = cand.routes.size();
        if (R <= 1) break;

        rem_mask.assign(S, 0);
        r_ruined.assign(R, 0);
        absent.clear();

        int cb_use = (it % 5 == 0) ? (c_bar + c_bar / 2) : c_bar;
        if (cb_use > n_super - 1) cb_use = n_super - 1;
        int seed_a = rng.randint(1, n_super);
        int k_s = rng.randint(2, R < 8 ? R : 8);
        int picked = 0;

        for (int st = -1; st < k_nn && picked < k_s && absent.size() < cb_use; ++st) {
            int a = (st < 0) ? seed_a : nn[seed_a * k_nn + st];
            if (a < 1 || a > n_super || rem_mask[a]) continue;
            int rp = cand.r_of[a];
            if (rp < 0 || r_ruined[rp]) continue;
            r_ruined[rp] = 1;
            ++picked;
            QRoute& rt = cand.routes[rp];
            int rlen = rt.nodes.size();
            if (rlen == 0) continue;
            int lt = rng.randint(1, rlen < l_max ? rlen : l_max);
            int pa = cand.p_of[a];
            int lo = pa - lt + 1 < 0 ? 0 : pa - lt + 1;
            int hi = pa + lt > rlen ? rlen - lt : pa;
            if (hi < lo) hi = lo;
            int start = rng.randint(lo, hi);
            Vec<int> kept;
            kept.reserve(rlen);
            for (int i = 0; i < rlen; ++i) {
                if (i >= start && i < start + lt && absent.size() < cb_use) {
                    rem_mask[rt.nodes[i]] = 1;
                    absent.push_back(rt.nodes[i]);
                } else {
                    kept.push_back(rt.nodes[i]);
                }
            }
            rt.nodes = static_cast<Vec<int>&&>(kept);
        }
        sync_qsol(cand);
        if (absent.empty()) continue;

        rng.shuffle(absent.data_, absent.size());
        if (it % 2 == 0 && absent.size() > 1) {
            quicksort(absent.data_, 0, absent.size() - 1, [&](int a, int b) {
                return dem[a] > dem[b];
            });
        }

        bool ok_ins = true;
        double blink = (it % 4 == 0) ? 0.0 : 0.04;
        int v_cap = (max_vehicles > 0) ? max_vehicles : (best_qs.routes.size() + 1);

        for (int ai = 0; ai < absent.size(); ++ai) {
            int u = absent[ai];
            int32_t du = dem[u];
            int br = -1, bpos = -1, bdir = 0;
            int64_t bd = 0x3FFFFFFFFFFFFFFFLL;

            for (int r = 0; r < cand.routes.size(); ++r) {
                const QRoute& rt = cand.routes[r];
                if (rt.load + du > Q) continue;
                int sz = rt.nodes.size();
                for (int p = 0; p <= sz; ++p) {
                    if (blink > 0.0 && rng.uniform() < blink) continue;
                    int prev_s = (p == 0) ? 0 : rt.signed_at(p - 1);
                    int next_s = (p == sz) ? 0 : rt.signed_at(p);
                    int32_t base_e = step_signed_d(prev_s, next_s);
                    int64_t df = (int64_t)step_signed_d(prev_s, u) + step_signed_d(u, next_s) - base_e + int_cost[u];
                    if (df < bd) { bd = df; br = r; bpos = p; bdir = 0; }
                    int64_t dr = (int64_t)step_signed_d(prev_s, -u) + step_signed_d(-u, next_s) - base_e + int_cost[u];
                    if (dr < bd) { bd = dr; br = r; bpos = p; bdir = 1; }
                }
            }
            if (br == -1 && blink > 0.0) {
                for (int r = 0; r < cand.routes.size(); ++r) {
                    const QRoute& rt = cand.routes[r];
                    if (rt.load + du > Q) continue;
                    int sz = rt.nodes.size();
                    for (int p = 0; p <= sz; ++p) {
                        int prev_s = (p == 0) ? 0 : rt.signed_at(p - 1);
                        int next_s = (p == sz) ? 0 : rt.signed_at(p);
                        int32_t base_e = step_signed_d(prev_s, next_s);
                        int64_t df = (int64_t)step_signed_d(prev_s, u) + step_signed_d(u, next_s) - base_e + int_cost[u];
                        if (df < bd) { bd = df; br = r; bpos = p; bdir = 0; }
                        int64_t dr = (int64_t)step_signed_d(prev_s, -u) + step_signed_d(-u, next_s) - base_e + int_cost[u];
                        if (dr < bd) { bd = dr; br = r; bpos = p; bdir = 1; }
                    }
                }
            }
            if (br == -1) {
                if (cand.routes.size() < v_cap && du <= Q) {
                    QRoute nr;
                    nr.nodes.push_back(u);
                    nr.dirs.push_back(0);
                    nr.load = du;
                    nr.cost = eval_qroute(nr.nodes.data_, 1, nr.dirs.data_);
                    cand.routes.push_back(static_cast<QRoute&&>(nr));
                    continue;
                } else {
                    ok_ins = false;
                    break;
                }
            }
            QRoute& rt = cand.routes[br];
            int sz = rt.nodes.size();
            rt.nodes.push_back(0);
            rt.dirs.push_back(0);
            for (int t = sz; t > bpos; --t) {
                rt.nodes[t] = rt.nodes[t - 1];
                rt.dirs[t] = rt.dirs[t - 1];
            }
            rt.nodes[bpos] = u;
            rt.dirs[bpos] = (uint8_t)bdir;
            rt.load += du;
        }
        if (!ok_ins) continue;

        for (int r = 0; r < cand.routes.size(); ++r) polish_qroute(cand.routes[r]);
        sync_qsol(cand);
        q_local_search(cand);

        if (max_vehicles > 0 && cand.routes.size() > max_vehicles) continue;

        if (cand.total_cost <= best_qs.total_cost + (int64_t)(temp * 4.5 + 90.0)) {
            for (int r = 0; r < cand.routes.size(); ++r) add_qpool(cand.routes[r]);
        }
        if (cand.total_cost < best_qs.total_cost) {
            best_qs = cand;
            cur_qs = static_cast<QSol&&>(cand);
            stag = 0;
        } else {
            int64_t diff = cand.total_cost - cur_qs.total_cost;
            bool acc = (diff <= 0);
            if (!acc && temp > 0.0) {
                double u = rng.uniform();
                if (u > 1e-12 && (double)diff < -temp * log(u)) acc = true;
            }
            if (acc) cur_qs = static_cast<QSol&&>(cand);
            ++stag;
            if (stag > 90 && stag % 90 == 0) cur_qs = best_qs;
        }
    }

    sync_qsol(best_qs);
    if (out_num_routes) *out_num_routes = best_qs.routes.size();
    int off = 0;
    for (int r = 0; r < best_qs.routes.size(); ++r) {
        const QRoute& rt = best_qs.routes[r];
        out_lens[r] = rt.nodes.size();
        for (int i = 0; i < rt.nodes.size(); ++i) out_flat[off + i] = rt.signed_at(i);
        off += rt.nodes.size();
    }

    int exported = 0;
    int poff = 0;
    for (int i = 0; i < pentries.size(); ++i) {
        const QPoolEntry& e = pentries[i];
        if (exported >= max_pool_routes || poff + e.len > max_pool_nodes) break;
        out_pool_lens[exported] = e.len;
        out_pool_costs[exported] = e.cost;
        for (int k = 0; k < e.len; ++k) out_pool_flat[poff + k] = pnodes[e.offset + k];
        poff += e.len;
        ++exported;
    }
    if (out_pool_count) *out_pool_count = exported;
    return best_qs.total_cost;
}

} // extern "C"
