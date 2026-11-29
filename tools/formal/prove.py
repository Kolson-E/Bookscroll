"""Formal checks of Bookscroll invariants with the Z3 solver.

Each check states the Swift code's logic as formulas and asks Z3 for an input that breaks
the invariant. "PROVED" means no such input exists (for all integers or reals, not a
sample). "COUNTEREXAMPLE" prints one.

Run: pip install z3-solver && python3 tools/formal/prove.py
"""
import sys
from z3 import (And, Array, ArraySort, BoolSort, Bools, ForAll, If, Implies, Int, Ints, IntSort,
                Not, Or, Real, Reals, Select, Solver, Store, sat, unsat, RealVal)

results = []


def check(name, hypotheses, claim, expect_counterexample=False):
    s = Solver()
    s.set("timeout", 60_000)
    s.add(*hypotheses)
    s.add(Not(claim))
    r = s.check()
    if r == unsat:
        verdict = "PROVED"
    elif r == sat:
        verdict = "COUNTEREXAMPLE"
    else:
        verdict = "UNKNOWN"
    ok = (verdict == "COUNTEREXAMPLE") if expect_counterexample else (verdict == "PROVED")
    print(f"{'ok ' if ok else 'BAD'} {verdict:15} {name}")
    if r == sat:
        m = s.model()
        print("      " + ", ".join(f"{d.name()}={m[d]}" for d in sorted(m.decls(), key=lambda d: d.name()) if d.arity() == 0))
    results.append(ok)


# 1. SegmentLocator.index(containing:starts:) — binary search, Segmenter.swift.
#    Loop invariant: 0 <= low <= high < n, starts[low] <= offset, and high == n-1 or
#    starts[high+1] > offset. It holds at entry, each step keeps it, the range shrinks, and at
#    exit (low == high) with strictly increasing starts, low is the last start <= offset.
S = Array("starts", IntSort(), IntSort())
n, offset, low, high = Ints("n offset low high")
inv = lambda lo, hi: And(0 <= lo, lo <= hi, hi < n, Select(S, lo) <= offset,
                         Or(hi == n - 1, Select(S, hi + 1) > offset))
check("locator: invariant holds at loop entry",
      [n >= 1, offset > Select(S, 0)], inv(0, n - 1))
mid = (low + high + 1) / 2
low2 = If(Select(S, mid) <= offset, mid, low)
high2 = If(Select(S, mid) <= offset, high, mid - 1)
check("locator: each step keeps the invariant and shrinks the range",
      [inv(low, high), low < high],
      And(inv(low2, high2), high2 - low2 < high - low))
i, j = Ints("i j")
increasing = ForAll([i, j], Implies(And(0 <= i, i < j, j < n), Select(S, i) < Select(S, j)))
check("locator: at exit the result is the last start at or before the offset",
      [inv(low, high), low == high, increasing],
      ForAll([j], Implies(And(low < j, j < n), Select(S, j) > offset)))

# 2. ScrollChromeMotion.settle(toward:dt:) — ScrollChrome.swift. Critically damped spring:
#    next = (D + c t) e^(-r t), c = v + r D, D = hidden - goal. e^(-r t) is modelled by d with
#    0 < d <= 1 and d (1 + r t) <= 1 (true because e^x >= 1 + x). A crossing is clamped to 0.
D, v, t, d, goal, F, h = Reals("D v t d goal F h")
r = RealVal(20)
tau = r * t
c = v + r * D
raw = (D + c * t) * d
nxt = If(raw * D < 0, 0, raw)
vel = If(raw * D < 0, 0, (c - r * (D + c * t)) * d)
spring = [t >= 0, t <= RealVal("0.1"), d > 0, d <= 1, d * (1 + tau) <= 1,
          F >= 1, goal >= 0, goal <= F, h >= 0, h <= F, D == h - goal,
          Or(D > RealVal("0.5"), D < RealVal("-0.5"))]  # within half a point it snaps to the goal
check("bars: an ease with its speed toward the goal stays between the bars' ends",
      spring + [v * D <= 0], And(goal + nxt >= 0, goal + nxt <= F))
check("bars: an ease never passes its goal",
      spring, nxt * D >= 0)
check("bars: an ease keeps its speed toward the goal (so the bound above holds each frame)",
      spring + [v * D <= 0], vel * (-D) >= 0)
check("bars, before the fix: a speed away from the goal (target changed mid-ease) leaves the range",
      spring + [v * D > 0], And(goal + nxt >= 0, goal + nxt <= F), expect_counterexample=True)
