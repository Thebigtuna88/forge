# Decision: a control's late result may be lost to the clean-up's KILL reserve, for FRG-26 stage 1 only

- **Date:** 2026-12-16
- **Decided by:** owner (Thebigtuna88), after review-lens round 114
- **Status:** accepted as a known limit, in the scope below only; answers review-lens round 114's code C1 =
  security SEC-1 for that scope
- **Owner's words:** "Keep the 8-second reserve. I explicitly accept the conservative loss of a late result for
  this stage 1 sequence: cleanup remains INCOMPLETE and tokens NOT confirmed."

## The limit

The clean-up gives a control it found running until the clean-up's cap to report
(`tests/permissions/github-throwaway.sh`, control_end). Since round 127g, CONTROL_KILL_WAIT (8 s) of that cap is
kept for the control's end after its KILL, so the KILL is asked about 8 s before the cap instead of at it. The
post-KILL wait stays inside the cap: nothing is added to the accepted bound.

A control that would have reported inside those last 8 s is stopped outright instead, and its report is lost.
The run then says so: no result, the control's token NOT confirmed revoked, the clean-up INCOMPLETE. It is never
reported as confirmed. Such a token may work until it expires, within an hour of its issue.

## What is shown, and what is not

Tests (round 128) show each side of the boundary with a stand-in keeper and a cap 14 s ahead: a report due 2 s
in is the result (CLEANUP DONE); a report due 10 s in, inside the cap but after the KILL is asked, is lost
(CLEANUP INCOMPLETE, NOT confirmed). Against acf6d0f's script, which had no reserve, the second report is read.

Not shown: when real controls finish. Two timings in tests are no proof that every control reports before the
reserve begins. SECONDS and read's limit are whole seconds, so the boundary is about 8 s, not exact.

## Scope

Covered: the FRG-26 stage 1 sequence's runs of `tests/permissions/github-throwaway.sh`.

Not covered: FORGE itself, the broker, 5:00 and any later stage. Extending this needs a separate decision. It
accepts none of the other open limits (descendants after a KILL, same-user tampering, a token on disk, the run's
request time-outs that signal by number, the write-note reads, the folder swap).

## Why accepted

The loss fails closed: the run never claims a token it did not see confirmed revoked. Keeping the post-KILL wait
inside the cap keeps the clean-up's accepted bound.
