# Decision: a token request's registration always finishes, bounded by size, not a clock, for FRG-26 stage 1

- **Date:** 2026-12-22
- **Decided by:** owner (Thebigtuna88), during round 142 (review-lens round 127's C4)
- **Status:** accepted, in the scope below only. It replaces, for registration only, round 140's condition that
  registration respect the request's final deadline; reading and redaction still do.
- **Owner's choice:** "Always finish, size-bound (Recommended)", from: always finishing, bounded by size; stopping
  registration at the deadline (the rest reported unknown, never revoked); or a written proposal first.

## Why

Round 140 reads a token request's answer, and then a token's details, within one deadline from the request's start
(CALL_SECS + 3), and redaction ends by the hold (CALL_SECS + 5) or withholds. Between them, every whole token the
answer's reader handed back is registered, so the clean-up revokes and checks it. Stopping that at a clock would
leave a token the run holds unregistered: never revoked, working until it expires. A token held and never revoked is
the worse outcome than a short delay to a held stop.

## The limit

`tests/permissions/github-throwaway.sh`, request_token: registration is never cut short. It is bounded by size only:
token_answer lists at most TOKEN_ANSWER_MAX (65) tokens, each at most 4096 bytes, and at most RECOVER_MAX (16) are
registered (the cap, docs/decisions/2026-12-21-frg26-token-recovery-cap.md). No time bound is claimed for it.

Measured on the owner's Mac (work/FRG-26-permissions-isolation/evidence/342): an answer of 65 distinct tokens of
4000+ bytes each, the run's lists already holding 100 tokens of 4096 bytes: the whole request_token (reading,
registering 16, the answer withheld) took 0.20-0.21 s in 3 runs; token_answer alone 0.02 s. A measurement, not a bound.

## Scope

FRG-26 stage 1's throwaway script only. Nothing here is accepted for the production broker or any other use.
