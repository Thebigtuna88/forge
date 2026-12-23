# Decision: at most 16 tokens are recovered from one token answer, for FRG-26 stage 1

- **Date:** 2026-12-21
- **Decided by:** owner (Thebigtuna88), during round 139 (review-lens round 124's SEC-1)
- **Status:** accepted, in the scope below only. An exception to round 119's rule that every token value received
  is registered and its revocation tried: that rule still holds for the first 16 new tokens (not the run's already)
  of an answer.
- **Owner's choice:** "Cap per answer (Recommended)", from: a cap per answer; registering every token with
  registration and the clean-up reworked to scale; or bounding redaction only.

## Why

Round 139 bounds a stop held while a token request is out (the hold: CALL_SECS + 5 from the request's start, round
76) and the clean-up after it. Measured before any change (work/FRG-26-permissions-isolation/evidence/336), with the
test copy's short limits: an answer of 1,000 distinct tokens kept the run in its clean-up past 20 s, and one of 5,000
kept it holding the stop past 20 s with nothing said. Registration, and each clean-up line naming a token, grow with
the number registered. GitHub issues one token per request; only a broken or hostile answer holds more.

## The limit

`tests/permissions/github-throwaway.sh`: RECOVER_MAX (16) and TOKEN_ANSWER_MAX (65, what token_answer lists at
most). From an answer that is not a token issued as asked, request_token registers at most the first 16 tokens that
are not the run's already, each revoked and checked as before. If the answer holds more (or token_answer's list is
full), the request is in CAPPED_FROM: the rest (those not the run's already; one that is keeps its state, a
clarification of 2026-12-22, review round 129's SEC-3) are neither registered, revoked nor checked; the request stays
possibly issued, never received; the clean-up's report says the answer may hold more tokens than the run recovers
from one answer (16 new ones, from at most 65 listed), and that any token in it not already the run's, beyond those
recovered, was neither registered, revoked nor checked (one sentence, true for a full list too: 2026-12-23, review
round 130's C2 = SEC-2); and the answer's text is withheld whole (tokens never registered may be in it).

## Scope

FRG-26 stage 1's throwaway script only. Nothing here is accepted for the production broker or any other use.
