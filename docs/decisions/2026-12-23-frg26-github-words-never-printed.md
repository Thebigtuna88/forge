# Decision: GitHub's and git's words are never printed by the FRG-26 stage 1 script

- **Date:** 2026-12-23
- **Decided by:** owner (Thebigtuna88), during round 147 (review round 132's C1 = SEC-1, open since review round 128)
- **Status:** accepted, for `tests/permissions/github-throwaway.sh`.
- **Owner's choices:** "Fix: never print their words (Recommended)", then "One rule everywhere (Recommended)"; round
  148 (review round 133): "Empty them after reading (Recommended)", "Only the script's 10 names (Recommended)".

## Why

The script redacts only the credentials it knows (its own tokens, JWTs and the app's key). Anything else in GitHub's
answers, or in gh's and git's error output (GitHub's message, git's `remote:` lines), was printed as it came: the
probe printed GitHub's whole answer, `evidence()` the last lines of any answer in 54 messages, about 35 other messages a
value read from GitHub unchecked, and some 30 gh and git calls let their error output reach the screen by itself. All of
it goes to the screen and the handoff log, which the owner pastes back into the chat. A credential the run does not
know could therefore reach the chat (rule 10).

## The rule

1. No message prints GitHub's or git's text. `evidence()` gives the run's own summary of the last answer (`LAST_SAFE`,
   set with every `LAST_OUT`), else only its status and the HTTP code that gh's last line names, with "its words not
   shown". The probe says its verdict and the answer's checked parts (status, request id, accepted permissions,
   completion).
2. A value read from an answer is printed only in its expected shape, else as `[other]` (`shown`): a whole number, a
   40-hex sha, a UTC time, a GitHub login, an owner/repo name, a word from a fixed list of GitHub's states and the
   run's own placeholders, a JSON object of permission=read|write|admin (each name one of the ten the script uses,
   round 148; so too in x-accepted-github-permissions, any other name `[other]`), a JSON list of repositories, one of REPO2's
   issue URLs, or one of the run's own expected values. A value that only differed from what was expected (an
   Environment, a ruleset, a first branch's name, an app's slug, a PR number) is not shown at all.
3. gh's and git's error output is dropped unless the caller keeps it to judge the answer (`into -2`, so `capture`;
   `s2d_post`'s file); what is kept is never printed (rule 1). S2d's two files are emptied once read (round 148): a
   run stopped between the request and the read leaves them until the next attempt, and emptying is not an erasure.

No verdict changes: verdicts read the answers themselves (`LAST_OUT`, the parsed headers, the kept error output),
never what is printed. The messages say less.

## The limit that remains

A shape is not a proof: a credential that happens to have a value's shape (for example a string of letters and
digits, under 40 characters, in a field that holds a login) would still be printed. The owner chose these shapes.

## Scope

FRG-26 stage 1's throwaway script only.
