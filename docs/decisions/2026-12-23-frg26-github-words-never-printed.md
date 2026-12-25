# Decision: GitHub's and git's words are never printed by the FRG-26 stage 1 script

- **Date:** 2026-12-23
- **Decided by:** owner (Thebigtuna88), during round 147 (review round 132's C1 = SEC-1, open since review round 128)
- **Status:** accepted, for `tests/permissions/github-throwaway.sh`.
- **Owner's choices:** "Fix: never print their words (Recommended)", then "One rule everywhere (Recommended)"; round
  148 (review round 133): "Empty them after reading (Recommended)", "Only the script's 10 names (Recommended)";
  round 149 (review round 134): "Check and clean on stop", "Keep only the result", "Empty via the open file", then
  "Nameless files" (each "(Recommended)"; the last replaces the first and third, see rule 4); round 150 (review round
  135): "None anywhere (Recommended)" (rule 5).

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
   `s2d_post`); what is kept is never printed (rule 1), and S2d keeps only whether GitHub's `errors` are its known
   words, never their text (round 149).
4. No answer stands in the work folder by name (round 149; round 148's "emptied once read, left until the next
   attempt" was wrong: each run has its own folder). `into`'s file and `s2d_post`'s error-output file are opened,
   then their names removed, before the request is sent; the request writes, and the run reads, through the open
   handles. Whatever ends the run, even a forced kill, the system frees them once nothing holds them open. A name
   that can't be removed: the request is not sent, with a fixed message. The clean-up deletes nothing (round 107).
   S2d's error output counts as read whole only when its read back succeeded (round 150).
5. Text reaches a command only through a pipe (round 150): bash 3.2 keeps a here-string's or a here-document's text
   in a temporary file, made under a name and written before it is read, so the script has neither, anywhere (a test
   fails if one comes back). `feed` prints the text into a pipe, or into a process substitution where the reader
   must stay in the run's own shell (`read`, `while` loops).

No verdict changes: verdicts read the answers themselves (`LAST_OUT`, the parsed headers, the kept error output),
never what is printed. The messages say less.

## The limit that remains

A shape is not a proof: a credential that happens to have a value's shape (for example a string of letters and
digits, under 40 characters, in a field that holds a login) would still be printed. The owner chose these shapes.

While the run (or a request's job) lives, an answer sits on disk in a nameless file; freeing it is not an erasure.
Rule 5 keeps the run's own text out of the shell's temporary files; what the programs the run starts (gh, git, curl,
jq) do with their input is not covered. This narrows, and does not close, round 127f's token-on-disk live-use blocker.

## Scope

FRG-26 stage 1's throwaway script only.
