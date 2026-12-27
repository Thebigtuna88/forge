# Decision: a control's late result may be lost to the clean-up's KILL reserve, for FRG-26 stage 1 only

- **Date:** 2026-12-16
- **Decided by:** owner (Thebigtuna88), after review-lens round 114
- **Status:** accepted as a known limit, in the scope below only; answers review-lens round 114's code C1 =
  security SEC-1 for that scope. Wording corrected after review-lens round 115's security SEC-2 (a KILL
  requested is not an end seen), and after review-lens round 116 (a report needs the keeper's pipe read to its
  end; what its test shows); the accepted trade-off is unchanged.
- **No longer applies (2026-12-17, round 132):** the owner approved option B's approach 1
  (work/FRG-26-permissions-isolation/option-b-proposal.md): A9's and E1's controls are ordinary requests in
  the step's own shell (control_request), with no control process, keeper or KILL reserve. A control's token
  is the run's own and is settled by the clean-up like any other, so there is no late result for the reserve
  to lose. This record is kept as the decision that was in force for rounds 128-131; nothing in it is
  accepted for anything else.
- **Owner's words:** "Keep the 8-second reserve. I explicitly accept the conservative loss of a late result for
  this stage 1 sequence: cleanup remains INCOMPLETE and tokens NOT confirmed."

## The limit

The clean-up gives a control it found running until the clean-up's cap to report
(`tests/permissions/github-throwaway.sh`, control_end). Since round 127g, CONTROL_KILL_WAIT (8 s) of that cap is
kept for the control's end after the KILL request, so that request is made about 8 s before the cap instead of
at it. The wait after the request stays inside the cap: nothing is added to the accepted bound. Since round 130,
a report counts only once the keeper's pipe has been read to its end, so the request is made whenever that end
has not been read by the reserve, even if a status line came.

The run only requests the KILL, from the control's keeper. It does not end the control itself, and the request
does not confirm that the control ended: its keeper may send the KILL late or not at all, and the control's end
may never be seen. A report can still arrive during the bounded wait after the request, and is then judged as
any other.

What is accepted: a control that would have reported within those last 8 s may lose its report, because the
KILL request came first. When no whole report, with the pipe's end, arrives by the cap, the run says so: no
result, the control's token NOT confirmed revoked, the clean-up INCOMPLETE, and, if no whole, valid end line was
seen, that it may still be running.
It is never reported as confirmed. Such a token may work until it expires, within an hour of its issue.

## What is shown, and what is not

Tests (round 128) show each side of the boundary with a stand-in keeper and a cap 14 s ahead: a report due 2 s
in is the result (CLEANUP DONE); a report due 10 s in, inside the cap but after the KILL request, is lost
(CLEANUP INCOMPLETE, NOT confirmed). Against acf6d0f's script, which had no reserve, the second report is read.
A test without timing (round 129) pins the calculation: CONTROL_KILL_WAIT is 8; the reads before the request
end 8 s before the cap; the wait after it ends 8 s after the request, never past the cap. Since round 130 the
same test runs control_end itself, with stand-ins for its clock readings, the date, its two waits, its request
and any other read: for a cap 20 s ahead it gives exactly one wait to 8 s before the cap, then (the pipe's end
not read) the KILL request and one wait to 8 s after the request's reading, never past the cap; with the end
read in the first wait, no request and no second wait; with a cap 5 s ahead, a first wait whose deadline has
already passed, then the request and a wait to the cap. Nothing else is asked.

Not shown: when real controls finish. Two timings in tests are no proof that every control reports before the
reserve begins. SECONDS and read's limit are whole seconds, so the boundary is about 8 s, not exact. The
round 130 test replaces control_until with a stand-in: that the real waits end by their deadlines is shown, with
a stand-in keeper and real timing, by the round 127g clean-up tests (lines never extend the clean-up's wait;
control_end returns before its cap), not by this one.

## Scope

Covered: the FRG-26 stage 1 sequence's runs of `tests/permissions/github-throwaway.sh`.

Not covered: FORGE itself, the broker, 5:00 and any later stage. Extending this needs a separate decision. It
accepts none of the other open limits (descendants after a KILL, same-user tampering, a token on disk, the run's
request time-outs that signal by number, the write-note reads, the folder swap).

## Why accepted

The loss fails closed: the run never claims a token it did not see confirmed revoked. Keeping the post-KILL wait
inside the cap keeps the clean-up's accepted bound.
