# Decision: a token request's registration always finishes, bounded by size, not a clock, for FRG-26 stage 1

- **Date:** 2026-12-22
- **Decided by:** owner (Thebigtuna88), during round 142 (review-lens round 127's C4)
- **Status:** accepted, in the scope below only. It replaces, for registration only, round 140's condition that
  registration respect the request's final deadline; reading and redaction still do.
- **Owner's choice:** "Always finish, size-bound (Recommended)", from: always finishing, bounded by size; stopping
  registration at the deadline (the rest reported unknown, never revoked); or a written proposal first.
- **Correction (2026-12-22, review round 128's C1 = SEC-1):** the option, as asked, said both that every token handed
  back is "never dropped" and that at most 16 of at most 65 are registered. Those disagree. The code always followed
  the cap (docs/decisions/2026-12-21-frg26-token-recovery-cap.md), and the owner chose to keep it and correct this
  note's wording ("Keep cap, fix wording (Recommended)"). Past the cap, no further new token is registered, revoked
  or checked. Review round 129 (C2-C4 = SEC-2, SEC-3): the owner chose to sweep every such comment ("Sweep every
  comment (Recommended)"): the cap counts new tokens only, a token already the run's keeps its state, and
  registration has no deadline of its own.

## Why

Round 140 reads a token request's answer, and then a token's details, within one deadline from the request's start
(CALL_SECS + 3), and redaction ends by the hold (CALL_SECS + 5) or withholds. Between them, the whole tokens the
answer's reader handed back that are not the run's already are registered, up to the cap of 16, so the clean-up
revokes and checks them; registration has no deadline of its own. Stopping
that at a clock would leave a token the run holds, and could register, unregistered: never revoked, working until it
expires. A token held and never revoked is the worse outcome than a short delay to a held stop.

## The limit

`tests/permissions/github-throwaway.sh`, request_token: registration is never cut short by the clock. It is bounded by
size only: token_answer lists at most TOKEN_ANSWER_MAX (65) tokens, each at most 4096 bytes, and at most RECOVER_MAX
(16) new ones, not the run's already, are registered (the cap, docs/decisions/2026-12-21-frg26-token-recovery-cap.md).
A token that is the run's already is skipped and keeps its state (registered, or held on purpose). Past the cap, no
further new token is registered, revoked or checked: the request is in CAPPED_FROM, stays possibly issued, its answer
is withheld, and the clean-up's report says so (as that decision accepted). No time bound is claimed for registration.

Measured on the owner's Mac (work/FRG-26-permissions-isolation/evidence/342): an answer of 65 distinct tokens of
4000+ bytes each, the run's lists already holding 100 tokens of 4096 bytes: the whole request_token (reading,
registering 16, the answer withheld) took 0.20-0.21 s in 3 runs; token_answer alone 0.02 s. A measurement, not a bound.

## Scope

FRG-26 stage 1's throwaway script only. Nothing here is accepted for the production broker or any other use.