# The fix: settle drops a speed that points away from the goal.
v_fixed = If(v * D > 0, 0, v)
c_f = v_fixed + r * D
raw_f = (D + c_f * t) * d
nxt_f = If(raw_f * D < 0, 0, raw_f)
check("bars, after the fix: any speed, any target change, the bars stay in range",
      spring, And(goal + nxt_f >= 0, goal + nxt_f <= F))

# 3. BookImageStore.isDecoration(width:height:) — BookImageStore.swift.
def decoration(w, hgt):
    longest = If(w >= hgt, w, hgt)
    shortest = If(w >= hgt, hgt, w)
    return Or(longest < 24, shortest < 8, And(shortest < 24, longest >= shortest * 12))
w, ht, k = Ints("w h k")
check("pictures: the rule is the same for width and height swapped",
      [w >= 0, ht >= 0], decoration(w, ht) == decoration(ht, w))
check("pictures: a kept picture scaled up by any whole factor stays kept",
      [w >= 0, ht >= 0, k >= 1, Not(decoration(w, ht))], Not(decoration(k * w, k * ht)))
check("pictures: both sides 24 or more is always kept",
      [w >= 24, ht >= 24], Not(decoration(w, ht)))

# 4. ReadingStats.record — ReadingStats.swift. Every accepted step adds its characters once,
#    as read or as skimmed, and timed characters never exceed read ones.
ch, given, secs = Ints("characters readCharacters seconds")
read = If(given < 0, 0, If(given > ch, ch, given))
timed = If(secs > 0, read, 0)
check("stats: a step adds read + skimmed = its characters, timed <= read",
      [ch >= 1, ch <= 20_000],
      And(read >= 0, read <= ch, read + (ch - read) == ch, timed <= read, timed >= 0))

# 5. PostSplitter.parts — PostSplitter.swift. Greedy packing of units of at most `limit`
#    words: the open part never exceeds the limit, a closed part has at least one word, and
#    a part opened at a cut starts with at least one word.
limit, pw, u = Ints("limit partWords unitWords")
cut = And(pw > 0, pw + u > limit)
pw2 = If(cut, 0, pw) + u
check("word limit: the open part never goes over the limit",
      [limit >= 1, pw >= 0, pw <= limit, u >= 0, u <= limit], pw2 <= limit)
check("word limit: a part closed at a cut has a word, and so does the next part",
      [limit >= 1, pw >= 0, pw <= limit, u >= 0, u <= limit, cut], And(pw >= 1, u >= 1))

# 6. PassageChunker.chunk — Segmenter.swift. State (words, units in the open chunk).
#    Invariant: an empty chunk has 0 words; otherwise words <= 130 or the chunk is one unit.
words, count, uw = Ints("words units unit")
other_cut = Bools("chapterChange")[0]
chunk_inv = lambda wd, cn: And(cn >= 0, wd >= 0, Implies(cn == 0, wd == 0), Implies(cn >= 1, Or(wd <= 130, cn == 1)))
cut2 = And(count > 0, Or(other_cut, words + uw > 130))
w_after = If(cut2, 0, words) + uw
c_after = If(cut2, 0, count) + 1
check("passages: a passage is at most 130 words unless it is one sentence",
      [chunk_inv(words, count), uw >= 0], chunk_inv(w_after, c_after))

# 7. FeedViewModel — the dwell-lag fix. Positions are kept in `pendingPositions` and written
#    when the feed stops. For any 5 scroll steps (any books, any offsets), each step sees the
#    same previous position as when every step was written at once, and the library ends the
#    same.
steps = 5
Pos = ArraySort(IntSort(), IntSort())
store0 = Array("library", IntSort(), IntSort())
books = Ints(" ".join(f"b{s}" for s in range(steps)))
offs = Ints(" ".join(f"o{s}" for s in range(steps)))
imm, pend, has = store0, Array("pending0", IntSort(), IntSort()), Array("has0", IntSort(), BoolSort())
hyp = [ForAll([i], Not(Select(has, i)))]
same_before = []
for s in range(steps):
    before_now = Select(imm, books[s])
    before_later = If(Select(has, books[s]), Select(pend, books[s]), Select(store0, books[s]))
    same_before.append(before_now == before_later)
    imm = Store(imm, books[s], offs[s])
    pend = Store(pend, books[s], offs[s])
    has = Store(has, books[s], True)
x = Int("x")
check("feed: deferred writes see the same positions and leave the same library",
      hyp, And(And(*same_before), ForAll([x], Select(imm, x) == If(Select(has, x), Select(pend, x), Select(store0, x)))))

print(f"\n{sum(results)}/{len(results)} checks as expected")
sys.exit(0 if all(results) else 1)
