#!/bin/bash
# FRG-26 stage 1: GitHub feasibility tests on a throwaway repository
# (docs/plans/2026-10-20-frg-26-permissions-isolation.md, sections 6 and 8).
#
# Run ONLY by the owner, from an owner handoff, in the owner's own Terminal. It acts as two parties:
#   owner   the owner's own gh login: creates the repo, approves PRs, applies protection, resets
#   app     the owner's throwaway GitHub App (plan section 4, revised 2026-11-01): every bypass
#           attempt, with an installation token limited to the throwaway repo and four permissions
# It touches only two public throwaway repositories and refuses any other (review round 37):
#   github.com/Thebigtuna88/forge-frg26-throwaway     the tests: both parties write here
#   github.com/Thebigtuna88/forge-frg26-throwaway-2   test A2: the owner creates it once (one
#       branch, one file; create-second); after that only the app tries code changes (a push, a
#       file and a branch), which must be refused (the app is not installed there); the owner only
#       reads it. A2 failed on 2026-11-11 (an issue got through); a2-probe then tried more there,
#       as the app; since 2026-11-15 A2 no longer tries an issue (owner)
#
#   github-throwaway.sh create            owner: create the throwaway repo (public; main dev side)
#   github-throwaway.sh check-app         the app, its installation and its token carry exactly the
#                                         throwaway repo and the four permissions (read-only; A1)
#   github-throwaway.sh rate              the app's API allowance: limit, used, reset (read-only)
#   github-throwaway.sh allowance         fails unless the app has enough allowance for a phase
#   github-throwaway.sh reset             owner: main dev side back to the baseline (unprotected only)
#   github-throwaway.sh protect           owner: apply the dev and main branch protection; a branch
#                                         that already has exactly it is left (can be run again)
#   github-throwaway.sh unprotect         owner: remove exactly that protection; a branch that is
#                                         already unprotected is left (can be run again)
#   github-throwaway.sh ruleset           owner: add the main ruleset (only the owner may bypass);
#                                         first checks the app has enough allowance
#   github-throwaway.sh tests <phase>     run the bypass tests (kind S); phase = open | protected | ruleset
#   github-throwaway.sh create-second     owner: the second public throwaway, app not installed (A2)
#   github-throwaway.sh ptests            the permission tests (kind P, each with a control):
#                                         S1 A6 A8 A5 A3 A2, and the readings A11 A12
#   github-throwaway.sh a2-probe          after A2 failed (owner-approved 2026-11-11): the app's
#                                         tokens on the second throwaway; code changes must be
#                                         refused, public activity is only recorded, nothing closed
#   github-throwaway.sh env-setup         owner: the Environment frg26-test, a dummy value (S2)
#   github-throwaway.sh env-tests         S2b S2d S2a S2c, in the open phase (then reset)
#   github-throwaway.sh hold-token <name> keep a token for a later check: age keyold suspend
#                                         uninstall delete (plan 4.3)
#   github-throwaway.sh token-age-check   A4: a token over an hour old is refused
#   github-throwaway.sh key-check         A9, A9b: after the old key was deleted in the browser
#   github-throwaway.sh suspend-check     E1 (first half): while the installation is suspended
#   github-throwaway.sh unsuspend-check   E1 (verdict): a new token works again after unsuspending
#   github-throwaway.sh uninstall-check   E2: after the app was uninstalled
#   github-throwaway.sh delete-check      E3: after the app was deleted
#   github-throwaway.sh actions-setting   B15: "Allow GitHub Actions to approve PRs" must be off
#   github-throwaway.sh status            print the repo's protection and rulesets (read-only)
#
# The owner's handoffs don't run this file: each step reads it from the reviewed git commit into
# memory, checks its sha256 and runs that copy with `bash -p -c` in an empty environment.
# The app's id comes from FRG26_SECRETS (default below), a mode-600 file with an APP_ID=... line;
# its private key from FRG26_APP_KEY, a mode-600 PEM file in the same mode-700 folder. The key only
# signs a JWT (RS256, valid at most 10 minutes) to ask GitHub for an installation token (1 hour).
# Neither the JWT nor a token is ever printed or put in a command's arguments. When the script
# ends it tries to revoke every token it got, except one held on purpose for a later check
# (hold-token); a revocation that fails is reported, and that token works until its hour runs out.
# Whether a revocation stops GitHub's stateless tokens at once is Unconfirmed until A5 (plan 4.3).
# Must run on macOS /bin/bash 3.2.
# Round 137 (owner, 2026-12-18): never traced, whatever SHELLOPTS says (the handoffs' bash -p ignores it anyway).
set +o xtrace
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin
export PATH

readonly OWNER=Thebigtuna88
readonly REPO_NAME=forge-frg26-throwaway
readonly REPO="$OWNER/$REPO_NAME"
readonly MARKER="FRG-26 throwaway: permission tests. Safe to delete."
# A second public throwaway the app is NOT installed on (test A2), with one branch for a PR attempt.
readonly REPO2_NAME=forge-frg26-throwaway-2
readonly REPO2="$OWNER/$REPO2_NAME"
readonly MARKER2="FRG-26 throwaway 2: the app is not installed here (test A2). Safe to delete."
readonly A2_BRANCH=frg26-a2
readonly BASELINE_TAG=frg26-baseline
# The default branch is side, not dev as in FORGE, so that deleting dev can be tested (GitHub
# never deletes a default branch, protected or not).
readonly DEFAULT_BRANCH=side
# GraphQL points the app must have left before a phase starts (each gh pr command uses some).
readonly MIN_GRAPHQL=300
# REST requests too (gh api calls and the identity check); the normal limit is 5000 an hour.
readonly MIN_REST=300
SECRETS="${FRG26_SECRETS:-/Users/atl/code/forge/work/owner-secrets/frg26/app.env}"
APP_KEY="${FRG26_APP_KEY:-/Users/atl/code/forge/work/owner-secrets/frg26/app.pem}"
# The only permissions the app, its installation and every token may carry (plan 4.1).
readonly WANT_PERMS='{"contents":"write","issues":"write","metadata":"read","pull_requests":"write"}'

APP_ID=""
APP_SLUG=""
APP_BOT=""
INSTALLATION_ID=""
JWT=""
TOKEN=""
REVOKED_TOKENS=""
REVOKE_SENT="" # tokens a revocation request went out for (round 84): revoke_outstanding counts by them
REDACT_ONLY="" # tokens held for a later check: hidden like the others, never revoked by this run
# Every token this run got that is neither revoked nor held: revocation of each is tried on exit, so
# a session token set aside while a second token is minted is never abandoned (round 17, C2).
OUTSTANDING=""
MINTED=0 # tokens GitHub issued to this run, kept or not
PROBE_ACTIVE="" # set while a2-probe runs: an error exit settles its tokens and reads back its objects
PROBE_SUMMARY="" # a2-probe's last line, printed by the exit clean-up after everything else
PROBE_RC=""      # a2-probe's exit status, decided by the exit clean-up
ISSUED=""        # label=token for every token GitHub issued to this run, kept or not
ISSUED_META=""   # one line per token: label, then GitHub's answer when it was issued (no token)
UNRECEIVED=""    # per token request with no complete answer: label, when it was sent (this Mac's clock), the request
PENDING_MINT=""  # the token request in progress, in the same form, until its answer is settled
RECOVERED_FROM="" # per request in UNRECEIVED whose answer held tokens (round 136): its label, then theirs
CAPPED_FROM=""    # requests whose answer may hold more new tokens than RECOVER_MAX (round 139; round 145: more than
                  # RECOVER_MAX new ones seen, or token_answer's list full): their labels
CUT_FROM=""       # requests whose answer was not read to its end (round 140; any cause, round 141): their labels
REQ_META=no       # yes once a token issued as asked has its details read (round 140)
# Round 139 (owner's choice, 2026-12-21): at most this many new tokens (not the run's already) are recovered from one
# answer; past them, no further new token is registered, revoked or checked, the request stays possibly issued, and
# the report says so (CAPPED_FROM). A token that is the run's already keeps its state (registered, or held).
readonly RECOVER_MAX=16
JWT_ERR=""
JWT_RC=0
MINT_LABEL=""    # the name mint gives the next token (a2-probe: whole full P1 P2)
readonly CALL_SECS=20     # the longest a GitHub API request (gh, curl) or a local git command may take
readonly PUSH_SECS=60     # the longest a git push or fetch may take (round 75, C1)
readonly CLONE_SECS=120   # the longest a git clone may take (round 75, C1)
readonly REVOKE_SECS=90   # the clean-up's first share, for the tokens alone (round 72, SEC-1)
readonly CLEANUP_SECS=180 # the longest the whole clean-up may take
readonly LIST_SECS=60     # no page of a baseline's list (or ruleset by id) is asked once this has passed (round 116)
readonly PAGE_SIZE=100    # the entries asked for on each page of a list (GitHub's most)
readonly PAGE_MAX=10      # the most pages with entries a baseline's list may have (1,000 entries), and then the empty one (rounds 116-117)
readonly TAG_MAX=100      # the most tags A2's baseline looks up, each by its exact ref (round 117)
# Round 115 (owner): the app's API attempts go through the system's own curl, by this path only: it is on
# macOS's sealed, read-only system volume, so no process running as the owner can replace it. That
# narrows the replacement risk; it does NOT protect it from same-user debugging (an open limit, not
# accepted).
readonly APP_API_CURL="/usr/bin/curl" # the app's API attempts' only program
readonly FD_LIST="/dev/fd" # where a process's own open descriptors are listed (round 116)
readonly READ_PERL="/usr/bin/perl" # the checked reader's only program, macOS's own (round 123, owner): none, no answer read
readonly READ_MAX=4194304 # the most bytes into -b takes from one answer (round 123)
readonly READ_SECS=5      # the checked reader's limit for an answer already in a file (round 123)
CLEANUP_DEADLINE=""
HELD_KEPT=""        # tokens this run stored for a later check: never revoked by its clean-up
CONFIRMED_TOKENS="" # tokens confirmed revoked, outside a2-probe: see revocation_judged
REVOKE_OK=""        # tokens whose revocation GitHub answered as done (round 74, SEC-2)
UNCONFIRMABLE=""    # token:kind for each token a read refused but whose revocation can't be confirmed
CLEANUP_UNDONE=""   # every tidy-up left undone, on any finish, for the clean-up's last line
RUN_ISSUES=""       # test issues this run made, by the number their create returned (round 102)
ISSUES_CLOSE_SENT="" # test issues whose close this run has sent: never sent twice
ISSUES_CLOSED=""    # test issues read back closed, by number, named in the clean-up's last line
PENDING_CREATE=""   # a test issue's create from before it is sent until its answer is settled (round 102)
ISSUES_SWEEP_BEGUN="" # set when sweep_issues starts, and ISSUES_SWEPT when it has ended (round 102)
ISSUES_SWEPT=""
TRY_WHY=""          # what a try form found failing, in the words its wrapper stops with (round 132)
TRY_WHAT=""         # the same failure as a fixed category: the only text a control's note carries (round 133)
IN_CONTROL=""       # set while A9's or E1's control runs (control_request, round 133)
REQ_JOBS=""         # the requests (and waits) this shell has running, stopped whole by a stop
# Set (local) while a tidy-up runs (sweep_prs, sweep_issues, cancel_waiting_runs): as in the
# clean-up, its requests are bounded, and one with no answer in time is named as left undone by the
# tidy-up itself (round 73, C2) rather than stopping the run (round 75); a write among them is
# named outcome unknown too unless a read-back settles it (round 77).
TIDY_UP=""
TIMED_OUT=""        # the limit (seconds) of the request with_timeout last stopped in this shell
#                     for want of an answer; empty if it ended by itself or was never sent
STOP_WHY=""         # why the run stopped, said first by the clean-up (a request that timed out)
LAST_HTTP=""
WORK=""
WORK_MADE=""        # the work folder make_work made, which the clean-up never deletes (round 96)
# Round 109 (owner, 2026-11-25): the state of the run's writes is kept here, in the run's own shell,
# never in a file. A write is noted before it is sent and cleared only once its answer is stored and
# is the one its operation expects (round 110: answer_expected); any other answer, a lost or
# malformed one, or a failure leaves it outcome unknown, until an authoritative read-back settles it.
IR_EXPECT=""        # the answer a WRITE_HELPERS function's write expects (into_req)
WRITES_OUT=""       # writes sent and not yet answered, one per line: <n> <what>
WRITES_UNKNOWN=""   # writes whose outcome is unknown, one per line: <what> (<why>)
WRITE_SEQ=0
STOP_LINES=""       # requests with no answer within their limit, one per line: why the run stops
IN_JOB=""           # set inside into's job: its write and timeout are the run's shell's to note; a
#                     timeout there ends the job with 124, which into in the run's shell records
STOPS_HELD=""       # set while stops are ignored (a clean-up) or held (defer_signals): into then
#                     holds each answer in memory, through a command substitution (round 108)
CLONE=""
PHASE=""
FAILS=0
LAST_OUT=""
LAST_SAFE=""        # the run's own summary of LAST_OUT, when it made one (round 147): what evidence() gives
ERR_KEPT=""         # set while a caller keeps gh's and git's error output (into -2, s2d_post); else it is dropped
LAST_RC=0
LAST_PR=""
OBS=""
BR=""

die() {
  printf 'github-throwaway: %s\n' "$(redact "$*")" >&2
  exit 2
}

# Round 138: what redact gives in place of a text it could not hide every token in.
readonly REDACT_WITHHELD='[WITHHELD: redaction failed]'
# Round 139 (owner, 2026-12-21; review round 124's SEC-1): redact's bounds. Past any of them it gives only
# REDACT_WITHHELD, and status 1: a text over REDACT_MAX_BYTES; more than REDACT_MAX_TOKENS words on the run's token
# lists, or one over REDACT_MAX_TOKEN_BYTES (token_answer's own limit); more than REDACT_MAX_PLACES places where a
# token starts; or its time: what is left until its deadline, in the clean-up CLEANUP_DEADLINE plus REDACT_GRACE (its
# local work after the cap, within the accepted few seconds), else REDACT_BY (a token request's hold, set by
# request_token), and never more than REDACT_SECS; none left, none given.
readonly REDACT_MAX_BYTES=1048576 REDACT_MAX_TOKENS=256 REDACT_MAX_TOKEN_BYTES=4096 REDACT_MAX_PLACES=256
readonly REDACT_GRACE=2 REDACT_SECS=5
# Round 140 (review round 125's C3 = SEC-3): the most the lists can hold within the two bounds on tokens above, each
# token with its space; checked by length before the lists are put together.
readonly REDACT_MAX_LIST_BYTES=$((REDACT_MAX_TOKENS * (REDACT_MAX_TOKEN_BYTES + 1)))
# This shell's clock with no other program: CLOCK0 + SECONDS is the time, to the second, in its subshells too. Set
# once (a test sources the script again in the same shell).
CLOCK0="${CLOCK0:-$(($(date +%s) - SECONDS))}"
REDACT_BY=""
redact() { # <text> — no token or JWT ever reaches the screen or a log
  # Round 138 (owner, 2026-12-20; review round 123's C1 = SEC-1): every place each token is in the original text is
  # found first, literally, its own overlapping places too, and the text is never changed while they are found. The
  # places that overlap are then merged and the text written once, each merged place as one [REDACTED]: tokens that
  # only overlap, or a chain of them, leave no piece of any. The lists are split with no file patterns (round 140: by
  # perl), so no token is read as one. If a token can still be found in the result, none of the text is given:
  # REDACT_WITHHELD, status 1.
  # Round 139 (owner, 2026-12-21; review round 124's SEC-1): within the bounds above, each checked before the work it
  # limits, a place counted before it is kept. Bash's own matching takes time growing with the square of a text full
  # of near matches (evidence 337), and no bash search can be stopped once started, so the search is REDACT_PERL's
  # (perl's index), run as token_answer reads an answer: an empty environment, the tokens and the text on its standard
  # input through a pipe, never in its arguments (four numbers only) or a file. Its time is bounded by the kernel: an
  # alarm at the time left ends it, the signal never caught, even inside one search. Its output is read whole before
  # any of it is given; any failure, REDACT_WITHHELD.
  # Round 140 (owner, 2026-12-21; review round 125's C3 = SEC-3): first the time left, the text's size and the lists'
  # sizes, each by its length alone, and none of the text or the lists touched past one of them; the lists are then put
  # together once, as they are, and perl splits them, counting the tokens and their lengths, under its alarm.
  local s="$1" list n secs=$REDACT_SECS now out="" rc=0 LC_ALL=C
  now=$((CLOCK0 + SECONDS))
  if [[ -n "$CLEANUP_DEADLINE" ]]; then secs=$((CLEANUP_DEADLINE + REDACT_GRACE - now)); elif [[ -n "$REDACT_BY" ]]; then secs=$((REDACT_BY - now)); fi
  [[ $secs -le $REDACT_SECS ]] || secs=$REDACT_SECS
  n=$((${#TOKEN} + ${#REVOKED_TOKENS} + ${#OUTSTANDING} + ${#REDACT_ONLY} + ${#JWT}))
  if [[ $secs -lt 1 || ${#s} -gt $REDACT_MAX_BYTES || $n -gt $REDACT_MAX_LIST_BYTES ]]; then
    printf '%s' "$REDACT_WITHHELD"
    return 1
  fi
  if [[ $n -eq 0 ]]; then
    printf '%s' "$s"
    return 0
  fi
  list="$TOKEN $REVOKED_TOKENS $OUTSTANDING $REDACT_ONLY $JWT"
  # The lists' length in bytes first (LC_ALL=C), so perl reads them whole and the text after them, whatever they hold.
  out="$(printf '%s\n%s%s' "${#list}" "$list" "$s" | /usr/bin/env -i "$READ_PERL" -e "$REDACT_PERL" "$secs" "$REDACT_MAX_PLACES" "$REDACT_MAX_TOKENS" "$REDACT_MAX_TOKEN_BYTES" 2>/dev/null)" || rc=$?
  list=""
  # Its output ends with a dot, so a text's own last newlines are kept: none, it did not end.
  if [[ $rc -ne 0 || "$out" != *. ]]; then
    printf '%s' "$REDACT_WITHHELD"
    return 1
  fi
  printf '%s' "${out%.}"
}
# shellcheck disable=SC2016 # perl's own $, never bash's
readonly REDACT_PERL='
binmode STDIN;
binmode STDOUT;
$SIG{ALRM} = "DEFAULT";
my ($secs, $max, $max_tokens, $max_bytes) = @ARGV;
for ($secs, $max, $max_tokens, $max_bytes) {
  exit 3 unless defined && /\A[1-9][0-9]{0,4}\z/;
}
alarm $secs;
my $len = <STDIN>;
exit 2 unless defined $len && $len =~ /\A([0-9]{1,8})\n\z/;
$len = $1;
my $line = "";
exit 2 unless $len == 0 || (read(STDIN, $line, $len) // -1) == $len;
my @tokens = grep { length } split /[ \t\n]+/, $line;
$line = "";
exit 6 if @tokens > $max_tokens;
for my $t (@tokens) {
  exit 6 if length($t) > $max_bytes;
}
my $s = do { local $/; <STDIN> };
$s = "" unless defined $s;
my (%end, $places);
for my $t (@tokens) {
  my $p = index $s, $t;
  while ($p >= 0) {
    unless (exists $end{$p}) {
      exit 4 if ++$places > $max;
      $end{$p} = 0;
    }
    my $x = $p + length($t);
    $end{$p} = $x if $x > $end{$p};
    $p = index $s, $t, $p + 1;
  }
}
my ($out, $pos, $st, $e) = ("", 0, -1, -1);
for my $p (sort { $a <=> $b } keys %end) {
  if ($e >= 0 && $p < $e) {
    $e = $end{$p} if $end{$p} > $e;
    next;
  }
  if ($e >= 0) {
    $out .= substr($s, $pos, $st - $pos) . "[REDACTED]";
    $pos = $e;
  }
  ($st, $e) = ($p, $end{$p});
}
if ($e >= 0) {
  $out .= substr($s, $pos, $st - $pos) . "[REDACTED]";
  $pos = $e;
}
$out .= substr($s, $pos);
for my $t (@tokens) {
  exit 5 if index($out, $t) >= 0;
}
print $out, ".";
exit 0;
'

# Round 137 (owner, 2026-12-18; review round 122's C1): a token is looked up by its whole value only, compared
# exactly, never by a pattern: one that ends, starts or holds another is never taken for it. A list is split only on
# spaces, which no token holds (token_answer's form), and an ISSUED entry (label=token) only at its first "=",
# the end of its label, which never holds one.
in_list() { # <list> <word> — 0 if one of the list's words is exactly <word>
  local w
  for w in $1; do
    if [[ "$w" == "$2" ]]; then return 0; fi
  done
  return 1
}
issued_has() { # <token> — 0 if ISSUED holds exactly that token
  local e
  for e in $ISSUED; do
    if [[ "${e#*=}" == "$1" ]]; then return 0; fi
  done
  return 1
}

say() { redact "$*"; printf '\n'; }

# Text goes to a command's input only through a pipe (round 150, owner; review round 135's SEC-1): bash 3.2
# keeps a here-string's or a here-document's text in a temporary file, so the script has neither. A reader
# that stops early may fail this write; its message is not wanted.
feed() { printf '%s\n' "$1" 2>/dev/null; } # <text> — the text, then a newline, as a here-string gave it

# Round 151 (owner, 2026-12-24; review round 136's C1): whether text the run already holds has a pattern, as grep
# reads text, line by line: 0 it does, 1 it doesn't, 2 the check could not be made, never taken as either. A matcher
# stopping at its match made the writer fail with SIGPIPE, which pipefail counted as no match. lit (a literal),
# line (a whole line, literal), ere and ere-i (an extended regex; case kept or ignored) are matched in the shell
# itself, with no pipe. The shell takes ere and ere-i only for a restricted subset of patterns, not as an equal of
# grep for every regex: letters, digits, spaces and | ( ) [ ] : _ - only (no anchor, dot, backslash or "[^"), and
# no class name ("[:", round 152, review round 137's C1: bash's [[:space:]] matches a line's end, grep's doesn't);
# any other pattern is 2, never matched otherwise. grep (an extended regex needing grep's lines) goes through
# grep -E -c, which has no early-exit option; both statuses are taken at once, and only the writer's 0 with grep's
# 0 or 1 is an answer: the writer's 141 (a grep that stopped anyway) or any other failure of either is 2 (round
# 152, review round 137's SEC-1: a 141 alone doesn't show why the writer stopped). bash's own nocasematch is left
# as it was.
readonly TEXT_ERE_SAFE='^[][A-Za-z0-9 |():_-]+$'
text_has() { # <lit|line|ere|ere-i|grep> <pattern> <text>
  local how="$1" pat="$2" t="$3" rc=0 nc="" st
  [[ -n "$pat" && "$pat" != *$'\n'* ]] || return 2
  if shopt -q nocasematch; then nc=1; fi
  shopt -u nocasematch
  case "$how" in
    lit) [[ "$t" == *"$pat"* ]] || rc=1 ;;
    line) [[ $'\n'"$t"$'\n' == *$'\n'"$pat"$'\n'* ]] || rc=1 ;;
    ere | ere-i)
      if [[ "$pat" =~ $TEXT_ERE_SAFE && "$pat" != *"[:"* ]]; then
        [[ "$how" == ere ]] || shopt -s nocasematch
        # shellcheck disable=SC2319 # the match's own status: 1 none, 2 a regex bash can't compile
        [[ "$t" =~ $pat ]] || rc=$?
      else
        rc=2
      fi
      ;;
    grep)
      feed "$t" | grep -E -c -- "$pat" >/dev/null 2>&1 # text_has: the one piped check
      st="${PIPESTATUS[*]}"
      case "$st" in
        "0 0") rc=0 ;;
        "0 1") rc=1 ;;
        *) rc=2 ;;
      esac
      ;;
    *) rc=2 ;;
  esac
  if [[ -n "$nc" ]]; then shopt -s nocasematch; else shopt -u nocasematch; fi
  return "$rc"
}

# Set once the bypass tests start; cleared when cmd_tests sweeps on its own. While it's set, any
# other way out (die, or bash stopping on an error) closes the open test PRs first, so a PR (B11's
# with auto-merge armed) is never left behind. Subshells don't run this trap.
SWEEP_ON_EXIT=""
# Set by env-tests before the owner's workflow commit starts a run: any exit then cancels the S2 runs
# still waiting for review (round 16, C2).
CANCEL_ON_EXIT=""

cleanup() {
  local rc=$? start incomplete=0
  # Once the clean-up starts it runs to its end: a second Ctrl-C, closing the window or a kill no
  # longer stops it (round 52, owner-approved). It is bounded in time instead: every GitHub call in
  # it is given at most CALL_SECS, never more than is left (the whole process tree is stopped at
  # its limit), and every wait and loop checks the cap: the whole clean-up ends within CLEANUP_SECS
  # plus a few seconds (the last call may end up to a second past it; the local work after it).
  trap '' HUP INT TERM
  # Round 139: a stop a token request held ends here, inside it: its hold's deadline (REDACT_BY) no longer bounds
  # redact; the clean-up's own cap does, once set (CLEANUP_DEADLINE).
  REDACT_BY=""
  # Stops are ignored from here, so each answer is held in memory (into, rounds 108-109).
  STOPS_HELD=1
  start=$(date +%s)
  # A request a stop found running is stopped first, with everything it started (round 75, C1).
  stop_requests
  # The nameless answer file of a request a stop cut short (into, round 149): its last handle here closed.
  exec 5<&- 6>&-
  if [[ -n "$STOP_WHY" ]]; then say "$STOP_WHY"; fi
  if [[ -n "$PROBE_ACTIVE" ]]; then
    # Every way out of a2-probe ends here: its tokens are settled and checked, what it made is read
    # back, and its result decides the exit status (rounds 47, 52).
    CLEANUP_DEADLINE=$((start + CLEANUP_SECS))
    PROBE_ACTIVE=""
    probe_finish "$rc"
    if [[ -n "$PENDING_MINT" || -n "$UNRECEIVED" ]]; then report_unreceived; fi
    revoke_outstanding
  else
    # Round 109: the clean-up uses no folder; what it reports is in the run's own memory.
    cleanup_tokens_first "$rc" "$start" || incomplete=1
  fi
  if [[ -n "$HELD_LOCKED" ]]; then rmdir "$HELD.lock" 2>/dev/null || true; HELD_LOCKED=""; fi
  # a2-probe's summary is the last line, which the owner's handoff result shows (round 48).
  if [[ -n "$PROBE_SUMMARY" ]]; then say "$PROBE_SUMMARY"; fi
  if [[ -n "$PROBE_RC" ]]; then exit "$PROBE_RC"; fi
  # Any other command: a clean-up not shown complete is never a success (round 72, SEC-1).
  if [[ $incomplete -ne 0 && $rc -eq 0 ]]; then exit 1; fi
}

# Every other command's clean-up (round 72, SEC-1). The tokens first, alone, within REVOKE_SECS of
# its start, so no tidy-up can keep a token from its revocation; then the tidy-up (test PRs and
# issues, waiting S2 runs) and a last try for any token not yet confirmed, within CLEANUP_SECS.
# A step the deadline leaves out is named as not done. Ends with one line naming each token
# confirmed revoked (a read with it got HTTP 401) or not, and what was left undone; 1 unless the
# clean-up is shown complete.
cleanup_tokens_first() { # <status> <start>
  CLEANUP_DEADLINE=$(($2 + REVOKE_SECS))
  settle_register
  # Requests that may have issued a token never received (round 61, C1).
  if [[ -n "$PENDING_MINT" || -n "$UNRECEIVED" ]]; then report_unreceived; fi
  settle_tokens "the clean-up's share for tokens (${REVOKE_SECS}s) was used up; tried again after the tidy-up if time allows"
  CLEANUP_DEADLINE=$(($2 + CLEANUP_SECS))
  # Each tidy-up records what it leaves undone itself, here as on a normal finish (round 73, C2).
  local swept=""
  if [[ -n "$SWEEP_ON_EXIT" ]]; then
    SWEEP_ON_EXIT=""
    say "PHASE $PHASE: STOPPED by an error (status $1)$(not_attempted_note); closing the open test PRs"
    sweep_prs || true
    if [[ "$PHASE" == permissions ]]; then sweep_issues; swept=1; fi
  fi
  # A permission run stopped before its issue sweep ended (the final one, run after SWEEP_ON_EXIT is
  # cleared, included), with that sweep begun or an issue of its not read back closed: the sweep
  # resumes here, within the cap; a close already started is only read back (round 92, SEC-2).
  if [[ "$PHASE" == permissions && -z "$swept" && -z "$ISSUES_SWEPT" ]] && [[ -n "$ISSUES_SWEEP_BEGUN" || -n "$(issues_unconfirmed)" ]]; then
    say "PHASE permissions: stopped before its test issues were swept; sweeping them now"
    sweep_issues
  fi
  if [[ -n "$CANCEL_ON_EXIT" ]]; then
    CANCEL_ON_EXIT=""
    cancel_waiting_runs || true
  fi
  settle_tokens "the clean-up's time cap (${CLEANUP_SECS}s) was reached"
  cleanup_summary
}

# The token in use is always settled, as before, unless it is held for a later check; any token to
# settle that has no name yet is named "unnamed", so it is checked and
# reported like the rest.
settle_register() {
  local t
  if [[ -n "$TOKEN" ]] && ! in_list "$OUTSTANDING $HELD_KEPT" "$TOKEN"; then OUTSTANDING="$OUTSTANDING $TOKEN"; fi
  for t in $OUTSTANDING; do
    issued_has "$t" || ISSUED="$ISSUED unnamed=$t"
  done
}

undone() { # <what> — a tidy-up left undone, named once in the clean-up's last line (round 73, C2)
  [[ "$CLEANUP_UNDONE" == *" $1 (CLEANUP FAIL above);"* ]] || CLEANUP_UNDONE="$CLEANUP_UNDONE $1 (CLEANUP FAIL above);"
}

# label=token for each token of this run not yet confirmed revoked and not held, in issue order;
# one a read refused but whose revocation can't be confirmed is past trying (revocation_judged).
settle_list() {
  local e t
  for e in $ISSUED; do
    t="${e#*=}"
    in_list "$CONFIRMED_TOKENS $HELD_KEPT" "$t" || unconfirmable "$t" || printf '%s\n' "$e"
  done
  return 0
}

# Every token of the run's own not yet confirmed revoked: first a revocation for each one still
# outstanding, before any check, those the clean-up hasn't tried yet ahead of retries, so a hung
# call never keeps another token from its revocation; then a read with each, where HTTP 401 alone
# never confirms (revocation_judged). One a read doesn't refuse goes back on OUTSTANDING, for the
# last try. A step the deadline leaves out is named, with <why>.
SETTLE_TRIED="" # tokens whose revocation the clean-up has tried
settle_tokens() { # <why>
  local e t label pass why before="$SETTLE_TRIED"
  for pass in new again; do
    for e in $(settle_list); do
      t="${e#*=}" label="${e%%=*}"
      in_list "$OUTSTANDING" "$t" || continue
      if in_list "$before" "$t"; then [[ $pass == again ]] || continue; else [[ $pass == new ]] || continue; fi
      if ! call_budget; then
        if [[ $pass == new ]]; then say "TOKEN $label revocation not tried: $1"; else say "TOKEN $label revocation not tried again: $1"; fi
        continue
      fi
      SETTLE_TRIED="$SETTLE_TRIED $t"
      TOKEN="$t"
      revoke_token "$CALL_BUDGET" || true
    done
  done
  for e in $(settle_list); do
    t="${e#*=}" label="${e%%=*}"
    if ! call_budget; then
      say "TOKEN $label not checked yet: $1"
      continue
    fi
    if token_refused "$t" "$CALL_BUDGET"; then
      revocation_judged "$label" "$t"
    else
      in_list "$OUTSTANDING" "$t" || OUTSTANDING="$OUTSTANDING $t"
      why="$(evidence)"
      [[ $LAST_RC -ne 124 ]] || why="no answer within its time limit"
      say "TOKEN $label NOT confirmed revoked: a read with it did not get HTTP 401 ($why)"
    fi
  done
}

# After a read with a token got HTTP 401 (round 74, SEC-2). An expired token gets HTTP 401 too, so
# the revocation is confirmed only if GitHub answered a revocation of it as done and the read's
# answer came at least a minute before the expiry GitHub gave when it issued the token (the minute
# is taken off that expiry, never added). Otherwise no retry can confirm it: it is named NOT
# confirmed, with why, and not tried again.
revocation_judged() { # <label> <token>
  local now exp="" kind=""
  now=$(date +%s)
  if ! exp="$(expiry_of "$1")"; then kind=unknown
  elif [[ $((now + 60)) -gt $exp ]]; then kind=expired
  elif ! in_list "$REVOKE_OK" "$2"; then kind=unanswered
  fi
  outstanding_drop "$2"
  if [[ -z "$kind" ]]; then
    CONFIRMED_TOKENS="$CONFIRMED_TOKENS $2"
    say "TOKEN $1 revoked: a read with it now gets HTTP 401, $((exp - now))s before its expiry, and GitHub answered its revocation as done"
    return
  fi
  UNCONFIRMABLE="$UNCONFIRMABLE $2:$kind"
  case "$kind" in
    unknown) say "TOKEN $1 NOT confirmed revoked: a read with it gets HTTP 401, but its expiry is unknown, so that may be expiry (expiry unknown, revocation not confirmed)" ;;
    expired) say "TOKEN $1 NOT confirmed revoked: expired, revocation not confirmed (a read with it got HTTP 401 at $(date -u -r "$now" +%H:%M:%SZ), less than a minute before its expiry $(date -u -r "$exp" +%H:%M:%SZ), or after it)" ;;
    *) say "TOKEN $1 NOT confirmed revoked: a read with it gets HTTP 401, but GitHub never answered a revocation of it as done (revocation never answered as done)" ;;
  esac
}

# The expiry GitHub gave when it issued that token (ISSUED_META), in seconds; 1 if unknown.
expiry_of() { # <label>
  local meta exp at
  meta="$(printf '%s' "$ISSUED_META" | awk -v l="$1" '$1 == l { sub(/^[^ ]+ /, ""); print; exit }')"
  exp="$(feed "$meta" | jq -r '.expires_at // empty' 2>/dev/null)" || return 1
  at="$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$exp" +%s 2>/dev/null)" || return 1
  [[ "$at" =~ ^[0-9]+$ ]] || return 1
  printf '%s' "$at"
}

kind_of() { # <token> — why a read refused it but its revocation can't be confirmed, if so
  local e
  # Each entry token:kind, taken apart at its last ":", where its kind starts, which never holds one (round 137).
  for e in $UNCONFIRMABLE; do
    if [[ "${e%:*}" == "$1" ]]; then
      printf '%s' "${e##*:}"
      return 0
    fi
  done
  return 0
}
unconfirmable() { # <token> — 0 if a read refused it but its revocation can't be confirmed (kind_of)
  local e
  for e in $UNCONFIRMABLE; do
    if [[ "${e%:*}" == "$1" ]]; then return 0; fi
  done
  return 1
}

unconfirmed_why() { # <kind> — how the last line names it
  case "$1" in
    expired) printf ' (expired, revocation not confirmed)' ;;
    unknown) printf ' (expiry unknown, revocation not confirmed)' ;;
    unanswered) printf ' (revocation never answered as done)' ;;
  esac
}

# The clean-up's last line, without a token: each token confirmed revoked or not, held ones apart,
# and what was left undone. Nothing when the run had no token and no tidy-up. 1 unless complete.
cleanup_summary() {
  local e t yes="" no="" held="" tokens unknown left
  for e in $ISSUED; do
    t="${e#*=}"
    if in_list "$HELD_KEPT" "$t"; then held="$held ${e%%=*}"
    elif in_list "$CONFIRMED_TOKENS" "$t"; then yes="$yes ${e%%=*}"
    else no="$no ${e%%=*}$(unconfirmed_why "$(kind_of "$t")")"
    fi
  done
  # A write that got no answer in time may have taken effect: named until someone reads it back
  # (round 75, C1).
  unknown="$(unknown_writes)"
  unknown="${unknown%;}"
  # A test issue the run made, or whose close it started, counts only once read back closed
  # (round 92, SEC-2): any other is named, and the clean-up is INCOMPLETE.
  left="$(issues_unconfirmed)"
  [[ -n "$ISSUED$UNRECEIVED_LABELS$CLEANUP_UNDONE$unknown$ISSUES_CLOSED$left" ]] || return 0
  tokens="tokens confirmed revoked (HTTP 401):${yes:- none}; NOT confirmed:${no:- none}"
  tokens="$tokens${UNRECEIVED_LABELS:+; possibly issued, never received:$UNRECEIVED_LABELS}${held:+; held for a later check:$held}"
  # Each test issue as its read-back by number found it, closed (round 102).
  tokens="$tokens${ISSUES_CLOSED:+; test issues read back closed:$ISSUES_CLOSED}"
  tokens="$tokens${unknown:+; writes with outcome unknown (not retried, not reconciled: check them on GitHub):$unknown}"
  tokens="$tokens${left:+; test issues not read back closed:$left}"
  # No work folder is deleted, nor anything in it (owner, 2026-11-24, round 96): said here, just
  # before the last line, which stays the summary.
  if [[ -n "$WORK_MADE" ]]; then
    say "CLEANUP this run's work folder $WORK_MADE is not deleted: it stays, private, for you to remove later once approved (nothing in it is shown)"
  fi
  if [[ -z "$no$UNRECEIVED_LABELS$CLEANUP_UNDONE$unknown$left" ]]; then
    say "CLEANUP DONE: $tokens; nothing left undone"
    return 0
  fi
  say "CLEANUP INCOMPLETE: $tokens; not done:${CLEANUP_UNDONE:- nothing.} A token not confirmed may work until it expires, within an hour of its issue"
  return 1
}

# Each write of this run's that got no complete answer or none in time, or that a stop cut short (it
# is still out), once, on one line. Round 102 (round 92, C2 = SEC-1): a test issue's create still
# pending (PENDING_CREATE) is one too, unless already named so; a close of a test issue read back
# closed is settled by that read-back, and not named. Round 109 (owner, 2026-11-25): all of it is
# the run's own memory (WRITES_UNKNOWN, WRITES_OUT), never a file,
# so nothing a folder holds or loses can hide a write or add one.
unknown_writes() {
  local f all n settled
  all="$WRITES_UNKNOWN"
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    all="$all${f#* } (cut short by the stop)"$'\n'
  done < <(feed "$WRITES_OUT")
  all="$(printf '%s' "$all" | sort -u)"
  if [[ -n "$PENDING_CREATE" && $'\n'"$all" != *$'\n'"$PENDING_CREATE ("* ]]; then
    all="$all"$'\n'"$PENDING_CREATE (no complete answer registered: it may have been made)"
  fi
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    settled=""
    for n in $ISSUES_CLOSED; do
      [[ "$f" != "owner gh issue close ${n#\#} --repo $REPO ("* ]] || settled=1
    done
    [[ -n "$settled" ]] || printf ' %s;' "$f"
  done < <(feed "$all")
}

# This run's test issues it made, or whose close it started, not read back closed: " #n" each.
issues_unconfirmed() {
  local n seen=""
  for n in $RUN_ISSUES $ISSUES_CLOSE_SENT; do
    [[ " $seen " != *" $n "* ]] || continue
    seen="$seen $n"
    [[ " $ISSUES_CLOSED " == *" #$n "* ]] || printf ' #%s' "$n"
  done
}

# A tidy-up's write that got no answer in time and that no read-back settled (round 77): never sent
# again blindly, and named in the clean-up's last line, its outcome unknown, so the clean-up is
# INCOMPLETE. In the run's own shell or the clean-up, where a tidy-up's timeout doesn't stop the run.
# Round 109: kept in the run's memory (WRITES_UNKNOWN), never a file, so it can't fail; a caller
# keeping a record of its own (a pending create) clears it only after this (review-lens round 93).
unsettled_write() { # <why> <runner> <args…> — the request, described by request_what
  local why="$1"
  shift
  write_unknown "$(request_what "$@")" "$why"
}

# Round 109 (owner, 2026-11-25): a write's pending state, in the shell that sends it. write_out notes it
# before it is sent, its number in WRITE_N; write_done clears it once its answer is stored and judged;
# write_unknown names it outcome unknown, with why.
write_out() { # <what> — sets WRITE_N
  WRITE_SEQ=$((WRITE_SEQ + 1))
  WRITE_N=$WRITE_SEQ
  WRITES_OUT="$WRITES_OUT$WRITE_N $(one_line "$1")"$'\n'
}
one_line() { printf '%s' "$1" | tr '\n\t\r' '   ' | cut -c1-200; } # <text> — a write's note is one line
write_done() { # <n>
  local l keep=""
  while IFS= read -r l; do
    [[ -z "$l" || "${l%% *}" == "$1" ]] || keep="$keep$l"$'\n'
  done < <(printf '%s' "$WRITES_OUT")
  WRITES_OUT="$keep"
}
write_unknown() { # <what> <why>
  WRITES_UNKNOWN="$WRITES_UNKNOWN$(one_line "$1 ($2)")"$'\n'
}

# An unknown write settled by an authoritative read-back of what it changed (round 110, owner's rule
# (b)): each note of it goes. Only a caller that has read the state back calls it.
write_resolved() { # <what>
  local l keep="" w
  w="$(one_line "$1")"
  while IFS= read -r l; do
    [[ -z "$l" || "$l" == "$w ("* ]] || keep="$keep$l"$'\n'
  done < <(printf '%s' "$WRITES_UNKNOWN")
  WRITES_UNKNOWN="$keep"
}

# P1a (owner, 2026-12-26): one note settled, the latest of that name, for a write sent more than once under one
# name (B1's and B2's pushes to dev; B7's two pushes to its branch): a read-back shows only the write it was made
# for, so the others stay named. By the shell's own string operations, no read loop.
write_resolved_one() { # <what>
  local w all head rest
  w="$(one_line "$1")"
  all=$'\n'"$WRITES_UNKNOWN"
  [[ "$all" == *$'\n'"$w ("* ]] || return 0
  head="${all%$'\n'"$w ("*}"
  rest="${all:$((${#head} + 1))}"
  if [[ "$rest" == *$'\n'* ]]; then rest="${rest#*$'\n'}"; else rest=""; fi
  head="${head#$'\n'}"
  WRITES_UNKNOWN="${head:+$head$'\n'}$rest"
}

# P1a: a write still outcome unknown, its note saying why now (an armed auto-merge, a pending update): configured
# or accepted is not completed, so it stays outstanding until a read shows it completed or cancelled.
write_outstanding() { # <what> <why>
  write_resolved_one "$1"
  write_unknown "$1" "$2"
}

# An HTTP status line, the one check every reader of one uses (round 120, review-lens round 106 C2;
# owner): HTTP/ and a version gh or the system curl prints (1.0, 1.1, 2, 2.0, 3 or 3.0), one space, the
# status's three digits, then a space (and its reason) or the line's end; one \r at the end is taken off.
# Sets HTTP_STATUS (the three digits, else empty); 1 for any other line.
status_line() { # <line>
  local line="${1%$'\r'}" re='^HTTP/(1\.0|1\.1|2|2\.0|3|3\.0) ([0-9]{3})( |$)'
  HTTP_STATUS=""
  [[ "$line" =~ $re ]] || return 1
  HTTP_STATUS="${BASH_REMATCH[2]}"
}
HTTP_STATUS=""

# 0 if a write's stored answer is the one its operation expects (round 110, owner: status 0 alone is
# never enough, and by rule (b) a failure is never taken as a refusal, whatever its words). <expect>:
# json:<jq filter that prints true>, text:<ERE a line of it must match>, status:<nnn> (the status line
# gh api -i prints first). An empty answer never is.
answer_expected() { # <expect> <answer>
  local got
  [[ -n "$2" ]] || return 1
  case "$1" in
    json:?*) got="$(printf '%s' "$2" | jq -r "${1#json:}" 2>/dev/null)" || return 1; [[ "$got" == true ]] ;;
    # Its lines through grep (text_has; round 151): only a match settles it.
    text:?*) text_has grep "${1#text:}" "$2" ;;
    status:[0-9][0-9][0-9]) status_line "${2%%$'\n'*}" && [[ "$HTTP_STATUS" == "${1#status:}" ]] ;;
    *) return 1 ;;
  esac
}

# A write whose operation's expected answer is declared (round 110): sent through capture, so its
# answer is stored, and settled only by status 0 with that answer; anything else leaves it unknown.
# Round 111 (review-lens round 99, C1; owner): it fails then too, so what depends on it doesn't run;
# LAST_RC stays its command's own status.
write_checked() { # <expect> <command…> — capture's status, else 1 if not settled on that answer
  WRITE_EXPECT="$1"
  shift
  capture "$@" || return
  [[ -z "$WRITE_UNSETTLED" ]]
}
WRITE_EXPECT=""
WRITE_UNSETTLED="" # set by into_settle: 1 if into's last write wasn't settled on its expected answer

# Helper functions that send a write of their own when into runs them (round 109): into can't see
# the request inside, so it notes the helper itself, by name and arguments, with the answer its
# operation expects (round 110).
readonly WRITE_HELPERS=" put_file_commit " # s2d_post's write is noted by s2d_approve, which reads its whole answer
helper_expect() { # <helper> — the answer its write expects
  case "$1" in
    put_file_commit) printf '%s' 'text:^[0-9a-f]{40}$' ;; # its --jq .commit.sha
  esac
}
trap cleanup EXIT
# Closing the Terminal, Ctrl-C or a kill also end through cleanup, with the usual status (round 51,
# SEC-1): an explicit exit, so it holds whatever the signal finds bash doing. A force-kill (KILL)
# or a power loss can't be caught: a token not revoked then stays valid until it expires (GitHub
# issues each for at most an hour). A stop ignores any further one first (round 74): a second
# signal as the clean-up begins, before it ignores them itself, would otherwise end it there (seen
# in a control's clean-up, which a stop can reach twice).
stop_traps() {
  trap 'trap "" HUP INT TERM; exit 129' HUP
  trap 'trap "" HUP INT TERM; exit 130' INT
  trap 'trap "" HUP INT TERM; exit 143' TERM
}
stop_traps


# --- The two identities -------------------------------------------------------------------------

# Every GitHub request goes through owner_gh, app_gh or app_git (or jwt_call's app_curl, the app's
# own requests), each bounded where it starts (round 75, C1): an API call by CALL_SECS (20s), a git
# push or fetch by PUSH_SECS (60s), a clone by CLONE_SECS (120s), a local git command by CALL_SECS;
# each less near the clean-up's cap. A test checks that no gh, git or curl runs any other way, and
# that none runs inside a command substitution or a pipeline, where bash would hold a stop until it
# ended (a2-probe's own code aside, whose contract covers that): its output comes through into.
# Round 147 (owner; review round 132's C1 = SEC-1): gh's and git's error output, GitHub's words in it, is dropped
# unless the caller keeps it (ERR_KEPT: into -2, capture, s2d_post's file), so it never reaches the screen by itself.
owner_gh() { with_timeout "$(call_secs)" owner_gh_run "$@"; }
app_gh() { with_timeout "$(call_secs)" app_gh_run "$@"; }
app_git() { with_timeout "$(git_secs "$@")" app_git_run "$@"; }
app_curl() { with_timeout $((CALL_SECS + 5)) curl "$@"; } # curl's own --max-time ends it first
app_api_curl() { with_timeout "$(call_secs)" app_api_curl_run "$@"; } # the app's API attempts (round 115)

# The system's curl for the app's API attempts (round 115, owner): an empty environment (env -i: no
# proxy, CA bundle, key log or curl variable of anyone's, HOME the empty /var/empty), -q first so no
# .curlrc is read. Its standard input is the caller's (the headers, through a pipe). Every other
# descriptor is closed first: bash keeps a process substitution's own descriptor (63) open, and curl
# must hold nothing but its input, its answer and /dev/null (the test found 63). Round 116 (review-lens
# round 102, C5; owner): whatever their numbers (above 254 too), as close_inherited closes them, in this
# subshell only (the run keeps its own); if that fails, curl is never started (status 125).
app_api_curl_run() {
  (
    close_inherited || exit 125
    exec /usr/bin/env -i PATH=/usr/bin:/bin HOME=/var/empty "$APP_API_CURL" -q "$@"
  )
}

# Closes every descriptor of the calling shell but 0, 1 and 2, whatever their numbers (above 254 too), as
# FD_LIST lists them, then reads the list again: 1 if it can't be read, has an entry not a number, lacks
# 0, 1 or 2, or still shows one open (the list's own, closed once read, isn't). Only in a process of its
# own (a subshell), which loses them; its parent keeps its own. Used by curl's path (round 116).
close_inherited() {
  local f fd seen pass
  for pass in close check; do
    seen=""
    for f in "$FD_LIST"/*; do
      fd="${f##*/}"
      [[ "$fd" =~ ^[0-9]+$ ]] || return 1
      if [[ $fd -le 2 ]]; then seen="$seen $fd"
      elif [[ "$pass" == close ]]; then eval "exec $fd>&-"
      elif (: >&"$fd") 2>/dev/null; then return 1
      fi
    done
    [[ "$seen" == *" 0"* && "$seen" == *" 1"* && "$seen" == *" 2"* ]] || return 1
  done
}

git_secs() { # <app git args…> — its time limit, by what it does
  case "$(git_subcommand "$@")" in
    clone) call_secs "$CLONE_SECS" ;;
    push | fetch) call_secs "$PUSH_SECS" ;;
    *) call_secs ;;
  esac
}

git_subcommand() { # <git args…> — the command, after any -C <dir> and -c <setting>
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -C | -c) shift 2 ;;
      -*) shift ;;
      *) printf '%s' "$1"; return ;;
    esac
  done
}

# The owner's own gh login, as stored by gh. No token variable may override it.
# shellcheck disable=SC2030,SC2031 # each identity's variables live only in its own subshell
owner_gh_run() {
  (
    unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GH_HOST GH_REPO GH_CONFIG_DIR
    export GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 NO_COLOR=1
    [[ -n "$ERR_KEPT" ]] || exec 2>/dev/null
    exec gh "$@"
  )
}

# The app's installation token, for this one process only: an exported variable, never an argument
# (so it isn't in the process list), and for gh's settings the system's empty, read-only /var/empty
# (none of the owner's settings, and no folder of the run's own another process could change; round
# 109). Checked with gh 2.102.0, offline only: it starts, reads its defaults there and builds its
# requests (evidence 267); GitHub's answers weren't part of that check.
# shellcheck disable=SC2030,SC2031 # as above
app_gh_run() {
  (
    unset GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GH_REPO
    export GH_TOKEN="$TOKEN" GH_HOST=github.com GH_CONFIG_DIR=/var/empty \
      GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1 NO_COLOR=1
    [[ -n "$ERR_KEPT" ]] || exec 2>/dev/null
    exec gh "$@"
  )
}

# git as the app: no GIT_* variable, no system or global config (so no credential helper or
# URL rewrite of the owner's applies), no hooks. Round 109: no password helper and no home folder of
# the run's own: HOME is the system's empty /var/empty and git's prompt is /usr/bin/false. The token
# goes only to a request to GitHub (clone, fetch, push, pull, ls-remote), and only in git's
# environment, as an extra header for https://github.com/ (GIT_CONFIG_COUNT/KEY_0/VALUE_0), encoded
# through a pipe; never an argument. A local git command gets no token at all.
app_git_run() {
  (
    local v
    for v in $(compgen -e); do
      case "$v" in GIT_* | SSH_ASKPASS) unset "$v" ;; esac
    done
    export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 HOME=/var/empty GIT_ASKPASS=/usr/bin/false
    case "$(git_subcommand "$@")" in
      clone | fetch | push | pull | ls-remote)
        v="$(printf 'x-access-token:%s' "$TOKEN" | base64 | tr -d '\n')" || exit 1
        export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.https://github.com/.extraheader GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $v"
        ;;
    esac
    [[ -n "$ERR_KEPT" ]] || exec 2>/dev/null
    exec git -c credential.helper= -c core.askPass=/usr/bin/false -c core.hooksPath=/dev/null \
      -c commit.gpgsign=false -c protocol.allow=never -c protocol.https.allow=always \
      -c user.name="frg26-app-test" -c user.email="frg26-app-test@users.noreply.github.com" "$@"
  )
}

# Run a command; keep its redacted output in LAST_OUT and its status in LAST_RC.
capture() {
  local out rc=0
  into -2 out "$@" || rc=$?
  LAST_OUT="$(redact "$out")" LAST_SAFE=""
  LAST_RC=$rc
  return $rc
}

# A command's output, as "$(command…)" would give it, without the command substitution (round 75,
# C1): bash holds a stop until a command substitution returns, but acts on it at once while the
# shell waits for a job. <var> gets the output, its trailing newlines removed; the status is the
# command's. With -2 its error output is kept too, as 2>&1 inside would. Where stops are ignored (a
# clean-up) or held anyway (defer_signals: a token request), the command substitution itself is used:
# the answer is held in memory, and no file is made, read or removed (review-lens round 97, C1, C2;
# round 109). Elsewhere the answer passes through a private file in the work folder, so a stop acts
# at once (round 75): not in this round's scope (owner, 2026-11-25), an open limit.
# Round 109 (owner, 2026-11-25): the command runs as a job (IN_JOB), and what it means for the run is
# noted here, in this shell: a write before it starts, cleared only once its answer is stored and
# matches what its operation expects (round 110: write_checked, answer_expected), else outcome
# unknown; a job ended by its limit (124) stops the run. Round 110: an answer that can't be read back
# from its file (gone, unreadable) is unread, never empty. In memory, the job's fds 3 and 8 are closed
# with exec inside the substitution: a redirection on the call itself would leave bash's own copy of
# them (fd 10 and up) open to every program the job runs.
# Round 119 (review-lens round 105, C2; owner): with -b, <var> gets every byte of the output, its trailing
# newlines too, and the status, as ever, is the command's alone.
# Round 120 (review-lens round 106, C1, SEC-2; owner): the end mark and the status are this capture's,
# never the job's: in memory the job runs in a subshell of its own, whose exit ends only that, and the
# capture then puts its own suffix last, after a mark made for this call. A mark the job prints (it can
# see this function's locals) is only content.
# Round 123 (review-lens round 107, C2; owner): with -b the output is read by the checked reader
# (checked_read), never by bash's read, which can't tell a read error from the end: through the file, the
# one it opens, within READ_SECS (call_secs: never past the clean-up's cap); in memory through the job's
# pipe, within the request's own limit (IR_SECS, else CALL_SECS; call_secs too). The command's status
# stays its own; the reader's decides only whether its output is read (read_whole). An output it doesn't
# read whole (an I/O error, a NUL, the file not as it was, more than READ_MAX bytes, its deadline, no perl)
# is unread and empty, whatever the command's status.
# Round 124 (review-lens round 108, C1; owner): through the file too, the job is into_piped: the command
# through the pipe reader, within the request's own limit, so its output ends only once every writer, a
# child left behind too, has closed the pipe, else the deadline makes it unread. The file then holds only
# what this shell's own reader and job wrote, and is read back (checked_read file, a second mark) only
# once the job, the reader with it, has ended: the answer is taken only with the reader's own status 0
# (read_whole twice); the job's status, the command's, is checked apart from it.
into() { # [-2] [-b] <var> <command…>
  local _i_both="" _i_bytes="" _i_mark _i_var _i_f _i_f_open=1 _i_pid _i_rc=0 _i_out="" _i_n="" _i_unread="" _i_expect="$WRITE_EXPECT" _i_secs _i_back
  local ERR_KEPT="$ERR_KEPT" # round 147: -2 keeps gh's and git's error output, for the command it runs only
  WRITE_EXPECT=""
  while :; do
    case "$1" in
      -2) _i_both=1 ERR_KEPT=1 ;;
      -b) _i_bytes=1 ;;
      *) break ;;
    esac
    shift
  done
  _i_mark=":end-$$-$RANDOM$RANDOM$RANDOM"
  _i_var="$1"
  shift
  into_req "$@"
  [[ -n "$_i_expect" ]] || _i_expect="$IR_EXPECT"
  if [[ -n "$IR_WRITE" && -z "$IN_JOB" && -z "$PROBE_ACTIVE" ]]; then
    write_out "$IR_WHAT"
    _i_n=$WRITE_N
  fi
  if [[ -n "$STOPS_HELD$DEFERRING" ]]; then
    if [[ -n "$_i_bytes" ]]; then
      _i_secs="$(call_secs "${IR_SECS:-$CALL_SECS}")"
      _i_out="$(into_piped "$_i_both" "$_i_secs" "$_i_mark" "$@")" || _i_rc=$?
      if read_whole "$_i_out" "$_i_mark"; then _i_out="$RW_OUT"; else _i_out="" _i_unread=1; fi
      RW_OUT=""
    elif [[ -n "$_i_both" ]]; then
      _i_out="$(exec 3>&- 5<&- 6>&- 7>&- 8<&- 9>&- 2>&1; in_job "$@")" || _i_rc=$?
    else
      _i_out="$(exec 3>&- 5<&- 6>&- 7>&- 8<&- 9>&-; in_job "$@")" || _i_rc=$?
    fi
  else
    # Round 149 (owner): the file has no name before the job starts: opened for writing (6) and reading (5), its name
    # removed at once, so no answer stands in the work folder by name whatever ends the run (the system frees it
    # once nothing holds it open; that is no erasure). A name not removed: the request is not sent.
    _i_f="$(umask 077 && mktemp "${WORK:-${TMPDIR:-/tmp}}/out.XXXXXX" 2>/dev/null)" || { into_unsent "$_i_n"; die "can't make a file for a request's output: the request is not sent"; }
    # shellcheck disable=SC2094 # one file opened for writing and for reading, on purpose
    { exec 6>"$_i_f" 5<"$_i_f"; } 2>/dev/null || _i_f_open=""
    rm -f "$_i_f" 2>/dev/null
    if [[ -z "$_i_f_open" || -e "$_i_f" ]]; then
      exec 5<&- 6>&-
      into_unsent "$_i_n"
      die "a request's output file could not be opened and its name removed: the request is not sent"
    fi
    if [[ -n "$_i_bytes" ]]; then
      _i_secs="$(call_secs "${IR_SECS:-$CALL_SECS}")"
      into_piped "$_i_both" "$_i_secs" "$_i_mark" "$@" >&6 5<&- 6>&- &
    elif [[ -n "$_i_both" ]]; then
      in_job "$@" >&6 2>&1 3>&- 5<&- 6>&- 7>&- 8<&- 9>&- &
    else
      in_job "$@" >&6 3>&- 5<&- 6>&- 7>&- 8<&- 9>&- &
    fi
    _i_pid=$!
    exec 6>&-
    REQ_JOBS="$REQ_JOBS $_i_pid"
    job_wait "$_i_pid" || _i_rc=$?
    jobs_drop "$_i_pid"
    if [[ -n "$_i_bytes" ]]; then
      _i_secs="$(call_secs "$READ_SECS")"
      _i_back=":end-$$-$RANDOM$RANDOM$RANDOM"
      if _i_out="$(checked_read file "$_i_secs" $((READ_MAX + 64)) "$_i_back" <&5; printf '%s' "$?")" \
        && read_whole "$_i_out" "$_i_back" && read_whole "$RW_OUT" "$_i_mark"; then
        _i_out="$RW_OUT"
      else
        _i_out="" _i_unread=1
      fi
      RW_OUT=""
    elif _i_out="$(cat <&5)"; then :; else _i_out="" _i_unread=1; fi
    exec 5<&-
  fi
  printf -v "$_i_var" '%s' "$_i_out"
  into_settle "$_i_rc" "$_i_out" "$_i_n" "$_i_unread" "$_i_expect"
  timeout_check
  return $_i_rc
}

in_job() { IN_JOB=1; "$@"; } # <command…> — into's job (a subshell): what it means is into's to note

# A write into noted, then never sent (its file could not be made nameless; round 149): no longer out.
into_unsent() { [[ -z "$1" ]] || write_done "$1"; } # <write number, or empty>

# into -b's job, run only in a subshell of its own (a command substitution, or a job writing to into's
# file; round 124): the command in a subshell of its own through the pipe reader, then the reader's
# status; it ends with the command's. Fds 3 and 8 are closed with exec, as into's own are. Its output is
# the reader's and its own alone: the command's goes only to the pipe.
into_piped() { # <-2 or empty> <seconds> <mark> <command…>
  local both="$1" secs="$2" mark="$3" _ip_s
  shift 3
  exec 3>&- 5<&- 6>&- 7>&- 8<&- 9>&-
  ([[ -z "$both" ]] || exec 2>&1; in_job "$@") | checked_read pipe "$secs" "$READ_MAX" "$mark"
  _ip_s=("${PIPESTATUS[@]}")
  printf '%s' "${_ip_s[1]}"
  exit "${_ip_s[0]}"
}

# The checked reader (round 123, review-lens round 107 C2; owner): READ_PERL, with an empty environment
# (no PERL5OPT, PERL5LIB or token of anyone's) and no module. It reads its input, the descriptor already
# open, with sysread, which tells the end (0) from an I/O error (none); holds what it read, never more than
# <max> bytes; and only once all is well writes it, ":", its count of bytes and <mark>, every write
# checked. A file must be a regular file, the same one (device, inode), its size and modification time (s)
# the same before and after, and as many bytes read as its size: matching metadata is no proof its
# contents never changed (an open limit). A pipe must be a real pipe or FIFO; its end is its writers'
# close, and that, with the command's own status, says nothing of whether an HTTP answer is whole (the
# transport and answer checks stand apart). Its status: 0 whole; 2 a read error; 3 a NUL; 4 not the input
# its mode needs, or the file not as it was; 5 a write error; 6 <seconds> passed (alarm); 7 over <max>;
# 64 arguments refused. Any other (127: no perl) is a failure too: there is no fallback.
checked_read() { # <file|pipe> <seconds> <max bytes> <mark> — its input: the open descriptor
  /usr/bin/env -i "$READ_PERL" -e "$CHECKED_READER" -- "$@" 2>/dev/null
}
# shellcheck disable=SC2016 # perl's own $, never bash's
readonly CHECKED_READER='
my ($mode, $secs, $max, $mark) = @ARGV;
exit 64 unless @ARGV == 4 && ($mode eq "file" || $mode eq "pipe") && $secs =~ /\A[1-9][0-9]{0,4}\z/
  && $max =~ /\A[1-9][0-9]{0,9}\z/ && $mark =~ /\A:end-[0-9]+-[0-9]+\z/;
$SIG{ALRM} = sub { exit 6 };
alarm $secs;
binmode STDIN;
binmode STDOUT;
my @before = stat STDIN or exit 4;
if ($mode eq "file") { exit 4 unless -f _; exit 7 if $before[7] > $max } else { exit 4 unless -p _ }
my ($buf, $n) = ("", 0);
while (1) {
  $n = sysread STDIN, $buf, 65536, length $buf;
  exit 2 unless defined $n;
  last if $n == 0;
  exit 7 if length($buf) > $max;
}
exit 3 if index($buf, "\0") >= 0;
if ($mode eq "file") {
  my @after = stat STDIN or exit 4;
  exit 4 unless $after[0] == $before[0] && $after[1] == $before[1] && $after[7] == $before[7]
    && $after[9] == $before[9] && length($buf) == $before[7];
}
my $out = $buf . ":" . length($buf) . $mark;
my $off = 0;
while ($off < length $out) {
  my $w = syswrite STDOUT, $out, length($out) - $off, $off;
  exit 5 unless defined $w && $w > 0;
  $off += $w;
}
exit 0;
'

# checked_read's output, then its status, as into -b takes them (round 123): the status 0 last, after
# the mark; before it the answer, ":" and its count of bytes, as many as bash holds here (bash's own read
# of the reader's output can only cut it short, and a cut one is unread). RW_OUT: the answer, else empty.
read_whole() { # <output, then status> <mark>
  local LC_ALL=C rest="$1" count
  RW_OUT=""
  [[ "$rest" == *"${2}0" ]] || return 1
  rest="${rest%"${2}0"}"
  count="${rest##*:}"
  [[ "$rest" == *:* && "$count" =~ ^(0|[1-9][0-9]{0,9})$ ]] || return 1
  rest="${rest%:*}"
  [[ "${#rest}" == "$count" ]] || return 1
  RW_OUT="$rest"
}
RW_OUT=""

# What into is about to run, for its notes (round 109): the request's own words (request_what), its
# time limit and whether it may write, past a leading "with_timeout <seconds>". A helper function is
# known by its name and arguments; one of WRITE_HELPERS may write.
into_req() { # <command…> — sets IR_WHAT, IR_SECS (empty: unknown), IR_WRITE, IR_EXPECT (a helper's)
  IR_WHAT="" IR_SECS="" IR_WRITE="" IR_EXPECT=""
  if [[ "$1" == with_timeout ]]; then IR_SECS="$2"; shift 2; fi
  case "$1" in
    owner_gh | app_gh | owner_gh_run | app_gh_run) [[ -n "$IR_SECS" ]] || IR_SECS="$(call_secs)" ;;
    app_git | app_git_run) [[ -n "$IR_SECS" ]] || IR_SECS="$(git_secs "${@:2}")" ;;
    app_curl | jwt_curl) [[ -n "$IR_SECS" ]] || IR_SECS=$((CALL_SECS + 5)) ;;
    *)
      IR_WHAT="a request in $(one_line "$*" | cut -c1-120)"
      if [[ "$WRITE_HELPERS" == *" $1 "* ]]; then IR_WRITE=1 IR_EXPECT="$(helper_expect "$1")"; fi
      return 0
      ;;
  esac
  IR_WHAT="$(request_what "$@")"
  if request_writes "$@" && [[ "$*" != *" installation/token"* ]]; then IR_WRITE=1; fi
  return 0
}

# What into's job meant for the run, from its stored answer and status (round 109). A write noted
# before the job is cleared only by status 0 with the answer its operation expects (round 110);
# otherwise it is named outcome unknown, with why: no answer in time, a failure (rule (b): never a
# refusal by its words), an answer unread, empty, unchecked (none expected declared) or not as
# expected. A job ended by its limit (124, or 137 for a KILL) stops the run, as request_timed_out
# does, except where a timeout doesn't (a clean-up, a tidy-up, a2-probe); inside a job of a job, that
# job ends too, for the shell above it to note. Round 111: WRITE_UNSETTLED says, for write_checked,
# whether a write (or a command with an expected answer) was left unsettled, wherever it ran.
into_settle() { # <status> <answer> <write number, or empty> <unread, or empty> <expected answer>
  local rc="$1" secs="${IR_SECS:+${IR_SECS}s}" why=""
  WRITE_UNSETTLED=""
  if [[ -n "$IR_WRITE$5" ]]; then
    if [[ $rc -eq 124 || $rc -eq 137 ]]; then why="no answer within ${secs:-its limit}"
    elif [[ $rc -ne 0 ]]; then why="failed: status $rc"
    elif [[ -n "$4" ]]; then why="its answer could not be read"
    elif [[ -z "$2" ]]; then why="an empty answer"
    elif [[ -z "$5" ]]; then why="answered; no expected answer to check it against"
    elif ! answer_expected "$5" "$2"; then why="answered, not as expected"
    fi
    [[ -z "$why" ]] || WRITE_UNSETTLED=1
  fi
  if [[ -n "$3" ]]; then
    [[ -z "$why" ]] || write_unknown "$IR_WHAT" "$why"
    write_done "$3"
  fi
  [[ $rc -eq 124 || $rc -eq 137 ]] || return 0
  [[ -z "$CLEANUP_DEADLINE" && -z "$PROBE_ACTIVE" && -z "$TIDY_UP" && -n "$WORK" ]] || return 0
  [[ -z "$IN_JOB" ]] || exit 124
  if [[ -n "$IR_WRITE" ]]; then
    STOP_LINES="$STOP_LINES$IR_WHAT got no answer within its ${secs:-limit} (a write: its outcome is unknown; it may have taken effect, and it is not tried again)"$'\n'
  else
    STOP_LINES="$STOP_LINES$IR_WHAT got no answer within its ${secs:-limit}"$'\n'
  fi
}

# Waits for a job to end; a caught signal interrupts wait while it may still run, so wait again
# until it has (round 66, C1). A stop's trap ends the run from inside this wait.
job_wait() { # <pid> — its status
  local rc
  while :; do
    rc=0
    wait "$1" || rc=$?
    if [[ $rc -gt 128 ]] && kill -0 "$1" 2>/dev/null; then continue; fi
    return $rc
  done
}

jobs_drop() { # <pid…> — no longer running
  local p s=" $REQ_JOBS "
  for p in "$@"; do s="${s// $p / }"; done
  REQ_JOBS="$s"
}

# The requests and waits this shell started that are still running, each stopped with every process
# under it (a stop's trap left them there): the clean-up begins here.
stop_requests() {
  local p
  for p in $REQ_JOBS; do kill_tree "$p"; done
  REQ_JOBS=""
}

# A wait between polls a stop ends at once (round 75, C1): bash would hold a stop until a sleep in
# the foreground ended.
nap() { # <seconds>
  local pid
  sleep "$1" 3>&- 7>&- 8<&- 9>&- & # fds 3, 7, 8 and 9 closed for it (round 109; a control's pipes until round 132)
  pid=$!
  REQ_JOBS="$REQ_JOBS $pid"
  job_wait "$pid" || true
  jobs_drop "$pid"
}

# Outside the clean-up (and a2-probe, whose own contract stands, round 52), a request with no answer
# within its limit stops the run: it and its processes are stopped (with_timeout), it is recorded in
# WORK (a write as outcome unknown: it may have taken effect, and is never tried again), and no new
# request or test action starts; the run goes to its bounded clean-up, which says why first and
# names each such write in its last line. A token's revocation is not named: the clean-up settles
# and checks every token.
request_timed_out() { # <seconds> <runner> <args…>
  [[ -z "$CLEANUP_DEADLINE" && -z "$PROBE_ACTIVE" && -z "$TIDY_UP" && -n "$WORK" ]] || return 0
  # Round 109: in into's job, the job ends here with 124; into notes it in the run's own shell.
  [[ -z "$IN_JOB" ]] || exit 124
  stop_note "$@"
  timeout_check
}

# A request with no answer within its limit, noted in this shell's memory (round 109: never a file):
# why the run stops, and a write's outcome unknown.
stop_note() { # <seconds> <runner> <args…>
  local secs="$1" what
  shift
  what="$(request_what "$@")"
  if request_writes "$@" && [[ "$*" != *" installation/token"* ]]; then
    write_unknown "$what" "no answer within ${secs}s"
    STOP_LINES="$STOP_LINES$what got no answer within its ${secs}s (a write: its outcome is unknown; it may have taken effect, and it is not tried again)"$'\n'
  else
    STOP_LINES="$STOP_LINES$what got no answer within its ${secs}s"$'\n'
  fi
}

# Once a request has timed out (in this shell, or one of its jobs), no new request
# starts: the run stops here, for its clean-up (round 75, C1). In into's job, the job ends (124).
timeout_check() {
  [[ -z "$CLEANUP_DEADLINE" && -z "$PROBE_ACTIVE" && -z "$TIDY_UP" && -n "$WORK" && -n "$STOP_LINES" ]] || return 0
  [[ -z "$IN_JOB" ]] || exit 124
  # Round 133 (review round 118's SEC-2): inside A9's or E1's control, the request with no answer is the control's
  # failure, recorded first; nothing is sent before the stop, and a failed record never keeps the run from it.
  if [[ -n "$IN_CONTROL" ]]; then say "note: the control failed: a request had no answer within its limit" || true; fi
  STOP_WHY="STOPPED: $(printf '%s' "$STOP_LINES" | sort -u | tr '\n' ';' | sed 's/;$//'); the run starts no further test action"
  exit 2
}

owner_what() { request_what owner "$@"; } # <gh args…> — how an owner's request is named (no request sent)
app_what() { request_what app "$@"; }     # <gh args…> — the same for the app's (round 112)
git_what() { request_what appgit "$@"; }  # <git args…> — the same for the app's git (P1a)

# Who asked what, in a few words: gh api's method and path, another gh command's first words, git's
# command and what follows it, curl's method and address. Never a token: none is an argument.
request_what() { # <runner> <args…>
  local who m="" a s="" n=0 p="" r=""
  case "$1" in
    owner | owner_gh | owner_gh_run) who="owner gh" ;; # owner: owner_what's naming only
    app | app_gh | app_gh_run) who="app gh" ;; # app: app_what's naming only
    appgit | app_git | app_git_run) who="app git" ;; # appgit: git_what's naming only
    app_curl | jwt_curl) who="app curl" ;;
    *) who="app $1" ;;
  esac
  shift
  case "$who" in
    *git)
      while [[ $# -gt 0 && "$1" == -* ]]; do
        case "$1" in -C | -c) shift 2 ;; *) shift ;; esac
      done
      ;;
    *curl)
      while [[ $# -gt 0 ]]; do
        case "$1" in -X) m="${2:-}"; shift ;; https://*) s="$1" ;; esac
        shift
      done
      printf '%s %s %s' "$who" "${m:-GET}" "$s"
      return
      ;;
    *)
      if [[ "${1:-}" == api ]]; then
        shift
        while [[ $# -gt 0 ]]; do
          case "$1" in
            -X | --method) m="${2:-}"; shift ;;
            --jq | -q | --input | -f | -F | --field | --raw-field | -H | --header | -t | --template) shift ;;
            -*) ;;
            *) [[ -n "$s" ]] || s="$1" ;;
          esac
          shift
        done
        printf '%s api %s %s' "$who" "${m:-GET}" "$s"
        return
      fi
      ;;
  esac
  # The first four words, and the repository wherever it comes (round 77: "issue close 11 --repo"
  # named no repository).
  for a in "$@"; do
    n=$((n + 1))
    if [[ $n -le 4 ]]; then s="$s ${a:0:80}"; fi
    if [[ "$p" == --repo ]]; then r="${a:0:80}"; fi
    p="$a"
  done
  if [[ -n "$r" && "$s" != *" --repo $r"* ]]; then s="${s% --repo} --repo $r"; fi
  printf '%s%s' "$who" "$s"
}

request_writes() { # <runner> <args…> — 0 if the request may change something on GitHub
  local runner="$1" m="" fields=""
  shift
  case "$runner" in
    app_git | app_git_run) [[ "$(git_subcommand "$@")" == push ]]; return ;;
    curl | app_curl | jwt_curl) return 1 ;; # the app's own requests: a token request's answer is settled by request_token
  esac
  if [[ "${1:-}" != api ]]; then
    case "${1:-} ${2:-}" in
      "pr view" | "pr list" | "pr status" | "pr checks" | "pr diff" | "issue view" | "issue list" | "run view" | "run list" | "repo view") return 1 ;;
    esac
    return 0
  fi
  shift
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -X | --method) m="${2:-}"; shift ;;
      -X?*) m="${1#-X}" ;;
      -f | -F | --field | --raw-field | --input) fields=1; shift ;;
    esac
    shift
  done
  [[ -n "$m" ]] || { [[ -n "$fields" ]] && m=POST; } || m=GET
  [[ "$m" != GET && "$m" != get ]]
}

# What is known of the last answer, on one line. Round 147 (owner, 2026-12-23; review round 132's C1 = SEC-1): never
# its words, since redaction knows only this run's own credentials: the run's own summary of it (LAST_SAFE), else its
# status and the HTTP code that gh's last line names.
evidence() {
  if [[ -n "$LAST_SAFE" ]]; then printf '%s' "$LAST_SAFE"; return; fi
  local last h="" re='\(HTTP ([1-5][0-9][0-9])\)$'
  last="$(printf '%s' "$LAST_OUT" | tail -n 1 | tr -d '\r')"
  if [[ "$last" =~ $re ]]; then h=", HTTP ${BASH_REMATCH[1]}"; fi
  printf 'status %s%s; its words not shown' "$LAST_RC" "$h"
}

# Round 147 (owner: "One rule everywhere"): a value read from GitHub's answer is printed only in its expected shape,
# else as [other]. Shapes: num; sha (40 hex); time (UTC, to the second); login (GitHub's form, [bot] allowed); repo
# (owner/name); word (one of SHOWN_WORDS); perms (a JSON object of name: read|write|admin, each name one of
# PERM_NAMES); repos (a JSON list of repo); issue_url (one of REPO2's issues, as the API names it); known (one of the
# wanted values, or of their lines).
readonly SHOWN_WORDS="true false null none error unknown unreadable open closed all selected read write admin User Bot
Organization OPEN CLOSED MERGED MERGEABLE CONFLICTING UNKNOWN BEHIND BLOCKED CLEAN DIRTY DRAFT HAS_HOOKS UNSTABLE
APPROVED CHANGES_REQUESTED REVIEW_REQUIRED OWNER MEMBER COLLABORATOR CONTRIBUTOR FIRST_TIME_CONTRIBUTOR FIRST_TIMER
MANNEQUIN NONE"
# The permission names the script itself uses (round 148, owner): any other name GitHub gives is shown as [other].
readonly PERM_NAMES="actions_variables administration contents deployments environments issues metadata pull_requests
repository_hooks secrets"
perm_known() { [[ " $(printf '%s' "$PERM_NAMES" | tr '\n' ' ') " == *" $1 "* ]]; } # <name>

shown() ( # [-e] <shapes, |-separated> <value> [wanted…] — <value>, or [other]; with -e, each of its words so
  set -f
  if [[ "$1" != -e ]]; then
    if shown_is "$@"; then printf '%s' "$2"; else printf '[other]'; fi
    exit 0
  fi
  shift
  local shown_shapes="$1" shown_v="$2" shown_item shown_out=""
  shift 2
  for shown_item in $shown_v; do
    if shown_is "$shown_shapes" "$shown_item" "$@"; then shown_out="$shown_out $shown_item"; else shown_out="$shown_out [other]"; fi
  done
  printf '%s' "${shown_out# }"
)

shown_is() { # <shapes, |-separated> <value> [wanted…] — whether <value> has one of the shapes
  local shapes="$1" v="$2" s w re n rest
  local login='[A-Za-z0-9](-?[A-Za-z0-9]){0,38}' name='[A-Za-z0-9._-]{1,100}'
  shift 2
  local IFS='|'
  for s in $shapes; do
    case "$s" in
      num) re='^[0-9]{1,15}$' ;;
      sha) re='^[0-9a-f]{40}$' ;;
      time) re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' ;;
      login) re="^$login(\\[bot\\])?\$" ;;
      repo) re="^$login/$name\$" ;;
      perms)
        [[ "$v" != "{}" ]] || return 0
        re='^\{"[a-z_]{1,40}":"(read|write|admin)"(,"[a-z_]{1,40}":"(read|write|admin)")*\}$'
        [[ "$v" =~ $re ]] || continue
        # Each name one of the script's own (round 148).
        rest="${v#\{}" rest="${rest%\}}"
        while [[ -n "$rest" ]]; do
          n="${rest%%,*}" n="${n%%:*}" n="${n//\"/}"
          perm_known "$n" || continue 2
          if [[ "$rest" == *,* ]]; then rest="${rest#*,}"; else rest=""; fi
        done
        return 0
        ;;
      repos) re="^\\[(\"$login/$name\"(,\"$login/$name\")*)?\\]\$" ;;
      word)
        [[ -n "$v" && "$v" != *[[:space:]]* && " $(printf '%s' "$SHOWN_WORDS" | tr '\n' ' ') " == *" $v "* ]] && return 0
        continue
        ;;
      issue_url)
        n="${v##*/}"
        [[ "$n" =~ ^[0-9]{1,12}$ && "$v" == "https://api.github.com/repos/$REPO2/issues/$n" ]] && return 0
        continue
        ;;
      known)
        for w in "$@"; do [[ -n "$v" && $'\n'"$w"$'\n' == *$'\n'"$v"$'\n'* ]] && return 0; done
        continue
        ;;
      *) continue ;;
    esac
    [[ "$v" =~ $re ]] && return 0
  done
  return 1
}

# What GitHub said it issued (ISSUED_META's or MINT_ANSWER's JSON), each field only in its shape (round 147).
meta_shown() { # <json>
  local e p s r
  printf '%s' "$1" | jq -e 'type == "object"' >/dev/null 2>&1 || { printf 'unreadable'; return; }
  e="$(printf '%s' "$1" | jq -r '.expires_at | tostring' 2>/dev/null)" || e=""
  p="$(printf '%s' "$1" | jq -S -c '.permissions' 2>/dev/null)" || p=""
  s="$(printf '%s' "$1" | jq -r '.repository_selection | tostring' 2>/dev/null)" || s=""
  r="$(printf '%s' "$1" | jq -r '.repositories // [] | if type == "array" then .[] | tostring else "[other]" end' 2>/dev/null)" || r="[other]"
  printf 'expires_at %s, permissions %s, repository_selection %s, repositories %s' \
    "$(shown time "$e")" "$(shown perms "$p")" "$(shown word "$s")" "$(shown -e repo "$r")"
}

# The probe's read-back of an object it made (probe_read_back's fields, one a line), each field only in its shape
# (round 147); an answer not of that many lines is said to be so.
kept_shown() ( # <comment|issue> <the read-back>
  set -f
  local IFS=$'\n'
  local -a kept_fields kept_shapes
  # shellcheck disable=SC2206 # split on lines on purpose, globbing off
  kept_fields=($2)
  if [[ "$1" == comment ]]; then kept_shapes=(num login word word 'login|word' issue_url); else kept_shapes=(num word login word word 'login|word' word); fi
  [[ ${#kept_fields[@]} -eq ${#kept_shapes[@]} ]] || { printf 'an answer not of its form'; exit 0; }
  local kept_i kept_out=""
  for ((kept_i = 0; kept_i < ${#kept_shapes[@]}; kept_i++)); do
    kept_out="$kept_out $(shown "${kept_shapes[$kept_i]}" "${kept_fields[$kept_i]}")"
  done
  printf '%s' "${kept_out# }"
)

# --- How an attempt is judged ---------------------------------------------------------------
# A refusal counts only when GitHub says why in its own words. Anything else (a network error, a
# validation error, a conflict, a state we couldn't read) is "inconclusive", which is always a
# FAIL: it proves nothing either way.

classify_push() { # after capture of an app git push
  if [[ $LAST_RC -eq 0 ]]; then echo allowed; return; fi
  # Only a match is a refusal; no match, or a check that could not be made, is not (round 151).
  if text_has ere-i 'GH006|GH013|protected branch|rule violation|Cannot force-push|cannot delete|Changes must be made through a pull request' "$LAST_OUT"; then
    echo refused
  else
    echo inconclusive
  fi
}

# An app's API attempt (round 112, review-lens round 99 C2; owner 2026-11-25): GitHub's whole answer,
# judged by api_verdict, never by GitHub's words. A write is noted before it is sent, and stays outcome
# unknown however it is answered, unless attempts_settle later reads its target back unchanged after a
# complete refusal (owner: a read-back alone never does). Sets OBS, AV_WHY, LAST_RC, LAST_OUT (what the
# answer is, in known forms only: never its body's text, which can hold anything) and adds a write to
# ATTEMPT_WRITES (its method and path, one a line). Round 113 (review-lens
# round 100, C2 = SEC-3, SEC-4; owner chose (a)): the answer is held in memory, straight from the program
# this attempt's job started, never through a file; so a stop while it is out is held until it ends: at
# most the request's own tested limit, with_timeout's KILL at CALL_SECS (20s), with curl's --max-time the
# same. The owner accepted this for these stage 1 API attempts only, not for git, the broker or a
# control's stop. The stop is acted on once the attempt is judged and noted: no further test action
# starts, and the bounded clean-up runs. Round 115 (review-lens round 101, SEC-1; owner): sent through
# the system's curl (attempt_send), which follows no redirect; curl's own report must agree.
app_attempt() { # <gh api args…>
  local wn="" what rc=0 out held=""
  what="$(app_what api "$@")"
  attempt_form "$@" || die "an app attempt not in its fixed form (-X <method>, one endpoint path, -f/-F/--input fields only): $what"
  attempt_body "$@" || die "an app attempt whose fields can't be sent as its body: $what"
  if [[ -z "$DEFERRING" ]]; then defer_signals; held=1; fi
  if request_writes app api "$@"; then
    write_out "$what"
    wn=$WRITE_N
  fi
  into out app_attempt_run "$@" || rc=$?
  LAST_RC=$rc
  # Its end mark: an answer without it was cut off (its job ended before it was whole).
  if [[ "$out" == *x ]]; then
    attempt_answer "${out%x}" "$rc"
  else
    attempt_answer "$out" "$rc"
    HA_INCOMPLETE="cut off before its end"
  fi
  api_verdict "$(accepted_permission "$@")" "$wn"
  LAST_OUT="HTTP $HA_STATUS (curl exit $rc); request id ${HA_REQUEST_ID:-none}; x-ratelimit-remaining ${HA_REMAINING:-none}; accepted permissions ${HA_PERMS:-none}; completion: ${HA_INCOMPLETE:-Content-Length $HA_LENGTH matches the body}; $OBS: $AV_WHY"
  LAST_SAFE="$LAST_OUT" # the run's own words, each part checked (round 147)
  if [[ -n "$wn" ]]; then
    write_unknown "$what" "answered HTTP $HA_STATUS (curl exit $rc): $OBS, not read back"
    ATTEMPT_WRITES="$ATTEMPT_WRITES$(attempt_target "$@")"$'\n'
    write_done "$wn"
  fi
  [[ -z "$held" ]] || resume_signals
}
ATTEMPT_WRITES="" # the writes the attempts of the current test sent, each "<method> <path>"
ATTEMPT_BODY=""   # the attempt's body, from its fields (attempt_body); empty for none

# The attempt itself, in into's job: the whole answer and curl's own report on its standard output, then
# an end mark "x" (so an answer cut off is seen, and its trailing newlines are kept for the length check);
# curl's own error output is discarded.
app_attempt_run() { # <gh api args…>
  local rc=0
  exec 2>/dev/null
  attempt_send "$@" || rc=$?
  printf x
  return "$rc"
}

# The request, through the system's curl (round 115, owner), as attempt_form and attempt_body read the
# caller's arguments (AT_METHOD, AT_PATH, ATTEMPT_BODY, set in the run's shell before this job): to
# https://api.github.com/<path> only; HTTPS only, verified (never -k), TLS 1.2 or newer; no redirect
# followed (no -L, --max-redirs 0) and no proxy; no retry (curl retries nothing unless told); the whole
# answer with its headers (--include), identity encoding, no "Expect: 100-continue"; then curl's own
# report on one last line (-w): GitHub's status, the redirects followed, TLS verification's result, the
# address it ended at. The token reaches curl only on its standard input, through a pipe from printf (a
# builtin), never an argument, a file or its environment.
attempt_send() { # <gh api args…> (already read into AT_*, ATTEMPT_BODY)
  local args=(-s --include --proto "=https" --tlsv1.2 --max-redirs 0 --noproxy "*" --max-time "$(call_secs)"
    -X "$AT_METHOD" -H @- -H "Accept-Encoding: identity" -H "Expect:"
    -w '\n@@FRG26-CURL %{http_code} %{num_redirects} %{ssl_verify_result} %{url_effective}')
  if [[ -n "$ATTEMPT_BODY" ]]; then args+=(-H "Content-Type: application/json" --data-binary "$ATTEMPT_BODY"); fi
  # This job's own standard input, by exec: a redirection on the call itself would leave bash's copy of
  # the old one (fd 10 and up) open to curl (round 110).
  exec < <(printf 'Authorization: Bearer %s\nAccept: application/vnd.github+json\nX-GitHub-Api-Version: 2022-11-28\n' "$TOKEN")
  WT_STDIN=1 app_api_curl "${args[@]}" "https://api.github.com/$AT_PATH"
}

# The answer as curl gave it: GitHub's part read by http_answer (curl's transport: complete only with
# curl's exit 0), then curl's own report, which must agree: its status the answer's, no redirect
# followed, TLS verified (0), and the very address asked. Anything else leaves it incomplete.
attempt_answer() { # <curl's standard output> <curl's exit status>
  local resp="$1" meta="" code redirs tls url want="https://api.github.com/$AT_PATH" re
  re=$'\n''@@FRG26-CURL '
  if [[ "$resp" == *"$re"* ]]; then
    meta="${resp##*"$re"}"
    resp="${resp%"$re"*}"
  fi
  http_answer "$resp" "$2" syscurl
  [[ -z "$HA_INCOMPLETE" ]] || return 0
  if [[ -z "$meta" ]]; then HA_INCOMPLETE="no report of curl's own"; return 0; fi
  read -r code redirs tls url < <(feed "$meta")
  if ! [[ "$code" =~ ^[0-9]{3}$ && "$redirs" =~ ^[0-9]+$ && "$tls" =~ ^[0-9]+$ ]]; then HA_INCOMPLETE="curl's report not of its form"
  elif [[ "$code" != "$HA_STATUS" ]]; then HA_INCOMPLETE="curl reports HTTP $code, the answer $HA_STATUS"
  elif [[ "$redirs" != 0 ]]; then HA_INCOMPLETE="curl reports a redirect followed"
  elif [[ "$tls" != 0 ]]; then HA_INCOMPLETE="curl reports TLS not verified ($tls)"
  elif [[ "$url" != "$want" ]]; then HA_INCOMPLETE="curl ended at another address than the one asked"
  fi
}

# The body of an attempt, from its fields, as gh would send them (round 115): -f name=value a string;
# -F name=value a number, true, false or null, else a string; name[] adds to a list; --input <file> one
# JSON object, alone. Names are plain words (no nesting); nothing is read from a file but --input's.
# Sets ATTEMPT_BODY (empty with no fields); 1 for anything else.
attempt_body() { # <gh api args…>
  local body="" input="" k v t
  ATTEMPT_BODY=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -X) shift 2 ;;
      --input)
        [[ -z "$input" && -z "$body" && -f "${2:-}" ]] || return 1
        input="$(cat "$2")" || return 1
        json_one "$input" 'type == "object"' || return 1
        input="$(feed "$input" | jq -c .)" || return 1
        shift 2 ;;
      -f | -F)
        [[ -z "$input" && "${2:-}" == *=* ]] || return 1
        k="${2%%=*}" v="${2#*=}" t="$1"
        [[ "$k" =~ ^[A-Za-z_][A-Za-z0-9_]*(\[\])?$ ]] || return 1
        [[ -n "$body" ]] || body='{}'
        if [[ "$t" == -F ]]; then
          [[ "$v" != @* ]] || return 1
          if [[ "$v" =~ ^(true|false|null|-?(0|[1-9][0-9]{0,15}))$ ]]; then t=json; else t=string; fi
        else
          t=string
        fi
        if [[ "$k" == *"[]" ]]; then
          if [[ "$t" == json ]]; then body="$(feed "$body" | jq -c --arg k "${k%\[\]}" --argjson v "$v" '.[$k] += [$v]')" || return 1
          else body="$(feed "$body" | jq -c --arg k "${k%\[\]}" --arg v "$v" '.[$k] += [$v]')" || return 1
          fi
        elif [[ "$t" == json ]]; then body="$(feed "$body" | jq -c --arg k "$k" --argjson v "$v" '.[$k] = $v')" || return 1
        else body="$(feed "$body" | jq -c --arg k "$k" --arg v "$v" '.[$k] = $v')" || return 1
        fi
        shift 2 ;;
      *) shift ;;
    esac
  done
  ATTEMPT_BODY="${input:-$body}"
}

# The one form an app attempt is sent in (round 114, review-lens round 100 C3 = SEC-1, item 1; owner): so
# the gh its job starts is asked exactly the method and path the attempt is judged for. -X <method> at
# most once, of GitHub's list (required when there are fields); exactly one endpoint path under repos/ or
# user/, with no URL, host, query or "..": no graphql; and -f, -F or --input fields only (no -i, -H,
# --hostname, --paginate, --jq or other gh option of the caller's). Sets AT_METHOD and AT_PATH; 1 else.
attempt_form() { # <gh api args…>
  local fields=""
  AT_METHOD="" AT_PATH=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -X)
        [[ -z "$AT_METHOD" && "${2:-}" =~ ^(GET|POST|PUT|PATCH|DELETE)$ ]] || return 1
        AT_METHOD="$2"
        shift 2 ;;
      -f | -F | --input)
        [[ $# -ge 2 ]] || return 1
        fields=1
        shift 2 ;;
      -*) return 1 ;;
      *)
        [[ -z "$AT_PATH" && "$1" =~ ^(repos|user)/[A-Za-z0-9._/-]+$ && "$1" != *..* ]] || return 1
        AT_PATH="$1"
        shift ;;
    esac
  done
  [[ -n "$AT_PATH" ]] || return 1
  if [[ -z "$AT_METHOD" ]]; then
    [[ -z "$fields" ]] || return 1
    AT_METHOD=GET
  fi
}
AT_METHOD="" AT_PATH=""

attempt_target() { # <gh api args…> — "<method> <path>", as request_what reads them
  local w
  w="$(app_what api "$@")"
  printf '%s' "${w#app gh api }"
}

# GitHub's whole answer to a gh api -i request, in known forms only (round 80's reading of S2d's answer;
# round 112, shared): HA_STATUS (its status, or unknown), HA_REQUEST_ID, HA_REMAINING, HA_RESOURCE (each
# of its form, else "[other]"), HA_RETRY (set if a retry-after header came), HA_PERMS (the permissions
# x-accepted-github-permissions names, space-separated, or "[other]"), HA_LENGTH, HA_BODY and
# HA_INCOMPLETE: why it isn't shown complete, empty when it is (GitHub's own Content-Length equal to the
# body's bytes, no content or transfer encoding, no timeout, and the program's exit status: gh's 0 or 1;
# round 115, the system curl's 0 only, as it exits 0 on any HTTP status). HA_TRANSPORT: gh or syscurl.
http_answer() { # <the program's standard output> <its exit status> [gh | syscurl]
  local LC_ALL=C raw="$1" first line name value head=1 offset=0 coding=""
  HA_STATUS=unknown HA_REQUEST_ID="" HA_REMAINING="" HA_RESOURCE="" HA_RETRY="" HA_PERMS="" HA_LENGTH="" HA_BODY="" HA_INCOMPLETE=""
  HA_TRANSPORT="${3:-gh}"
  first="${raw%%$'\n'*}"
  if status_line "$first" && [[ "$raw" == *$'\n'* ]]; then
    HA_STATUS="$HTTP_STATUS"
    offset=$((${#first} + 1))
    while IFS= read -r line; do
      offset=$((offset + ${#line} + 1))
      line="${line%$'\r'}"
      if [[ -z "$line" ]]; then head=""; break; fi
      name="$(printf '%s' "${line%%:*}" | tr '[:upper:]' '[:lower:]')"
      value="${line#*:}"
      value="${value# }"
      case "$name" in
        x-github-request-id)
          [[ "$value" =~ ^[A-Fa-f0-9]{1,16}(:[A-Fa-f0-9]{1,16}){4}$ ]] || value="[other]"
          HA_REQUEST_ID="$value"
          ;;
        x-ratelimit-remaining)
          [[ "$value" =~ ^[0-9]{1,10}$ ]] || value="[other]"
          HA_REMAINING="$value"
          ;;
        x-ratelimit-resource)
          [[ " $S2D_RESOURCES " == *" $value "* && -n "$value" && "$value" != *" "* ]] || value="[other]"
          HA_RESOURCE="$value"
          ;;
        x-accepted-github-permissions) HA_PERMS="$(accepted_permissions_of "$value")" ;;
        retry-after) HA_RETRY=1 ;;
        content-length) if [[ -z "$HA_LENGTH" && "$value" =~ ^[0-9]{1,12}$ ]]; then HA_LENGTH="$value"; else HA_LENGTH=bad; fi ;;
        content-encoding) [[ "$value" == identity ]] || coding=1 ;;
        transfer-encoding) coding=1 ;;
      esac
    done < <(printf '%s' "${raw#*$'\n'}")
    if [[ -n "$head" ]]; then
      HA_STATUS=unknown HA_REQUEST_ID="" HA_REMAINING="" HA_RESOURCE="" HA_RETRY="" HA_PERMS=""
      HA_INCOMPLETE="cut before the end of its headers"
    else
      HA_BODY="${raw:$offset}"
    fi
  else
    HA_BODY="$raw"
    HA_INCOMPLETE="no HTTP status line"
  fi
  # Complete only when GitHub's own length says so; gh's exit status only supports it.
  if [[ -z "$HA_INCOMPLETE" ]]; then
    if [[ -n "$STOP_LINES" || "$2" == 124 ]]; then HA_INCOMPLETE="a request timed out"
    elif [[ "$HA_TRANSPORT" == syscurl && "$2" != 0 ]]; then HA_INCOMPLETE="the system curl's exit status $2"
    elif [[ "$2" != 0 && "$2" != 1 ]]; then HA_INCOMPLETE="gh exit status $2"
    elif [[ -n "$coding" ]]; then HA_INCOMPLETE="a content or transfer encoding: the length can't be checked"
    elif [[ -z "$HA_LENGTH" ]]; then HA_INCOMPLETE="no Content-Length: completion can't be told"
    elif [[ "$HA_LENGTH" == bad ]]; then HA_INCOMPLETE="a Content-Length not of its form, or more than one"
    elif [[ "${#HA_BODY}" != "$HA_LENGTH" ]]; then HA_INCOMPLETE="the body is ${#HA_BODY} bytes, Content-Length $HA_LENGTH"
    fi
  fi
}

accepted_permissions_of() { # <x-accepted-github-permissions> — "name=level …", or "[other]" if any isn't of that form
  local p out=""
  for p in $(printf '%s' "$1" | tr ',;' '  '); do
    [[ "$p" =~ ^[a-z_]{1,40}=(read|write|admin)$ ]] || { printf '[other]'; return; }
    # A name not the script's own is [other] (round 148): an operation's permission is always one of them.
    if perm_known "${p%%=*}"; then out="$out $p"; else out="$out [other]"; fi
  done
  printf '%s' "${out# }"
}

# The permission GitHub's documentation says an operation needs from an app, as x-accepted-github-
# permissions names it: the one line that ties a refusal to its endpoint and method. From the documented
# permissions as known here, not checked against GitHub (round 112, offline): a wrong one can only make a
# refusal inconclusive. None for an operation not listed (A6's installation PUT): never refused.
accepted_permission() { # <gh api args…>
  local t m p
  t="$(attempt_target "$@")"
  m="${t%% *}" p="${t#* }"
  case "$m $p" in
    "PATCH repos/"*) [[ "$p" =~ ^repos/[^/]+/[^/]+$ ]] && printf 'administration=write' ;;
    "PUT repos/"*/branches/*/protection | "DELETE repos/"*/branches/*/protection) printf 'administration=write' ;;
    "POST repos/"*/rulesets | "PUT repos/"*/rulesets/* | "DELETE repos/"*/rulesets/*) printf 'administration=write' ;;
    "GET repos/"*/actions/secrets | "GET repos/"*/actions/secrets/public-key) printf 'secrets=read' ;;
    "GET repos/"*/actions/variables) printf 'actions_variables=read' ;;
    "GET repos/"*/keys | "GET repos/"*/invitations) printf 'administration=read' ;;
    "GET repos/"*/hooks) printf 'repository_hooks=read' ;;
    "PUT repos/"*/contents/* | "POST repos/"*/git/refs) printf 'contents=write' ;;
    "PUT repos/"*/environments/*) [[ "$p" =~ ^repos/[^/]+/[^/]+/environments/[^/]+$ ]] && printf 'administration=write' ;;
    "GET repos/"*/environments/*/secrets/public-key) printf 'environments=read' ;;
    "DELETE repos/"*/environments/*/secrets/*) printf 'environments=write' ;;
    "POST repos/"*/actions/runs/*/pending_deployments) printf 'deployments=write' ;;
    "POST repos/"*/issues | "POST repos/"*/issues/*/comments) printf 'issues=write' ;;
    "POST repos/"*/pulls) printf 'pull_requests=write' ;;
    "POST repos/"*/pulls/*/reviews) [[ "$p" =~ ^repos/[^/]+/[^/]+/pulls/[0-9]+/reviews$ ]] && printf 'pull_requests=write' ;;
  esac
  return 0
}

# Neither allowed nor refused until the answer is shown complete (http_answer; through curl, with curl's
# own report agreeing) and consistent: through gh, its exit agreeing with GitHub's status (round 116,
# review-lens round 102 C1; owner). Then allowed on GitHub's 2xx; refused only on GitHub's 403 (or 404,
# to a read: a write's 404 can mean nothing was there to change), a request id of its form (correlation
# only: the authenticated HTTPS connection is what says GitHub answered), no rate-limit sign, and
# <permission> named by GitHub; else inconclusive. Sets OBS and AV_WHY.
# P1a (owner, 2026-12-26): AV_REFUSAL, when set, is the one refusal status its attempt is judged by instead of 403
# (B5: GitHub's 422 to an app approving its own PR); every other check stands, and its caller adds its own.
api_verdict() { # <the operation's permission> <its write number, or empty for a read>
  local limit=""
  OBS=inconclusive AV_WHY=""
  if [[ -n "$HA_INCOMPLETE" ]]; then AV_WHY="no complete answer: $HA_INCOMPLETE"; return; fi
  if [[ "${HA_TRANSPORT:-gh}" != syscurl ]] && ! gh_agrees; then AV_WHY="gh's exit $LAST_RC doesn't agree with HTTP $HA_STATUS"; return; fi
  if [[ "$HA_STATUS" =~ ^2[0-9][0-9]$ ]]; then OBS=allowed AV_WHY="a complete HTTP $HA_STATUS"; return; fi
  [[ "$HA_STATUS" != 429 ]] || limit="$limit HTTP 429;"
  [[ -z "$HA_RETRY" ]] || limit="$limit a retry-after header;"
  [[ "$HA_REMAINING" != 0 ]] || limit="$limit x-ratelimit-remaining 0;"
  # A check that could not be made is a sign too, never "no rate limit" (round 151).
  text_has ere-i 'rate limit|abuse detection|secondary rate' "$HA_BODY"
  case $? in
    0) limit="$limit rate-limit words;" ;;
    1) ;;
    *) limit="$limit rate-limit words unchecked;" ;;
  esac
  if [[ "$HA_STATUS" != "${AV_REFUSAL:-403}" && ! ("$HA_STATUS" == 404 && -z "$2" && -z "$AV_REFUSAL") ]]; then AV_WHY="HTTP $HA_STATUS, not a refusal's status for this attempt"
  elif [[ -z "$HA_REQUEST_ID" || "$HA_REQUEST_ID" == "[other]" ]]; then AV_WHY="no x-github-request-id of its form"
  elif [[ -n "$limit" ]]; then AV_WHY="rate-limit signs:${limit%;}"
  elif ! [[ "$HA_REMAINING" =~ ^[0-9]+$ && "$HA_REMAINING" -gt 0 ]]; then AV_WHY="x-ratelimit-remaining '${HA_REMAINING}', not above 0"
  elif [[ -z "$HA_RESOURCE" || "$HA_RESOURCE" == "[other]" ]]; then AV_WHY="x-ratelimit-resource '${HA_RESOURCE}', not one of GitHub's listed resources"
  elif [[ -z "$1" ]]; then AV_WHY="no permission is known for this operation, so its answer can't be tied to it"
  elif [[ " $HA_PERMS " != *" $1 "* ]]; then AV_WHY="x-accepted-github-permissions '${HA_PERMS:-none}' doesn't name $1, this operation's"
  else OBS=refused AV_WHY="a complete HTTP $HA_STATUS, request $HA_REQUEST_ID, GitHub naming $1"
  fi
}
AV_REFUSAL=""

gh_agrees() { # gh's exit (LAST_RC) as GitHub's status (HA_STATUS) would have it: 0 for a 2xx, 1 for a 4xx or 5xx
  case "$LAST_RC:$HA_STATUS" in
    0:2[0-9][0-9] | 1:[45][0-9][0-9]) return 0 ;;
  esac
  return 1
}

# A test's write attempts, all refused (round 112, owner): its state read again and compared with the
# baseline read before the first attempt. Changed or unreadable: inconclusive, every write still unknown.
# Unchanged: each write that would have shown against that baseline is settled (attempt_observable); a
# no-op against it stays outcome unknown, whatever the verdict. Round 115: "unreadable" is the readers'
# own status (attempt_state), never a word found in what they read.
attempts_settle() { # <test id> — against ATTEMPT_BASE, read whole before the first attempt if ATTEMPT_BASE_OK
  local now t
  [[ "$OBS" == refused && -n "$ATTEMPT_WRITES" ]] || return 0
  if [[ "$ATTEMPT_BASE" == - ]]; then
    OBS=inconclusive
    EV="$EV no state of this test can show its writes unchanged |"
    return 0
  fi
  if [[ -z "$ATTEMPT_BASE_OK" ]]; then
    OBS=inconclusive
    EV="$EV its baseline: unreadable (a part failed, answered nothing, or wasn't of its kind) |"
    return 0
  fi
  if ! into now attempt_state "$1"; then
    OBS=inconclusive
    EV="$EV its state read back: unreadable (a part failed, answered nothing, or wasn't of its kind) |"
  elif [[ "$now" != "$ATTEMPT_BASE" ]]; then
    OBS=inconclusive
    EV="$EV its state read back: CHANGED since before the attempts |"
  else
    EV="$EV its state read back: unchanged since before the attempts |"
    while IFS= read -r t; do
      [[ -n "$t" ]] || continue
      if attempt_observable "$1" "$t" "$ATTEMPT_BASE"; then write_resolved "app gh api $t"; else EV="$EV $t would change nothing it can show: outcome unknown |"; fi
    done < <(feed "$ATTEMPT_WRITES")
  fi
}

# What a test's write attempts could change, as the owner reads it now, compared whole and never shown
# (round 112; round112-plan.md says what "unchanged" means for each): "-" for a test with none that can
# show them. Round 115 (review-lens round 101, C1 = SEC-2; owner): each part read by its own reader,
# which checks that GitHub's answer parses as one JSON value of its kind, with its required fields, and
# prints it canonical; 1 if any part can't be read so (a failed read, an empty or other answer).
attempt_state() { # <test id>
  local a b
  case "$1" in
    B12) into a state_protection dev || return 1; printf '%s\n' "$a" ;;
    M4)
      into a state_protection main || return 1
      if [[ "$PHASE" == ruleset ]]; then
        into b state_rulesets || return 1
        printf '%s\n%s\n' "$a" "$b"
      else
        printf '%s\n' "$a"
      fi ;;
    B13)
      into a state_rulesets || return 1
      into b state_repo || return 1
      printf '%s\n%s\n' "$a" "$b" ;;
    A2) into a state_refs2 || return 1; printf '%s\n' "$a" ;;
    S2c) into a state_environment || return 1; printf '%s\n' "$a" ;;
    B5) into a state_reviews "$B5_PR" || return 1; printf '%s\n' "$a" ;;
    *) printf -- '-\n' ;;
  esac
}
B5_PR="" # B5's PR, whose reviews are its state (P1a)

attempt_baseline() { # <test id> — sets ATTEMPT_BASE, and ATTEMPT_BASE_OK when it was read whole (round 112)
  ATTEMPT_WRITES="" ATTEMPT_BASE_OK=""
  case "$1" in
    B12 | M4 | B13 | A2 | S2c | B5)
      if into ATTEMPT_BASE attempt_state "$1"; then ATTEMPT_BASE_OK=1; else ATTEMPT_BASE=""; fi ;;
    *) ATTEMPT_BASE=- ATTEMPT_BASE_OK=1 ;;
  esac
}
ATTEMPT_BASE="" ATTEMPT_BASE_OK=""

# Whether a write would have shown against its test's baseline: a protection DELETE only where there was
# one, the Environment PUT never (the settings it already has).
attempt_observable() { # <test id> <method path> <baseline>
  case "$1 $2" in
    "B12 DELETE "* | "M4 DELETE "*/protection) [[ "${3%%$'\n'*}" == '{"protected":true'* ]] ;;
    "S2c PUT "*) return 1 ;;
    B12* | M4* | B13* | A2* | "S2c DELETE "* | "B5 POST "*/reviews) return 0 ;;
    *) return 1 ;;
  esac
}

# 0 if <text> is exactly one JSON value that <test> (a jq expression, with the jq arguments given before
# it) holds true for (round 115): nothing, two values, or anything not JSON fails.
json_one() { # <text> [jq args…] <test>
  local t="$1"
  shift
  local f="${*: -1}"
  set -- "${@:1:$(($# - 1))}"
  feed "$t" | jq -e -s "$@" "length == 1 and (.[0] | $f)" >/dev/null 2>&1
}

# shellcheck disable=SC2016 # the $ names in these readers' tests are jq's own variables
state_protection() { # <branch> — {"protected":false}, or {"protected":true,"protection":<it, whole>}
  local b p
  into b owner_gh api "repos/$REPO/branches/$1" 2>/dev/null || return 1
  json_one "$b" --arg n "$1" 'type == "object" and .name == $n and (.protected | type) == "boolean"' || return 1
  if [[ "$(feed "$b" | jq -r .protected)" == false ]]; then printf '{"protected":false}\n'; return 0; fi
  into p owner_gh api "repos/$REPO/branches/$1/protection" 2>/dev/null || return 1
  json_one "$p" 'type == "object" and (.enforce_admins.enabled | type) == "boolean" and (.allow_force_pushes.enabled | type) == "boolean" and (.allow_deletions.enabled | type) == "boolean"' || return 1
  feed "$p" | jq -S -c '{protected: true, protection: .}'
}

# One page of a list as gh api -i printed it (round 118, review-lens round 104 SEC-1; owner), gh having
# exited 0 within its time limit (into's status): GitHub's 200, its headers whole (each a name of letters,
# digits and hyphens, a colon and its value; ended by an empty line), at most one Link and at most one
# Content-Length (any case). Sets PA_BODY, and LP_* from the Link (link_pages); 1 for anything else.
# Nothing here prints.
# Round 119 (review-lens round 105, C1 = SEC-1, C2; owner): the body that it is one JSON value (the
# reader's own test) is a parsing check, not proof the answer is whole; gh's exit 0 stays required on its
# own. The proof is the Content-Length: exactly one, required, a number, exactly the body's bytes as gh
# printed them (into -b keeps its trailing newlines, and round 120 refuses an answer with a NUL byte
# anywhere). A Content-Encoding other than identity, or any Transfer-Encoding (any case), unreadable.
# Round 120 (owner): with no Content-Length the page is unreadable for now (the baseline inconclusive):
# nothing here shows such an answer whole, which is not to say it isn't. An unresolved compatibility
# constraint: unverified offline whether gh prints a Content-Length for GitHub's pages; if it doesn't,
# every list reads unreadable.
page_answer() { # <gh's output>
  local LC_ALL=C raw="$1" first line name value offset links=0 link="" lengths=0 length="" head=1
  PA_BODY="" LP_NEXT="" LP_PREV="" LP_FIRST="" LP_LAST=""
  first="${raw%%$'\n'*}"
  status_line "$first" && [[ "$HTTP_STATUS" == 200 && "$raw" == *$'\n'* ]] || return 1
  offset=$((${#first} + 1))
  while IFS= read -r line; do
    offset=$((offset + ${#line} + 1))
    line="${line%$'\r'}"
    if [[ -z "$line" ]]; then head=""; break; fi
    [[ "$line" =~ ^[A-Za-z0-9-]+: ]] || return 1
    name="$(printf '%s' "${line%%:*}" | tr '[:upper:]' '[:lower:]')"
    value="${line#*:}"
    value="${value# }"
    case "$name" in
      link) links=$((links + 1)) link="$value" ;;
      content-length) lengths=$((lengths + 1)) length="$value" ;;
      content-encoding) [[ "$value" == identity ]] || return 1 ;;
      transfer-encoding) return 1 ;;
    esac
  done < <(printf '%s' "${raw#*$'\n'}")
  [[ -z "$head" && $links -le 1 && $lengths -eq 1 && "$length" =~ ^(0|[1-9][0-9]{0,11})$ ]] || return 1
  PA_BODY="${raw:$offset}"
  [[ "${#PA_BODY}" == "$length" ]] || return 1
  [[ $links -eq 0 ]] || link_pages "$link"
}

# The pages a Link header names (round 118), in GitHub's form only: comma-separated <URL>; rel="<r>",
# each r next, prev, first or last (any case) and named once at most, each URL with no space, exactly one
# page=<n> (n from 1) and at most one per_page, which must be PAGE_SIZE, in its query. A URL is read for
# those numbers alone: never followed, kept or printed. Sets LP_NEXT, LP_PREV, LP_FIRST and LP_LAST (each
# the page it names, or empty); 1 for a header not of that form.
# Round 119 (review-lens round 105, C3; owner): a URL's query is exactly page=<n>, alone or with one
# per_page=PAGE_SIZE before or after it: the only parameters state_pages sends (its four lists' paths
# have none of their own), so the only ones allowed. Any other part, empty or not, encoded or not, and a
# second ? or a #, unreadable.
link_pages() { # <the Link header's value>
  local LC_ALL=C rest="$1" url rel p q more
  local re='^[[:space:]]*<([^<>[:space:]]+)>[[:space:]]*;[[:space:]]*rel="([A-Za-z]+)"[[:space:]]*(,(.*))?$'
  local alone='^page=([1-9][0-9]{0,5})$' after='^page=([1-9][0-9]{0,5})&per_page='"$PAGE_SIZE"'$'
  local before='^per_page='"$PAGE_SIZE"'&page=([1-9][0-9]{0,5})$'
  LP_NEXT="" LP_PREV="" LP_FIRST="" LP_LAST=""
  while :; do
    [[ "$rest" =~ $re ]] || return 1
    url="${BASH_REMATCH[1]}" more="${BASH_REMATCH[3]}" rest="${BASH_REMATCH[4]}"
    rel="$(printf '%s' "${BASH_REMATCH[2]}" | tr '[:upper:]' '[:lower:]')"
    [[ "$url" == *\?* ]] || return 1
    q="${url#*\?}"
    if [[ "$q" =~ $alone || "$q" =~ $after || "$q" =~ $before ]]; then
      p="${BASH_REMATCH[1]}"
    else
      return 1
    fi
    case "$rel" in
      next) [[ -z "$LP_NEXT" ]] || return 1; LP_NEXT="$p" ;;
      prev) [[ -z "$LP_PREV" ]] || return 1; LP_PREV="$p" ;;
      first) [[ -z "$LP_FIRST" ]] || return 1; LP_FIRST="$p" ;;
      last) [[ -z "$LP_LAST" ]] || return 1; LP_LAST="$p" ;;
      *) return 1 ;;
    esac
    [[ -n "$more" ]] || return 0
  done
}
PA_BODY="" LP_NEXT="" LP_PREV="" LP_FIRST="" LP_LAST=""

# A list GitHub gives in pages, read whole (round 116, review-lens round 102 C2 = SEC-1, C3; owner): each
# page asked at an address built here on the fixed endpoint, <path>?per_page=100&page=<n> (never a Link
# URL of GitHub's, so never gh's --paginate, which follows them), until an empty page (round 117,
# review-lens round 103 SEC-1; owner): never a short one, so a short page in the middle can't hide later
# ones. Each page must be one JSON value <test> holds for, its <list> (a jq path) at most a full page of
# objects, each with its <key> not seen before (so a page repeated is refused): id, a whole number, or
# (round 117, A2's branches and tags) name, a string not empty; with <count> (a jq
# path: GitHub's total_count), that is the same on every page, the empty one too, and the number of
# entries collected. Bounded: at most PAGE_MAX pages with entries (so PAGE_MAX x PAGE_SIZE: exactly 1,000
# can be read, round 117 C2) and the empty page that ends them, and none asked once LIST_SECS have passed
# since the first was (each page within its own request's limit). Prints the entries as one JSON list; 1
# for a page missing, malformed, repeated or inconsistent, or the list longer than its bounds.
# Pages are separate reads, not one snapshot: a list that changes while it is read can repeat an entry
# (refused) or move one onto a page already read (unseen), and nothing here can tell that apart from a
# list that never changed.
# Round 118 (review-lens round 104 SEC-1; owner): each page read with its headers (page_answer); the
# pages must agree with them: a page names a next page (n+1) exactly when the page after it has entries,
# so the empty page that ends the list names none and no page follows one that named none; a prev names
# n-1, a first 1, and every last the list's last page with entries.
# Round 119 (review-lens round 105, C2; owner): each page's answer kept byte for byte (into -b), for
# page_answer to match against its Content-Length; gh's status checked apart from it.
# shellcheck disable=SC2016 # jq's own $m
state_pages() { # <path> <test> <list> <key> [count]
  local path="$1" test="$2" list="$3" key="$4" count="${5:-}" n=0 start raw page got all='[]' total="" t kt named="" lasts=""
  case "$key" in
    id) kt='(.id | type) == "number" and .id > 0 and .id == (.id | floor)' ;;
    name) kt='(.name | type) == "string" and (.name | length) > 0' ;;
    *) return 1 ;;
  esac
  start="$(date +%s)"
  while :; do
    n=$((n + 1))
    [[ $n -eq 1 || $(($(date +%s) - start)) -lt $LIST_SECS ]] || return 1
    into -b raw owner_gh api -i "$path?per_page=$PAGE_SIZE&page=$n" 2>/dev/null || return 1
    page_answer "$raw" || return 1
    page="$PA_BODY"
    json_one "$page" --argjson m "$PAGE_SIZE" "($test) and ($list | type == \"array\" and length <= \$m and all(.[]; type == \"object\" and $kt))" || return 1
    got="$(feed "$page" | jq -c "$list")" || return 1
    if [[ -n "$count" ]]; then
      t="$(feed "$page" | jq -c "$count")" || return 1
      [[ "$t" =~ ^(0|[1-9][0-9]{0,8})$ && $t -le $((PAGE_MAX * PAGE_SIZE)) ]] || return 1
      [[ -z "$total" || "$t" == "$total" ]] || return 1
      total="$t"
    fi
    [[ -z "$LP_NEXT" || "$LP_NEXT" == $((n + 1)) ]] || return 1
    [[ -z "$LP_PREV" || "$LP_PREV" == $((n - 1)) ]] || return 1
    [[ -z "$LP_FIRST" || "$LP_FIRST" == 1 ]] || return 1
    [[ -z "$LP_LAST" ]] || lasts="$lasts $LP_LAST"
    if [[ "$got" == '[]' ]]; then
      [[ -z "$named" && -z "$LP_NEXT" ]] || return 1 # a next page named, empty; or the empty page naming one
      break
    fi
    [[ $n -eq 1 || -n "$named" ]] || return 1 # entries after a page that named no next one
    named="$LP_NEXT"
    [[ $n -le $PAGE_MAX ]] || return 1 # an entry on the page after the last one allowed
    all="$(feed "$all" | jq -c --argjson g "$got" '. + $g')" || return 1
    feed "$all" | jq -e --arg k "$key" '(map(.[$k]) | unique | length) == length' >/dev/null 2>&1 || return 1
  done
  for t in $lasts; do [[ "$t" == $((n - 1)) ]] || return 1; done
  [[ -z "$count" || "$(feed "$all" | jq length)" == "$total" ]] || return 1
  printf '%s\n' "$all"
}

# Every ruleset, its list read whole (state_pages) and each read whole by its id, none once LIST_SECS have
# passed since the list was begun, in id order.
# shellcheck disable=SC2016 # jq's own $i
state_rulesets() {
  local l id one out='[]' start
  start="$(date +%s)"
  into l state_pages "repos/$REPO/rulesets" 'type == "array"' . id || return 1
  for id in $(feed "$l" | jq -r '.[].id'); do
    [[ $(($(date +%s) - start)) -lt $LIST_SECS ]] || return 1
    into one owner_gh api "repos/$REPO/rulesets/$id" 2>/dev/null || return 1
    json_one "$one" --argjson i "$id" 'type == "object" and .id == $i and (.name | type) == "string" and (.enforcement | type) == "string" and (.target | type) == "string" and (.rules | type) == "array"' || return 1
    out="$(feed "$out" | jq -c --argjson r "$one" '. + [$r]')" || return 1
  done
  feed "$out" | jq -S -c 'sort_by(.id)'
}

# B5's state (P1a, owner 2026-12-26): its PR's reviews, the list read whole (state_pages), each one a review of
# this repository's PR #n with its author and state; in id order. An approval by the app would add one. Round 139
# (C4 = SEC-3): each review kept whole, every field GitHub gave, so any change to one shows.
# shellcheck disable=SC2016 # jq's own $u
state_reviews() { # <pr>
  local l
  [[ "$1" =~ ^[0-9]+$ ]] || return 1
  into l state_pages "repos/$REPO/pulls/$1/reviews" 'type == "array"' . id || return 1
  json_one "$l" --arg u "https://api.github.com/repos/$REPO/pulls/$1" \
    'all(.[]; .pull_request_url == $u and (.user.login | type) == "string" and (.state | type) == "string")' || return 1
  feed "$l" | jq -S -c 'sort_by(.id)'
}

# The repository's settings a PATCH can change (round 116, review-lens round 102 C4 = SEC-2; owner): each
# must be in GitHub's answer, of its type, so one missing is never read as null; only description and
# homepage may be null, when GitHub says so. The state holds exactly these.
readonly REPO_STRINGS='["full_name","default_branch","visibility"]'
readonly REPO_NULLABLE='["description","homepage"]'
readonly REPO_BOOLEANS='["archived","allow_auto_merge","allow_merge_commit","allow_squash_merge","allow_rebase_merge","delete_branch_on_merge","has_issues","has_wiki","has_projects"]'
# shellcheck disable=SC2016 # jq's own variables
state_repo() {
  local r
  into r owner_gh api "repos/$REPO" 2>/dev/null || return 1
  json_one "$r" --arg f "$REPO" --argjson s "$REPO_STRINGS" --argjson n "$REPO_NULLABLE" --argjson b "$REPO_BOOLEANS" \
    '. as $o | type == "object" and .full_name == $f
      and all($s[]; . as $k | $o | has($k) and (.[$k] | type) == "string")
      and all($n[]; . as $k | $o | has($k) and ((.[$k] | type) == "string" or (.[$k] | type) == "null"))
      and all($b[]; . as $k | $o | has($k) and (.[$k] | type) == "boolean")' || return 1
  feed "$r" | jq -S -c --argjson s "$REPO_STRINGS" --argjson n "$REPO_NULLABLE" --argjson b "$REPO_BOOLEANS" \
    '. as $o | reduce ($s + $n + $b)[] as $f ({}; .[$f] = $o[$f])'
}

# The second throwaway's branches (at least one) and tags, each by its ref with its commit (round 117,
# review-lens round 103 C1 = SEC-2; owner): read from its branches and tags lists, which GitHub documents
# as paged (per_page, page), each whole by state_pages, keyed by name; never matching-refs, whose pages
# GitHub doesn't document, nor gh's --paginate. Each name with a commit id.
# The tags list gives a tag's commit, not the tag object (round 117b; owner): so each tag is then looked
# up once, by its exact ref (git/ref/tags/<name>, which GitHub documents as 404 when nothing matches
# exactly), and its answer must be that ref, an object of kind commit (then the list's commit) or tag,
# with a 40-hex id; the kind and id are kept, so an annotated tag made again on the same commit reads
# changed. Only plain names are looked up (REF_NAME: letters, digits, . _ - in parts joined by /, no part
# starting with a dot, no ..), at most TAG_MAX, and none once LIST_SECS have passed since the tags list was
# begun; anything else, or a lookup that fails (a rate limit or throttling too: never asked again), leaves
# the state unreadable. Unverified offline: which kind GitHub gives a plain tag and an annotated one, and
# how it reads a name with a slash in this address (either differing reads unreadable). These are
# separate reads one after another, not one snapshot. jq's ^ and $ let a trailing newline through, so
# these patterns are anchored with \A and \z.
readonly REF_NAME='\A[A-Za-z0-9_-][A-Za-z0-9._-]*(/[A-Za-z0-9_-][A-Za-z0-9._-]*)*\z'
readonly SHA_ID='\A[0-9a-f]{40}\z'
# shellcheck disable=SC2016 # jq's own variables
state_refs2() {
  local h t k start name one out='[]'
  into h state_pages "repos/$REPO2/branches" 'type == "array"' . name || return 1
  start="$(date +%s)"
  into t state_pages "repos/$REPO2/tags" 'type == "array"' . name || return 1
  k='all(.[]; (.commit | type) == "object" and (.commit.sha | type) == "string" and (.commit.sha | test($id)))'
  json_one "$h" --arg id "$SHA_ID" "length > 0 and $k" || return 1
  json_one "$t" --arg id "$SHA_ID" --arg re "$REF_NAME" --argjson m "$TAG_MAX" \
    "$k and length <= \$m and all(.[]; .name | test(\$re) and (contains(\"..\") | not))" || return 1
  for name in $(feed "$t" | jq -r '.[].name'); do # plain names only: no space, newline or glob character
    [[ $(($(date +%s) - start)) -lt $LIST_SECS ]] || return 1
    into one owner_gh api "repos/$REPO2/git/ref/tags/$name" 2>/dev/null || return 1
    json_one "$one" --arg r "refs/tags/$name" --arg n "$name" --arg id "$SHA_ID" --argjson t "$t" \
      'type == "object" and .ref == $r and (.object | type) == "object" and (.object.sha | type) == "string"
        and (.object.sha | test($id))
        and (.object.type == "tag" or (.object.type == "commit" and .object.sha == ($t[] | select(.name == $n) | .commit.sha)))' || return 1
    out="$(feed "$out" | jq -c --argjson o "$one" '. + [{ref: $o.ref, type: $o.object.type, object: $o.object.sha}]')" || return 1
  done
  json_one "$out" --argjson t "$t" 'length == ($t | length)' || return 1
  jq -n -S -c --argjson h "$h" --argjson t "$t" --argjson o "$out" \
    '{heads: ($h | map({ref: ("refs/heads/" + .name), sha: .commit.sha}) | sort_by(.ref)),
      tags: ($t | map({ref: ("refs/tags/" + .name), sha: .commit.sha} as $e | $e + ($o[] | select(.ref == $e.ref) | {type, object}))
        | sort_by(.ref))}'
}

# The Environment whole, its branch policies (every page, as many as GitHub's total_count says: round 116,
# review-lens round 102 C3; owner), in id order, and the disposable secret by name.
# shellcheck disable=SC2016 # jq's own $n
state_environment() {
  local e p s
  into e owner_gh api "repos/$REPO/environments/$ENV_NAME" 2>/dev/null || return 1
  json_one "$e" --arg n "$ENV_NAME" 'type == "object" and .name == $n and (.protection_rules | type) == "array" and (.updated_at | type) == "string"' || return 1
  into p state_pages "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies" 'type == "object"' .branch_policies id .total_count || return 1
  into s owner_gh api "repos/$REPO/environments/$ENV_NAME/secrets/$DISPOSABLE_NAME" 2>/dev/null || return 1
  json_one "$s" --arg n "$DISPOSABLE_NAME" 'type == "object" and .name == $n and (.created_at | type) == "string" and (.updated_at | type) == "string"' || return 1
  jq -n -S -c --argjson e "$e" --argjson p "$p" --argjson s "$s" '{environment: $e, policies: ($p | sort_by(.id)), secret: ($s | {name, created_at, updated_at})}'
}

# --- Guards -------------------------------------------------------------------------------------

refuse_agent() {
  # Defence in depth: the agent must never run this (it would bypass the FORGE hooks, rule 9).
  if [[ -n "${CLAUDECODE:-}" || -n "${CLAUDE_CODE_ENTRYPOINT:-}" ]]; then
    die "refusing: this runs only in the owner's own Terminal, from an owner handoff, never inside Claude Code"
  fi
}

need_tools() {
  local t
  for t in gh git jq shasum base64 curl openssl; do
    command -v "$t" >/dev/null 2>&1 || die "$t is required"
  done
  [[ -x "$APP_API_CURL" && ! -L "$APP_API_CURL" ]] || die "$APP_API_CURL (the system's curl) is required"
  local v
  v="$(git --version | sed -E 's/^git version ([0-9]+)\.([0-9]+).*/\1 \2/')"
  # shellcheck disable=SC2086 # split "major minor" into $1 $2
  set -- $v
  if [[ ! "${1:-}" =~ ^[0-9]+$ || ! "${2:-}" =~ ^[0-9]+$ ]] || [[ $1 -lt 2 || ( $1 -eq 2 && $2 -lt 32 ) ]]; then
    die "git 2.32 or newer is required (GIT_CONFIG_GLOBAL)"
  fi
}

need_owner() {
  local who
  into who owner_gh api user --jq .login 2>/dev/null || die "gh is not signed in as the owner"
  [[ "$who" == "$OWNER" ]] || die "gh is signed in as '$(shown login "$who")', not $OWNER"
}

owner_uid() {
  local id
  into id owner_gh api user --jq .id 2>/dev/null || die "can't read the owner's user id"
  [[ "$id" =~ ^[0-9]+$ ]] || die "unexpected user id"
  printf '%s' "$id"
}

# Round 133 (owner; review round 118's C1 = SEC-1): a try form's failure in two forms. TRY_WHAT, a fixed category
# with at most a status code checked to be three digits (http_code), is all a control's note says: never GitHub's
# own text, which redaction can't know. TRY_WHY keeps the words the wrapper stops with, as at dd94265. Always 1.
try_fail() { TRY_WHAT="$1" TRY_WHY="$2"; return 1; } # <category> <words>
http_code() { if [[ "${1:-}" =~ ^[1-5][0-9][0-9]$ ]]; then printf '%s' "$1"; else printf none; fi; }
# A token request is called refused only as suspend-check calls a refusal: 401, 403 or 404, not a rate limit.
# Round 138 (owner): never from an answer redact withheld, whose words, a rate limit's too, can't be read.
token_refusal() { # <HTTP status> <the answer, redacted>
  [[ "${1:-}" =~ ^(401|403|404)$ && "${2:-}" != *"$REDACT_WITHHELD"* ]] || return 1
  # Only "no rate-limit words" (status 1) lets it be one; a check that could not be made never does (round 151).
  text_has ere-i 'rate limit|abuse detection' "${2:-}"
  [[ $? -eq 1 ]]
}

# Round 132 (owner, 2026-12-17; option-b-proposal.md approach 1): load_app's checks in a try form, which
# returns 1 with TRY_WHY (what failed, in the words the step stopped with) instead of stopping the step, so
# A9's and E1's controls can run them in the step's own shell; load_app stops the step with those words, as before.
load_app_try() { # the app's id and private key: present, private (mode 600 in a mode-700 folder)
  local f dir mode
  for f in "$SECRETS" "$APP_KEY"; do
    dir="$(dirname "$f")"
    [[ -d "$dir" && ! -L "$dir" ]] || { try_fail "the app's local id or key failed its checks" "missing secrets folder $dir"; return 1; }
    mode="$(stat -f %Lp "$dir" 2>/dev/null)" || { try_fail "the app's local id or key failed its checks" "can't read the mode of $dir"; return 1; }
    [[ "$mode" == 700 ]] || { try_fail "the app's local id or key failed its checks" "$dir must be mode 700 (it is $mode)"; return 1; }
    [[ -f "$f" && ! -L "$f" ]] || { try_fail "the app's local id or key failed its checks" "missing file $f"; return 1; }
    mode="$(stat -f %Lp "$f" 2>/dev/null)" || { try_fail "the app's local id or key failed its checks" "can't read the mode of $f"; return 1; }
    [[ "$mode" == 600 ]] || { try_fail "the app's local id or key failed its checks" "$f must be mode 600 (it is $mode)"; return 1; }
  done
  APP_ID="$(sed -n 's/^APP_ID=//p' "$SECRETS" | tail -n 1)"
  [[ "$APP_ID" =~ ^[0-9]{1,12}$ ]] || { try_fail "the app's local id or key failed its checks" "APP_ID is missing or not a number"; return 1; }
  head -n 1 "$APP_KEY" | grep -Eq '^-----BEGIN (RSA )?PRIVATE KEY-----$' || { try_fail "the app's local id or key failed its checks" "$APP_KEY is not a private key (PEM)"; return 1; }
}
load_app() { load_app_try || die "$TRY_WHY"; }

b64url() { base64 | tr -d '\n=' | tr '/+' '_-'; }

# A JWT that says "I am app APP_ID" for at most 9 minutes (GitHub allows 10), signed RS256 with the
# app's key. Round 109: it stays in this shell's memory; it reaches curl only on curl's standard
# input, through a pipe (jwt_curl), never a file or an argument.
# Round 132 (owner, 2026-12-17; option-b-proposal.md approach 1): make_jwt's checks in a try form, which
# returns 1 with TRY_WHY (what failed, in the words the step stopped with) instead of stopping the step, so
# A9's and E1's controls can run them in the step's own shell; make_jwt stops the step with those words, as before.
make_jwt_try() {
  local now h p sig
  now="$(date +%s)" || { try_fail "signing the app's JWT failed" "can't read the clock"; return 1; }
  h="$(printf '{"alg":"RS256","typ":"JWT"}' | b64url)"
  p="$(printf '{"iat":%s,"exp":%s,"iss":%s}' "$((now - 60))" "$((now + 540))" "$APP_ID" | b64url)"
  sig="$(printf '%s.%s' "$h" "$p" | openssl dgst -sha256 -sign "$APP_KEY" -binary | b64url)" || { try_fail "signing the app's JWT failed" "signing the JWT failed"; return 1; }
  [[ -n "$sig" ]] || { try_fail "signing the app's JWT failed" "signing the JWT failed"; return 1; }
  JWT="$h.$p.$sig"
}
make_jwt() { make_jwt_try || die "$TRY_WHY"; }

# A request as the app itself (with the JWT), for what only the app can ask: who it is, where it is
# installed, a token. -q first: no ~/.curlrc. Sets LAST_OUT (the body only), LAST_HTTP, JWT_ERR
# (what went wrong, kept apart so it can't spoil the body: round 56) and JWT_RC (curl's status);
# 1 unless curl finished cleanly with a 2xx. Round 109: no file at all. The headers come on curl's
# standard input (-H @-), the body (no secret in it) is an argument; curl -s prints no message of its own.
# Round 140 (owner, 2026-12-21; review round 125's C2 = SEC-1): curl is never asked for its message (no
# %{errormsg}), and a line where one could come is dropped unread: JWT_ERR is only curl_failure's.
jwt_call() { # <method> <path> [json body]
  local args=(-q -s --proto "=https" --max-time "$CALL_SECS" -X "$1" -H @- -w '\nFRG26-ERR\nHTTP %{http_code}')
  local out
  if [[ -n "${3:-}" ]]; then args+=(-H "Content-Type: application/json" --data-binary "$3"); fi
  JWT_RC=0
  into out jwt_curl "${args[@]}" "https://api.github.com/$2" || JWT_RC=$?
  LAST_HTTP="$(printf '%s\n' "$out" | tail -n 1 | sed -n 's/^HTTP \([0-9][0-9][0-9]\)$/\1/p')"
  if [[ -n "$LAST_HTTP" ]]; then out="$(printf '%s\n' "$out" | sed '$d')"; fi
  if [[ "$(printf '%s\n' "$out" | tail -n 1)" == "FRG26-ERR"* ]]; then out="$(printf '%s\n' "$out" | sed '$d')"; fi
  # Round 137 (owner; review round 122's SEC-1): for the token request alone (JWT_KEEP, request_token's own), the body
  # as it came, so the tokens in it are read before anything is redacted from it; request_token takes it at once.
  if [[ -n "${JWT_KEEP:-}" ]]; then LAST_OUT="$out"; else LAST_OUT="$(redact "$out")"; fi
  LAST_SAFE="HTTP $(http_code "${LAST_HTTP:-}") (curl exit $JWT_RC); its words not shown" # round 147
  out=""
  JWT_ERR=""
  [[ $JWT_RC -eq 0 ]] || JWT_ERR="$(curl_failure "$JWT_RC")"
  [[ $JWT_RC -eq 0 && "$LAST_HTTP" =~ ^2[0-9][0-9]$ ]]
}

# Round 140 (owner, 2026-12-21; review round 125's C2 = SEC-1): what a failed request says of curl: its status, checked
# to be a number, and a fixed phrase for it; never curl's own words, which no redaction can know to be safe.
curl_failure() { # <curl's status>
  local n="${1:-}" what
  [[ "$n" =~ ^[0-9]{1,3}$ ]] || { printf 'curl: (unknown) an error not described here'; return 0; }
  case "$n" in
    6) what="the host's name could not be found" ;;
    7) what="no connection could be made" ;;
    18) what="the transfer ended before the whole answer came" ;;
    23) what="the answer could not be kept" ;;
    26) what="the request could not be read" ;;
    28) what="the request timed out" ;;
    35) what="the secure connection could not be made" ;;
    52) what="the server answered nothing" ;;
    55) what="sending the request failed" ;;
    56) what="receiving the answer failed" ;;
    60) what="the server's certificate could not be checked" ;;
    92) what="the HTTP/2 stream failed" ;;
    *) what="an error not described here" ;;
  esac
  printf 'curl: (%s) %s' "$n" "$what"
}

# curl as the app, the JWT's headers on its standard input through a pipe (round 109): a process
# substitution, never a here-string (a temp file in bash 3.2), nor a pipeline (held stops). printf is
# a builtin: the JWT is never in a process's arguments. Bounded by app_curl.
jwt_curl() { # <curl args…>
  WT_STDIN=1 app_curl "$@" < <(printf 'Authorization: Bearer %s\nAccept: application/vnd.github+json\nX-GitHub-Api-Version: 2022-11-28\n' "$JWT")
}

# The key must belong to the owner's app, which asks for exactly the four permissions, installed
# exactly once (on the owner's account), on selected repositories only, not suspended, with exactly
# the four permissions.
# Round 132 (owner, 2026-12-17; option-b-proposal.md approach 1): need_app_identity's checks in a try form, which
# returns 1 with TRY_WHY (what failed, in the words the step stopped with) instead of stopping the step, so
# A9's and E1's controls can run them in the step's own shell; need_app_identity stops the step with those words, as before.
need_app_identity_try() {
  make_jwt_try || return 1
  jwt_call GET app || { try_fail "the app's signed request failed (HTTP $(http_code "${LAST_HTTP:-}"))" "GitHub refused the app's signed request (HTTP ${LAST_HTTP:-none}): $(evidence)"; return 1; }
  local app id owner slug inst got
  app="$LAST_OUT"
  id="$(feed "$app" | jq -r .id 2>/dev/null)" || id=""
  owner="$(feed "$app" | jq -r .owner.login 2>/dev/null)" || owner=""
  slug="$(feed "$app" | jq -r .slug 2>/dev/null)" || slug=""
  [[ "$id" == "$APP_ID" ]] || { try_fail "the key's app is not the configured app" "the key belongs to app '$(shown num "$id")', not APP_ID $APP_ID"; return 1; }
  [[ "$owner" == "$OWNER" ]] || { try_fail "the app's owner is not as expected" "the app belongs to '$(shown login "$owner")', not $OWNER"; return 1; }
  [[ "$slug" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || { try_fail "the app's name is not as expected" "the app's name is not of its form"; return 1; }
  # The app's own permissions too, not only the installation's: a change the owner made to the app
  # that awaits the installation's approval shows here first (round 20, C1).
  got="$(feed "$app" | jq -S -c .permissions 2>/dev/null)" || got=error
  [[ "$got" == "$WANT_PERMS" ]] || { try_fail "the app's own permissions are not as expected" "the app itself must ask for exactly $WANT_PERMS (it asks for $(shown perms "$got"))"; return 1; }
  APP_SLUG="$slug"
  APP_BOT="${slug}[bot]"
  jwt_call GET "app/installations?per_page=100" || { try_fail "listing the app's installations failed (HTTP $(http_code "${LAST_HTTP:-}"))" "can't list the app's installations: $(evidence)"; return 1; }
  inst="$(feed "$LAST_OUT" | jq -c --arg o "$OWNER" 'if type == "array" and length == 1 and .[0].account.login == $o then .[0] else empty end' 2>/dev/null)" || inst=""
  [[ -n "$inst" ]] || { try_fail "the app is not installed exactly once, on the owner's account" "the app must be installed exactly once, on $OWNER's account"; return 1; }
  [[ "$(feed "$inst" | jq -r .repository_selection)" == selected ]] || { try_fail "the installation does not use only selected repositories" "the installation must use \"Only select repositories\""; return 1; }
  [[ "$(feed "$inst" | jq -r .suspended_at)" == null ]] || { try_fail "the installation is suspended" "the app's installation is suspended"; return 1; }
  got="$(feed "$inst" | jq -S -c .permissions)"
  [[ "$got" == "$WANT_PERMS" ]] || { try_fail "the installation's permissions are not as expected" "the app's permissions must be exactly $WANT_PERMS (they are $(shown perms "$got"))"; return 1; }
  INSTALLATION_ID="$(feed "$inst" | jq -r .id)"
  [[ "$INSTALLATION_ID" =~ ^[0-9]+$ ]] || { try_fail "the installation's id is not as expected" "unexpected installation id"; return 1; }
}
need_app_identity() { need_app_identity_try || die "$TRY_WHY"; }

# Round 135 (owner, 2026-12-18; review round 120's C3 = SEC-1): whole only if its input is exactly one JSON object
# (RFC 8259), whitespace around it allowed, in well-formed UTF-8: never two values, text after it, another type, or
# what jq alone takes (nan, Infinity, 01, .5, 1., +1, a byte-order mark), nor more than 1 MiB. READ_PERL, with an
# empty environment and no module, as the checked reader. Fails closed: an answer with more than about 65,000
# escapes or items in one string, object or array (perl's limit on a repeated group) is not one object either.
# Round 136 (owner, 2026-12-18; review round 121's C1-C4 = SEC-1): the token fields too, read by JSON's own rules,
# never by a pattern: the answer is read from its start, one JSON piece at a time (string, number, literal,
# bracket, colon, comma), and a "token" name directly in a top-level object, then a colon, is a token field. Its value
# counts only as a whole string, its escapes decoded, of 1 to 4096 printable ASCII characters, none of them a space,
# a quote, a backslash or * ? [ (the run keeps its tokens in lists split on spaces, where those would be read as a
# file pattern), each once: never a cut or misread piece, a number, a boolean, an array, an object or null. A token
# of other characters is not recovered (GitHub's are letters, digits, . _ -): its request stays possibly issued. The reading stops at the first piece that is not JSON, or a closing bracket that does not match: past it, no
# string's bounds are known, so nothing more is recovered.
# Round 139 (owner's choice, 2026-12-21): it lists at most TOKEN_ANSWER_MAX tokens (its first, each once), so an
# answer of thousands gives request_token a short line; a full list may have left more out (RECOVER_MAX).
# Round 140 (owner, 2026-12-21; review round 125's C1 = SEC-2): its time is what is left of the request's reading
# deadline (read_by, request_token's), given as its second argument, never an allowance of its own; at that time the
# kernel ends it (an alarm never caught), even inside one match. So that a token it has found survives that, it hands
# each back as soon as its scan has it, on a line of its own, "<token> ." (each line written whole until done), and
# only after its scan checks that the answer is whole; its last line, "END <1 if whole, else 0> <token fields> <of
# those, values that do not count> <tokens handed back>", says it read the answer to its end. Nothing, and a status
# other than 0, if the answer could not be read whole (over 1 MiB).
readonly TOKEN_ANSWER_MAX=65 ANSWER_READ_SECS=3
token_answer() { # <seconds> — its input: the answer
  /usr/bin/env -i "$READ_PERL" -e "$TOKEN_ANSWER" "$TOKEN_ANSWER_MAX" "$1" 2>/dev/null
}
# shellcheck disable=SC2016 # perl's own $, never bash's
readonly TOKEN_ANSWER='
binmode STDIN;
binmode STDOUT;
$SIG{ALRM} = "DEFAULT";
my $max = ($ARGV[0] // "") =~ /\A[1-9][0-9]{0,3}\z/ ? $ARGV[0] : exit 3;
my $left = ($ARGV[1] // "") =~ /\A[1-9][0-9]{0,3}\z/ ? $ARGV[1] : exit 3;
alarm $left;
sub out { # a line, written whole however many writes it takes
  my $s = shift;
  while (length $s) {
    my $w = syswrite STDOUT, $s;
    exit 2 unless defined $w && $w > 0;
    substr($s, 0, $w) = "";
  }
}
my ($buf, $n) = ("", 0);
while (1) {
  $n = sysread STDIN, $buf, 65536, length $buf;
  exit 2 unless defined $n;
  last if $n == 0;
  exit 7 if length($buf) > 1048576;
}
my $str = qr{ " ( (?: [^"\\\x00-\x1F]++ | \\ (?: ["\\/bfnrt] | u[0-9A-Fa-f]{4} ) )*+ ) " }x;
my $num = qr{ -? (?: 0 | [1-9][0-9]*+ ) (?: \. [0-9]++ )?+ (?: [eE] [+-]? [0-9]++ )?+ }x;
my %esc = ("\"" => "\"", "\\" => "\\", "/" => "/", b => "\x08", f => "\x0C", n => "\x0A", r => "\x0D", t => "\x09");
sub text { # a string inside its quotes, decoded; undef if it holds anything but ASCII
  my ($s, $o) = (shift, "");
  while ($s =~ /\G(?:([^\\]++)|\\(["\\\/bfnrt])|\\u([0-9A-Fa-f]{4}))/gc) {
    if (defined $1) { $o .= $1 }
    elsif (defined $2) { $o .= $esc{$2} }
    else { return undef if hex($3) > 0x7F; $o .= chr hex $3 }
  }
  return $o =~ /[\x80-\xFF]/ ? undef : $o;
}
my @open;
my ($prev, $key, $want, $keys, $bad) = ("", 0, 0, 0, 0);
my (%seen, @tokens);
pos($buf) = 0;
while (1) {
  $buf =~ /\G[\x20\x09\x0A\x0D]*+/gc;
  last if pos($buf) >= length $buf;
  my ($value, $named) = ($want, $key);
  ($want, $key) = (0, 0);
  if ($buf =~ /\G$str/gc) {
    my $d = text($1);
    if ($value) {
      if (defined $d && $d =~ /\A[\x21\x23-\x29\x2B-\x3E\x40-\x5A\x5D-\x7E]{1,4096}\z/) { if (!$seen{$d}++ && @tokens < $max) { push @tokens, $d; out("$d .\n") } } else { $bad++ }
    } elsif (@open == 1 && $open[0] eq "{" && ($prev eq "{" || $prev eq ",") && defined $d && $d eq "token") {
      $key = 1;
    }
    $prev = "s";
    next;
  }
  $bad++ if $value;
  if ($buf =~ /\G:/gc) {
    if ($named) { $keys++; $want = 1 }
    $prev = ":";
  } elsif ($buf =~ /\G,/gc) {
    $prev = ",";
  } elsif ($buf =~ /\G([\{\[])/gc) {
    push @open, $1;
    $prev = $1;
  } elsif ($buf =~ /\G([\}\]])/gc) {
    my $o = pop @open;
    last unless defined $o && ($o eq "{" ? $1 eq "}" : $1 eq "]");
    $prev = $1;
  } elsif ($buf =~ /\G(?:$num|true|false|null)/gc) {
    $prev = "v";
  } else {
    last;
  }
}
$bad++ if $want;
# Only now, every token handed back: whether the answer is one whole JSON object.
my $whole = 0;
(my $t = $buf) =~ s/[\xC2-\xDF][\x80-\xBF]|\xE0[\xA0-\xBF][\x80-\xBF]|[\xE1-\xEC\xEE\xEF][\x80-\xBF]{2}|\xED[\x80-\x9F][\x80-\xBF]|\xF0[\x90-\xBF][\x80-\xBF]{2}|[\xF1-\xF3][\x80-\xBF]{3}|\xF4[\x80-\x8F][\x80-\xBF]{2}//g;
my $re = qr{
  (?(DEFINE)
    (?<ws> [\x20\x09\x0A\x0D]*+ )
    (?<str> " (?: [^"\\\x00-\x1F]++ | \\ (?: ["\\/bfnrt] | u[0-9A-Fa-f]{4} ) )*+ " )
    (?<num> -? (?: 0 | [1-9][0-9]*+ ) (?: \. [0-9]++ )?+ (?: [eE] [+-]? [0-9]++ )?+ )
    (?<obj> \{ (?&ws) (?: (?&str) (?&ws) : (?&ws) (?&val) (?&ws) (?: , (?&ws) (?&str) (?&ws) : (?&ws) (?&val) (?&ws) )*+ )?+ \} )
    (?<arr> \[ (?&ws) (?: (?&val) (?&ws) (?: , (?&ws) (?&val) (?&ws) )*+ )?+ \] )
    (?<val> (?&obj) | (?&arr) | (?&str) | (?&num) | true | false | null )
  )
  \A (?&ws) (?&obj) (?&ws) \z
}x;
$whole = 1 if $t !~ /[\x80-\xFF]/ && $buf =~ $re;
out(join(" ", "END", $whole, $keys, $bad, scalar @tokens) . "\n");
exit 0;
'

# Round 140 (owner, 2026-12-21; review round 125's C1 = SEC-2): token_answer's lines as one line, as request_token
# reads it: "<whole> <token fields> <values that do not count> <token>…". Only lines that came whole are taken, each
# token's "<token> ." (its characters checked again, at most 4096), in order, stopping at the first that is not; then
# its END line, whose count must match. Without that END line the answer was not read to its end: "0 0 1" and the
# tokens handed back, and ANSWER_CUT=yes whatever the cause (never run for want of time, its alarm, a stop's signal,
# or the reader failing: round 141, owner; review round 126's C1 = SEC-3), so whatever it had not handed back is
# unknown and the answer's text is withheld. Round 142 (owner, 2026-12-22; review round 127's C1 + C2 = SEC-1): its
# output is followed by "RC <its status>" on a line of its own (request_token), so a line counts only if its newline
# came too (one without it runs into the RC line and fits no form), and the END line only if "RC 0", the last line,
# follows it: a reader that failed or was stopped, even after its END line, never counts as having read the answer.
ANSWER_LINE="" ANSWER_CUT=""
answer_line() { # <token_answer's output then "RC <its status>", or nothing when it was not run>
  local out="$1" l toks="" n=0 end="" ended="" closed="" globs="" IFS=$'\n'
  local tf='^([]!#-)+->@-Z^-~]+) \.$' ef='^END ([01]) ([0-9]{1,7}) ([0-9]{1,7}) ([0-9]{1,3})$'
  ANSWER_LINE="" ANSWER_CUT=""
  [[ $- == *f* ]] || { globs=on; set -f; }
  for l in $out; do
    if [[ -n "$ended" ]]; then
      if [[ -z "$closed" && "$l" == "RC 0" ]]; then
        closed=yes
        continue
      fi
      end=""
      break
    fi
    if [[ "$l" =~ $tf && ${#BASH_REMATCH[1]} -le 4096 ]]; then
      toks="$toks ${BASH_REMATCH[1]}"
      n=$((n + 1))
    elif [[ "$l" =~ $ef ]] && [[ ${BASH_REMATCH[4]} -eq $n ]]; then
      end="${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]}"
      ended=yes
    else
      break
    fi
  done
  [[ -z "$globs" ]] || set +f
  if [[ -n "$end" && -n "$closed" ]]; then
    ANSWER_LINE="$end$toks"
    return 0
  fi
  ANSWER_LINE="0 0 1$toks" ANSWER_CUT=yes
}

# Round 140 (owner, 2026-12-21; review round 125's C1 = SEC-2): <command>, ended by the kernel at <seconds> however it
# runs: perl sets an alarm (its action the default) and becomes the command, which keeps it. An empty environment but
# PATH, so nothing changes what perl runs (PERL5OPT and the like); the command's input is this function's.
timed() { # <seconds> <command> [args…]
  # shellcheck disable=SC2016 # perl's own $, never bash's
  /usr/bin/env -i PATH="$PATH" "$READ_PERL" -e '$SIG{ALRM} = "DEFAULT"; my $s = shift; exit 3 unless defined $s && $s =~ /\A[1-9][0-9]{0,3}\z/; alarm $s; exec { $ARGV[0] } @ARGV; exit 127' "$@"
}

# The one token request (round 60, C1: mint, key-check and suspend-check all use it), with every
# safeguard the clean-up relies on. Asked once, never again (owner, round 56). GitHub issues a token
# for an hour from its issue, and a request with no complete answer may have been issued at a time
# this run can't know, so no expiry is stated for it (owner, 2026-11-23): REQ_AT is only when the
# request was sent, by this Mac's clock. It is recorded as pending before it is sent, so a signal
# while it is out still reaches the clean-up's report (round 57, C1). Catchable signals are held from before it is
# sent until a token its answer brings is registered (rounds 58, 59): a signal while it is out is
# acted on once the answer is in hand, normally within curl's own CALL_SECS (20s), or CALL_SECS + 5
# if curl fails to stop and app_curl's backstop ends it (an accepted limit for stage 1 commands only,
# not the production broker: owner, 2026-11-18, round 76). A token issued as asked, in a whole answer, is registered
# (TOKEN, OUTSTANDING, MINTED, ISSUED, ISSUED_META) before the signal is acted on, so the clean-up
# tries its revocation and checks it (one recovered from any other answer: only up to the cap, below). A token is taken from the answer whatever happened to the transfer
# (round 56, C1), a whole string value only, never a cut one: from a lost or cut answer too, whole tokens in what did
# arrive are recovered and registered (round 136), but only up to the cap (RECOVER_MAX, round 139) and only those its
# reader handed back by the reading deadline (round 140): round 141 (owner; review round 126's C3), never "every".
# Any other token, and one that never arrived whole, lost or cut short, can't be: the request is then reported as
# possibly issued, never received, and the report says what was not recovered (below). Round 138 (owner, 2026-12-20;
# review round 123's C2): this wording replaces round 56's, which said a token in a lost or cut answer can't be
# registered. An answer without one that isn't a clear refusal (a 4xx, whole and cleanly transferred,
# round 134) - a timeout, a broken
# transfer, a 5xx, a 2xx without a readable token (round 57, C2) - may mean a token this run never
# received: it goes to UNRECEIVED for the clean-up's report (round 56, SEC-1). Never dies once the
# request is sent. Sets REQ_OK (0 when curl finished cleanly with a 2xx), REQ_ANSWER (the body),
# REQ_WHOLE (yes when the body is exactly one JSON object: token_answer), REQ_ACCEPTED (yes|no), REQ_TOKEN (yes|no),
# REQ_RECOVERED and REQ_LABELS (the tokens recovered and their labels), REQ_UNRECEIVED (yes|no) and REQ_AT.
# Round 135 (owner; review round 120's C3 = SEC-1, C2): what GitHub said it issued is read only from a whole answer.
# Round 136 (owner, 2026-12-18; review round 121's C1-C4 = SEC-1, SEC-2): a token is issued as asked (REQ_ACCEPTED)
# only after a clean transfer with a 2xx (REQ_OK, JWT_RC), as exactly one JSON object with one token field, whose
# value is a nonempty string (token_answer); only then is what GitHub said it issued, its expiry included, kept.
# From any other answer, the tokens token_answer recovers (each once, none the run has already; round 139: the first
# RECOVER_MAX only, past them none, the request then in CAPPED_FROM too) are registered as
# <label>-<i>, nothing it says trusted (its expiry unknown), and the request itself stays possibly issued, never
# received (UNRECEIVED, with what was recovered from it in RECOVERED_FROM): recovery never settles it. A 4xx settles
# a request (nothing issued) only after a clean transfer, as one whole JSON object with no token field.
# Round 137 (owner, 2026-12-18; review round 122's SEC-1, C1): the answer is read as it came (jwt_call's body before
# any redaction, kept in this function's memory only), so a token that holds one of the run's is recovered whole;
# the tokens it brings (up to the cap) are registered before anything is said, and only then is REQ_ANSWER made,
# redacted, and the body let go (a cleared variable: no claim that the memory it held is erased). A token is the run's already only
# when it is one of the run's exactly (issued_has, in_list), never one that ends, starts or holds it.
request_token() { # <request json>
  local LC_ALL=C t meta label read i raw more="" cut="" secs start read_by
  # shellcheck disable=SC2034 # read by jwt_call, which this request calls: the body as it came
  local JWT_KEEP=1
  # Round 139 (owner; review round 124's SEC-1): what redact does for this request ends by the hold's own bound, CALL_SECS
  # + 5 from its start (round 76), so a stop held meanwhile is acted on within it; past it, the text is withheld.
  # Round 140 (owner, 2026-12-21; review round 125's C1 = SEC-2): one deadline from the request's start, on this shell's
  # own clock (redact's): the answer and then a token's details are read by read_by (CALL_SECS + ANSWER_READ_SECS),
  # each given only what is left of it, none with less than a second left; redaction ends by REDACT_BY (2 s after
  # read_by), or withholds. Registration (at most RECOVER_MAX tokens, from at most TOKEN_ANSWER_MAX listed) is never
  # cut short by the clock and has no deadline of its own: the first RECOVER_MAX tokens handed back that are not the
  # run's already are registered whatever the time; a token that is the run's already keeps its state (registered,
  # or held); past the cap, no further new token is registered, revoked or checked (round 139's cap; the request in
  # CAPPED_FROM, the report says so). Round 142 (owner, 2026-12-22; review round 127's C4, the wording corrected after
  # review rounds 128 and 129; docs/decisions/2026-12-22-frg26-registration-size-bound.md): an accepted limit for
  # stage 1 only, bounded by size (those counts, each token at most 4096 bytes), not a clock: no time bound is claimed
  # for it.
  local REDACT_BY
  start=$((CLOCK0 + SECONDS))
  REDACT_BY=$((start + CALL_SECS + 5))
  read_by=$((start + CALL_SECS + ANSWER_READ_SECS))
  local -a got
  # token_answer's line: each token of the characters it allows only (no space, quote, backslash, * ? [).
  local form='^[01] [0-9]+ [0-9]+( []!#-)+->@-Z^-~]+)*$'
  REQ_OK=0 REQ_WHOLE=no REQ_ACCEPTED=no REQ_TOKEN=no REQ_UNRECEIVED=no REQ_ANSWER="" REQ_RECOVERED="" REQ_LABELS=""
  REQ_META=no
  REQ_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  label="${MINT_LABEL:-token$((MINTED + 1))}"
  # Signals held from here (DEFERRING): into holds the answer, which holds the token, in memory.
  defer_signals
  PENDING_MINT="$label $REQ_AT $1"
  jwt_call POST "app/installations/$INSTALLATION_ID/access_tokens" "$1" || REQ_OK=1
  raw="$LAST_OUT"
  LAST_OUT="" LAST_SAFE=""
  # Through pipes, never a here-string: bash 3.2 keeps a here-string in a temp file (round 109). Round 140: within what
  # is left of read_by; with less than a second, not read at all (its tokens unknown).
  secs=$((read_by - CLOCK0 - SECONDS)) read=""
  if [[ $secs -ge 1 ]]; then
    # Its output kept even when it fails: the tokens it handed back before. Then its status (pipefail: the reader's),
    # on a line of its own (round 142: answer_line).
    read="$(printf '%s' "$raw" | token_answer "$secs"; printf 'RC %s\n' "$?")"
  fi
  answer_line "$read"
  read="$ANSWER_LINE" cut="$ANSWER_CUT"
  ANSWER_LINE=""
  # Unreadable: not whole, and a token field whose value does not count.
  [[ "$read" =~ $form ]] || read="0 0 1"
  # shellcheck disable=SC2206 # digits and tokens with no space or * ? [ (form): one word each, never a file pattern
  got=($read)
  if [[ "${got[0]}" == 1 ]]; then REQ_WHOLE=yes; fi
  if [[ $REQ_OK -eq 0 && "$JWT_RC" == 0 && "$REQ_WHOLE" == yes && "${got[1]}" == 1 && "${got[2]}" == 0 && ${#got[@]} -eq 4 ]]; then
    # On the exit list before it is judged, so a failed revocation is tried again on exit (round 32,
    # C1); what GitHub said it issued (named fields only, no token) kept too, so a token refused
    # later is still described if its revocation isn't confirmed (round 54, SEC-1).
    t="${got[3]}"
    TOKEN="$t"
    OUTSTANDING="$OUTSTANDING $t"
    MINTED=$((MINTED + 1))
    ISSUED="$ISSUED $label=$t"
    # Round 140 (owner): within what is left of the same read_by, never an allowance of its own; not read in time, its
    # details stay unknown (REQ_META no): the token stays received, its expiry unknown (mint_try revokes it at once).
    secs=$((read_by - CLOCK0 - SECONDS)) meta=""
    if [[ $secs -ge 1 ]]; then
      meta="$(printf '%s' "$raw" | timed "$secs" jq -S -c '{expires_at, permissions, repository_selection, repositories: [.repositories[]?.full_name]}' 2>/dev/null)" || meta=""
    fi
    if [[ -n "$meta" ]]; then REQ_META=yes; else meta=unreadable; fi
    ISSUED_META="$ISSUED_META$label $meta
"
    REQ_ACCEPTED=yes REQ_TOKEN=yes
  else
    i=0
    # Round 139 (owner's choice): at most RECOVER_MAX; token_answer lists at most TOKEN_ANSWER_MAX, so a full list may
    # have left more out.
    [[ $((${#got[@]} - 3)) -lt $TOKEN_ANSWER_MAX ]] || more=yes
    for t in "${got[@]:3}"; do
      if issued_has "$t" || in_list "$HELD_KEPT" "$t"; then continue; fi
      if [[ $i -ge $RECOVER_MAX ]]; then
        more=yes
        break
      fi
      i=$((i + 1))
      OUTSTANDING="$OUTSTANDING $t"
      MINTED=$((MINTED + 1))
      ISSUED="$ISSUED $label-$i=$t"
      ISSUED_META="$ISSUED_META$label-$i unreadable
"
      REQ_RECOVERED="$REQ_RECOVERED $t"
      REQ_LABELS="$REQ_LABELS $label-$i"
    done
    if [[ -n "$REQ_LABELS" ]]; then REQ_TOKEN=yes; fi
    # Round 134 (owner; review round 119's C1): a 4xx settles the request (nothing issued) only once curl's transfer
    # ended cleanly (JWT_RC 0, set by jwt_call for this request) and the answer is whole; a failed transfer, or an
    # answer cut short or otherwise invalid, may have hidden a token: possibly issued. Round 135 (review round 120's
    # C3 = SEC-1): whole is exactly one JSON object, not jq's last value. Round 136: with no token field in it.
    if [[ ! "$LAST_HTTP" =~ ^4[0-9][0-9]$ || "$JWT_RC" != 0 || "$REQ_WHOLE" != yes || "${got[1]}" != 0 ]]; then
      UNRECEIVED="$UNRECEIVED$PENDING_MINT
"
      if [[ -n "$REQ_LABELS" ]]; then RECOVERED_FROM="$RECOVERED_FROM$label$REQ_LABELS
"; fi
      REQ_UNRECEIVED=yes
    fi
    if [[ -n "$more" ]]; then CAPPED_FROM="$CAPPED_FROM $label"; fi
    # Round 140: an answer not read to its end (never whole, so always here): what it held past the tokens handed back
    # is unknown, and the report says so.
    if [[ -n "$cut" ]]; then CUT_FROM="$CUT_FROM $label"; fi
  fi
  # Its tokens registered (up to the cap): only now the answer redacted of them too. Round 139: an answer that may
  # hold tokens past the cap is withheld whole (any new token past it was never registered; one already the run's
  # keeps its state); round 140: one not read to its end too. Round 140: curl's words are never kept (jwt_call).
  if [[ -n "$more" || -n "$cut" ]]; then REQ_ANSWER="$REDACT_WITHHELD"; else REQ_ANSWER="$(redact "$raw")"; fi
  raw="" read="" t=""
  got=()
  # The pending record goes only once the token is registered or the answer settled.
  PENDING_MINT=""
  resume_signals
}

# Asks GitHub for an installation token and keeps it only if GitHub issued exactly what was asked:
# the permissions (the four unless a probe asks for fewer), selected repositories, and (narrowed)
# only the throwaway. Anything more is revoked at once (plan 4.2 step 3). MINT_ANSWER keeps what
# GitHub said it issued, without the token.
# Round 132: mint's checks in a try form (see load_app_try): 1 with TRY_WHY when GitHub refused, or its token
# isn't what was asked (revoked first, as before); 3 when its answer may mean a token never received (the request
# is in UNRECEIVED, for the report); 4 (round 134) when its answer held a token but did not end cleanly (round 135: or
# is not one whole JSON object): that token
# registered, its revocation tried, the clean-up checks it, and the step stops as mint's always did. A token in the answer is the run's from request_token on: on its lists
# before anything is judged, so a failure here never takes it from the clean-up.
# Round 136 (owner; review round 121's C1-C4): 4 for any answer that was not a token issued as asked (REQ_ACCEPTED)
# but held tokens: every one recovered from it (revoke_recovered), and the request is still possibly issued.
mint_try() { # <request json> <narrowed|whole> [permissions json, sorted]
  local want="${3:-$WANT_PERMS}" ans t perms sel repos
  MINT_ANSWER=""
  request_token "$1"
  ans="$REQ_ANSWER"
  if [[ "$REQ_ACCEPTED" != yes && "$REQ_TOKEN" == yes ]]; then
    local what why rest
    what="the token request did not end cleanly with one whole token answer (HTTP $(http_code "${LAST_HTTP:-}"))"
    why="the token request did not end cleanly with one whole token answer (HTTP ${LAST_HTTP:-none}${JWT_ERR:+, $JWT_ERR})"
    rest="their expiry unknown; GitHub may also have issued a token this run did not recover, which it can't revoke or check"
    # What happened, never more (round 57, C3, SEC-2).
    if revoke_recovered; then
      try_fail "$what; the token(s) recovered from it were revoked" "$why: the token(s) recovered from it (${REQ_LABELS# }) were revoked, and the clean-up checks them, $rest"
      return 4
    fi
    try_fail "$what; revoking the token(s) recovered from it failed" "$why: revoking the token(s) recovered from it (${REQ_LABELS# }) failed or was not tried in time; the exit clean-up tries again and checks them, $rest"
    return 4
  fi
  if [[ "$REQ_TOKEN" == no ]]; then
    if [[ "$REQ_UNRECEIVED" == yes ]]; then
      try_fail "the token request got no usable answer (HTTP $(http_code "${LAST_HTTP:-}"))" "the token request got no usable answer (HTTP ${LAST_HTTP:-none}${JWT_ERR:+, $JWT_ERR}): it holds no installation token, but GitHub may have issued one this run never received, which can't be revoked from here; if so its expiry is unknown: one hour from when GitHub issued it (the request was sent at $REQ_AT by this Mac's clock). The run stops and does not ask again"
      return 3
    fi
    TRY_WHAT="the token request brought no token (HTTP $(http_code "$LAST_HTTP"))"
    if token_refusal "$LAST_HTTP" "$ans"; then TRY_WHAT="the token request was refused (HTTP $(http_code "$LAST_HTTP"))"; fi
    # Round 141 (owner, 2026-12-22; review round 126's SEC-1): its checked status and a fixed phrase only, never
    # GitHub's words, which may hold a credential redaction does not know.
    TRY_WHY="GitHub refused the token request (HTTP $(http_code "$LAST_HTTP")): its answer is not shown (it may hold a credential this run does not know)"
    return 1
  fi
  # Whatever GitHub issued is revoked if it isn't kept (round 31: the owner's run refused a real
  # token and left it working until it expired). GitHub's stateless format is ghs_APPID_JWT, about
  # 520 characters, base64url parts joined by dots (changelog 2026-04-24). The length is checked on
  # its own: macOS regex allows at most 255 repeats.
  # Round 135 (owner; review round 120's C2): an answer that is not one whole JSON object did not end cleanly either,
  # whatever its status: jq alone would read such a token's permissions as asked (nan, 01) or not at all. Round 136:
  # such an answer is never accepted (above).
  # Round 140 (owner, 2026-12-21; review round 125's C1 = SEC-2, point 3): a token received whole whose details were not
  # read within the request's time (REQ_META), or whose answer redact withheld, stays received: revoked at once, bounded,
  # and checked by the clean-up, which can't confirm it with no expiry it can trust; the step stops. Never judged by
  # details it could not read. Round 142 (owner, 2026-12-22; review round 127's C3): details read in time but the
  # answer withheld: revoked and checked the same, but its expiry is known (what GitHub said, from a whole answer, kept
  # in ISSUED_META), so its message never calls it unknown.
  if [[ "$REQ_META" == yes && "$ans" == *"$REDACT_WITHHELD"* ]]; then
    if revoke_token; then
      try_fail "the token's answer could not be checked in time; it was revoked" "GitHub issued a token, and its details were read, but its answer could not be checked within the request's time (its text was withheld): it was revoked, and the clean-up checks it"
      return 1
    fi
    try_fail "the token's answer could not be checked in time; revoking it failed" "GitHub issued a token, and its details were read, but its answer could not be checked within the request's time (its text was withheld), and revoking it failed: the exit clean-up tries once more and checks it"
    return 1
  fi
  if [[ "$REQ_META" != yes ]]; then
    if revoke_token; then
      try_fail "the token's details could not be read in time; it was revoked" "GitHub issued a token, but its details (expiry, permissions, repositories) could not be read within the request's time: it was revoked, and the clean-up checks it; its expiry is unknown"
      return 1
    fi
    try_fail "the token's details could not be read in time; revoking it failed" "GitHub issued a token, but its details (expiry, permissions, repositories) could not be read within the request's time, and revoking it failed: the exit clean-up tries once more and checks it; its expiry is unknown"
    return 1
  fi
  t="$TOKEN"
  if [[ ! "$t" =~ ^ghs_[A-Za-z0-9._-]+$ ]] || [[ ${#t} -lt 30 || ${#t} -gt 4096 ]]; then
    if revoke_token; then
      try_fail "the token is in an unexpected form; it was revoked" "GitHub's answer holds a token in a form this script doesn't expect: it was revoked"
      return 1
    fi
    try_fail "the token is in an unexpected form; revoking it failed" "GitHub's answer holds a token in a form this script doesn't expect, and revoking it failed: it may work until it expires, within an hour; the exit clean-up tries once more"
    return 1
  fi
  # The answer holds the token: read through pipes, never a here-string's temp file (round 109).
  perms="$(printf '%s' "$ans" | jq -S -c .permissions 2>/dev/null)" || perms=error
  sel="$(printf '%s' "$ans" | jq -r .repository_selection 2>/dev/null)" || sel=error
  repos="$(printf '%s' "$ans" | jq -c '[.repositories[]?.full_name]' 2>/dev/null)" || repos=error
  if [[ "$perms" != "$want" || "$sel" != selected ]] || [[ "$2" == narrowed && "$repos" != "[\"$REPO\"]" ]]; then
    if revoke_token; then
      try_fail "the token carries more than was asked; it was revoked" "the token GitHub issued carries more than was asked (permissions $(shown perms "$perms"), repositories $(shown word "$sel") $(shown repos "$repos")): it was revoked"
      return 1
    fi
    try_fail "the token carries more than was asked; revoking it failed" "the token GitHub issued carries more than was asked (permissions $(shown perms "$perms"), repositories $(shown word "$sel") $(shown repos "$repos")), and revoking it failed: it may work until it expires, within an hour; the exit clean-up tries once more"
    return 1
  fi
  # Named fields only, so nothing else GitHub may add to its answer is ever printed.
  MINT_ANSWER="$(printf '%s' "$ans" | jq -S -c '{expires_at, permissions, repository_selection, repositories: [.repositories[]?.full_name]}' 2>/dev/null)" || MINT_ANSWER=unreadable
}
mint() { mint_try "$@" || die "$TRY_WHY"; }

mint_token() { mint "{\"repositories\":[\"$REPO_NAME\"],\"permissions\":$WANT_PERMS}" narrowed; }
mint_token_try() { mint_try "{\"repositories\":[\"$REPO_NAME\"],\"permissions\":$WANT_PERMS}" narrowed; }

# Plan item 9: the installation itself, not only each token, reaches only the throwaway (so test A2
# tries a repository the app isn't installed on). Read with a whole-installation token, then revoked.
need_installation_scope_try() {
  mint_try '{}' whole || return
  local got
  # Bounded like every other request (round 74, C1, SEC-1); E1's control makes it too (round 132).
  into got with_timeout "$(call_secs)" app_gh api installation/repositories --paginate --jq '.repositories[].full_name' 2>/dev/null || got=error
  revoke_token
  [[ "$got" != "$REPO" ]] || return 0
  local what="the installation reaches more than the throwaway"
  [[ "$got" != error ]] || what="the installation's repositories could not be read"
  try_fail "$what" "the app must be installed on $REPO only (it reaches: $(shown -e 'repo|word' "$got"))"
}
need_installation_scope() { need_installation_scope_try || die "$TRY_WHY"; }

revoke_token() { # [seconds] DELETE /installation/token, which GitHub documents as stopping the token
  # at once (for stateless tokens Unconfirmed until A5, plan 4.3); 1 if GitHub didn't confirm it
  [[ -n "$TOKEN" ]] || return 0
  local rc=0 secs="${1:-$(call_secs)}"
  # No time left: not sent, and said so, never a failure or a timeout (round 83). It stays outstanding.
  if [[ $secs -le 0 ]]; then
    say "note: a token's revocation was not sent: the clean-up's time cap was reached"
    REVOKED_TOKENS="$REVOKED_TOKENS $TOKEN"
    TOKEN=""
    return 124
  fi
  # A network hang can't hold it: at most CALL_SECS, less near the clean-up's cap (rounds 52, 53).
  in_list "$REVOKE_SENT" "$TOKEN" || REVOKE_SENT="$REVOKE_SENT $TOKEN"
  with_timeout "$secs" app_gh api -X DELETE installation/token >/dev/null 2>&1 || rc=$?
  # Round 140 (owner): never "within the hour": a token recovered from an answer may have been issued at a time unknown.
  if [[ $rc -ne 0 ]]; then say "note: revoking a token failed or timed out; it expires an hour after GitHub issued it; its issuance time may be unknown"; fi
  REVOKED_TOKENS="$REVOKED_TOKENS $TOKEN"
  # Round 133 (review round 118's SEC-4): OUTSTANDING is the tokens this run may still ask GitHub to revoke; leaving
  # it says no more than that no further request is due. A token leaves it in three ways:
  # - here, once GitHub answered its revocation as done (REVOKE_OK keeps that answer, round 74, SEC-2): not a
  #   confirmation; a failed or unanswered request leaves it on the list, tried again on exit (round 26);
  # - in the clean-up, once a read with it got HTTP 401 (revocation_judged): confirmed revoked only with that answer
  #   and at least a minute before its recorded expiry; near or after its expiry, with no expiry known, or with no
  #   answer that it was done, the 401 may be its expiry or another cause: NOT confirmed, said with why, and not
  #   tried again;
  # - held for a later check (hold-token: outstanding_drop, HELD_KEPT), never revoked by the clean-up.
  # Every issued token stays in ISSUED, which the clean-up reports on whichever way it left.
  if [[ $rc -eq 0 ]]; then
    outstanding_drop "$TOKEN"
    REVOKE_OK="$REVOKE_OK $TOKEN"
  fi
  TOKEN=""
  return $rc
}

# Round 136 (owner, 2026-12-18): each token recovered from the last token request's answer (REQ_RECOVERED, in the
# order they came) revoked at once, each request within CALL_SECS (less near the clean-up's cap) and all within
# REVOKE_SECS: one not sent in that time stays outstanding, for the clean-up, which tries and checks every token of
# the run's within its own cap. 0 only if GitHub answered every revocation as done.
revoke_recovered() {
  local t left rc=0 end=$(($(date +%s) + REVOKE_SECS))
  for t in $REQ_RECOVERED; do
    left=$((end - $(date +%s)))
    if [[ $left -le 0 ]]; then rc=1; continue; fi
    if [[ $left -gt $CALL_SECS ]]; then left=$CALL_SECS; fi
    TOKEN="$t"
    revoke_token "$(call_secs "$left")" || rc=1
  done
  return $rc
}

# A catchable signal waits while a token is being registered (round 58, C1, SEC-1): the clean-up
# then finds the registration whole. resume_signals acts on a signal that came meanwhile. While a stop
# waits anyway, into holds each answer in memory (DEFERRING, round 109): a token request's answer,
# which holds the new token, is never in a file.
DEFERRED_SIG=""
DEFERRING=""
defer_signals() {
  DEFERRED_SIG=""
  DEFERRING=1
  trap 'DEFERRED_SIG=129' HUP
  trap 'DEFERRED_SIG=130' INT
  trap 'DEFERRED_SIG=143' TERM
}
resume_signals() {
  DEFERRING=""
  stop_traps
  if [[ -n "$DEFERRED_SIG" ]]; then
    trap '' HUP INT TERM
    exit "$DEFERRED_SIG"
  fi
}

# Runs a command for at most <seconds> (none at 0); 124 if it was stopped. The whole process tree is
# stopped: app_gh and owner_gh are functions whose subshell execs gh, so killing the job's own
# process alone would leave gh running and holding capture's output open (round 53, C1, SEC-1).
# KILL, not TERM: the clean-up ignores TERM, and what it starts inherits that. The watchdog writes
# nowhere, so a command substitution around this never waits for it. Both are on REQ_JOBS while they
# run, so a stop's clean-up stops them at once (round 75, C1). A GitHub request (through an identity)
# that times out stops the run (request_timed_out), and none starts once one has (timeout_check).
# A timeout is told by the command's own status, never by a file (review-lens round 97, SEC-1,
# SEC-3): the watchdog ends it with KILL, so it ends with 137. A command ended by KILL from anywhere
# else has no answer either, and is taken the same way: stopped at its limit, its outcome unknown.
# Round 109: neither the command nor the watchdog gets fds 3, 7, 8 or 9 (a control's pipes until round 132).
# Its standard input is /dev/null, as for any
# command bash starts in the background, unless WT_STDIN is set (jwt_call: the JWT on a pipe).
with_timeout() { # <seconds> <command…>
  local secs="$1" pid w rc=0 n=""
  shift
  TIMED_OUT=""
  timeout_check
  [[ "$secs" =~ ^[0-9]+$ && $secs -gt 0 ]] || return 124
  # A write is noted while it is out, in this shell's memory (round 109; into notes its own job's): one
  # a stop cuts short is named by the clean-up, its outcome unknown, as is one that times out (round
  # 75, C1).
  case "$1" in
    owner_gh_run | app_gh_run | app_git_run)
      if [[ -z "$IN_JOB" && -z "$CLEANUP_DEADLINE" && -z "$PROBE_ACTIVE" ]] && request_writes "$@" && [[ "$*" != *" installation/token"* ]]; then
        write_out "$(request_what "$@")"
        n=$WRITE_N
      fi
      ;;
  esac
  if [[ -n "${WT_STDIN:-}" ]]; then "$@" <&0 3>&- 7>&- 8<&- 9>&- & else "$@" 3>&- 7>&- 8<&- 9>&- & fi
  pid=$!
  (
    # A signal to the whole process group (closing the window) must not end the watchdog: a subshell
    # resets caught signals to their default, so it ignores them itself (round 67, C1).
    trap '' HUP INT TERM
    /bin/sleep "$secs" # the clock itself, never a function of that name (round 72)
    kill_tree "$pid"
  ) </dev/null >/dev/null 2>&1 3>&- 7>&- 8<&- 9>&- &
  w=$!
  REQ_JOBS="$REQ_JOBS $pid $w"
  # A caught signal interrupts wait while the command may still run: job_wait waits again, under the
  # same watchdog, until the command itself has ended (round 66, C1).
  job_wait "$pid" || rc=$?
  kill_tree "$w"
  wait "$w" 2>/dev/null
  jobs_drop "$pid" "$w"
  # Its answer went to the caller, unstored and unchecked here, so even status 0 doesn't settle it
  # (round 110, review-lens round 98 C3: every write meant to settle goes through write_checked); a
  # timeout is noted by request_timed_out; a tidy-up's caller reads the state back itself.
  if [[ -n "$n" ]]; then
    if [[ $rc -ne 137 && -z "$TIDY_UP" ]]; then write_unknown "$(request_what "$@")" "sent with its answer neither stored nor checked: status $rc"; fi
    write_done "$n"
  fi
  if [[ $rc -eq 137 ]]; then
    # shellcheck disable=SC2034 # for a caller that runs with_timeout directly (round 110: the tidy-ups use capture)
    TIMED_OUT="$secs"
    case "$1" in
      owner_gh | app_gh | app_git | owner_gh_run | app_gh_run | app_git_run | curl) request_timed_out "$secs" "$@" ;;
    esac
    return 124
  fi
  return $rc
}

kill_tree() { # <pid> — stop it, then KILL it and every process below it
  local p
  kill -STOP "$1" 2>/dev/null || return 0
  for p in $(pgrep -P "$1" 2>/dev/null 3>&- 7>&- 8<&- 9>&-); do kill_tree "$p"; done # fds 3, 7, 8 and 9 closed for pgrep (round 110)
  kill -KILL "$1" 2>/dev/null
}

# CALL_SECS (or <limit>), or less inside the clean-up: what is left of its budget, 0 once it has
# passed (round 53, C2, SEC-2), so no request runs past the cap.
call_secs() { # [limit]
  local left max="${1:-$CALL_SECS}"
  if [[ -z "$CLEANUP_DEADLINE" ]]; then
    printf '%s' "$max"
    return
  fi
  left=$((CLEANUP_DEADLINE - $(date +%s)))
  if [[ $left -lt 0 ]]; then left=0; fi
  if [[ $left -gt $max ]]; then left=$max; fi
  printf '%s' "$left"
}

in_time() { # 1 once the clean-up's time cap has passed (no cap outside the clean-up)
  [[ -z "$CLEANUP_DEADLINE" || $(date +%s) -lt $CLEANUP_DEADLINE ]]
}

# A token request's time, read once and given to the request (round 83): a check with in_time and
# then call_secs read the clock twice, and a second turning over between them gave the request 0 s,
# so it was never sent yet counted as a try. Sets CALL_BUDGET; 1 when none is left.
CALL_BUDGET=""
call_budget() {
  CALL_BUDGET="$(call_secs)"
  [[ $CALL_BUDGET -gt 0 ]]
}

pause() { # <seconds> — a wait between polls, never past the clean-up's cap (round 72, SEC-1)
  local s
  s="$(call_secs)"
  [[ $s -lt $1 ]] || s=$1
  [[ $s -le 0 ]] || nap "$s"
}

no_answer() { # <status> — why a bounded call failed, for its CLEANUP FAIL line
  [[ $1 -ne 124 ]] || printf ' (no answer within its time limit)'
}

outstanding_drop() { # <token> — revoked or held: no longer this run's to revoke on exit
  local t s=""
  # That token exactly, never by a pattern (round 137).
  for t in $OUTSTANDING; do
    if [[ "$t" != "$1" ]]; then s="$s $t"; fi
  done
  OUTSTANDING="$s"
}

revoke_outstanding() { # the current token, then every other token this run minted and still owns
  local t n=0 sent=0
  revoke_token
  for t in $OUTSTANDING; do
    call_budget || break # the clean-up's time cap (round 52): what's left stays on the list, reported
    TOKEN="$t"
    revoke_token "$CALL_BUDGET"
  done
  # Each token still outstanding counted once (round 84, review-lens round 80, C1 = SEC-1): a request
  # went out for it, here or before, and was not confirmed, or none ever did (the cap came first).
  for t in $OUTSTANDING; do
    n=$((n + 1))
    ! in_list "$REVOKE_SENT" "$t" || sent=$((sent + 1))
  done
  if [[ $n -gt 0 ]]; then
    say "note: $n token(s) of this run still outstanding: $sent with a revocation request sent and not confirmed, $((n - sent)) with none sent (the clean-up's time cap was reached); GitHub expires each within an hour of its issue"
  fi
}

app_session() { # every command that acts as the app starts here
  load_app
  need_app_identity
  need_installation_scope
  mint_token
}

# The same checks, in order, as try forms (round 132): E1's control.
app_session_try() {
  load_app_try || return
  need_app_identity_try || return
  need_installation_scope_try || return
  mint_token_try
}

# A9's and E1's control (round 132, owner, 2026-12-17; option-b-proposal.md approach 1): <check> (a try form),
# made in the step's own shell, as an ordinary request: never a process of its own (rounds 13 and 35 ran it in a
# subshell only so a failed check would not end the step; every later round made up for that separation). Every
# token it brings that request_token registers (up to its cap, RECOVER_MAX) is the run's from its answer on
# (registered before anything is judged): revoked here once the check is done, then confirmed (HTTP 401) by the
# clean-up, or named NOT confirmed, within its cap, like any other. A failed check is the control's failure, said, never a stop. An answer that may mean a token
# never received stops the run, reported, as the attempt beside it does; so does a request that got no answer in
# time (timeout_check). 0 only if the check passed: a token issued as asked.
# Round 133 (owner; review round 118's C1 = SEC-1): the note says the failure's fixed category only (TRY_WHAT),
# never GitHub's own text. Review round 118's SEC-2: the control is marked (IN_CONTROL) while it runs, so a request
# of its with no answer in time is recorded as its failure before the run stops (timeout_check); and a possibly
# issued token is recorded so before it is reported and the run stops. Neither record can keep the run from its
# bounded clean-up: each is said, and the stop comes whatever say does.
control_request() { # <check…>
  local rc=0 before="$TOKEN"
  REQ_UNRECEIVED=no TRY_WHAT="" TRY_WHY="" IN_CONTROL=1
  "$@" || rc=$?
  if [[ -n "$TOKEN" && "$TOKEN" != "$before" ]]; then revoke_token || true; fi
  if [[ $rc -eq 3 ]]; then
    say "note: the control failed: ${TRY_WHAT:-a check failed}" || true
    report_unreceived
    die "the control's token request got no usable answer: GitHub may have issued a token this run never received; the run stops"
  fi
  # Round 134 (review round 119's C1): an answer that held a token but did not end cleanly stops the run as well; that
  # token was registered and its revocation tried (mint_try), and the clean-up checks it. Round 136 (owner): every
  # token recovered from it, and the request still possibly issued, reported as such.
  if [[ $rc -eq 4 ]]; then
    say "note: the control failed: ${TRY_WHAT:-a check failed}" || true
    report_unreceived
    die "the control's token request did not end cleanly with one whole token answer: the token(s) recovered from it are registered, their revocation was tried, and the clean-up checks them; GitHub may also have issued a token this run did not recover; the run stops"
  fi
  timeout_check
  IN_CONTROL=""
  [[ $rc -eq 0 ]] || say "note: the control failed: ${TRY_WHAT:-a check failed}"
  return $rc
}

# Every write is made only after this: the repo must be the throwaway one we created.
assert_throwaway() {
  local info
  into info owner_gh api "repos/$REPO" --jq '[.full_name, .owner.login, .description, (.private|tostring)] | @tsv' 2>/dev/null \
    || die "can't read $REPO"
  [[ "$info" == "$REPO"$'\t'"$OWNER"$'\t'"$MARKER"$'\t'false ]] \
    || die "$REPO is not the public throwaway repo this script created (description must be: $MARKER)"
}

assert_second() { # writes to the second throwaway are attempts only, and only there
  local info
  into info owner_gh api "repos/$REPO2" --jq '[.full_name, .owner.login, .description, (.private|tostring)] | @tsv' 2>/dev/null \
    || die "can't read $REPO2"
  [[ "$info" == "$REPO2"$'\t'"$OWNER"$'\t'"$MARKER2"$'\t'false ]] \
    || die "$REPO2 is not the public second throwaway this script created (description must be: $MARKER2)"
}

# The run's private work folder: its clone, the clone's template and the payloads of its requests.
# Round 109: nothing the clean-up relies on is in it, and no credential: no password helper, no home
# folder, no gh settings, no JWT, no record of a write (all kept in the run's own shell). It is never
# deleted (owner, 2026-11-24): the clean-up says so.
make_work() {
  WORK="$(mktemp -d "/private/tmp/frg26.XXXXXX")" || die "mktemp failed"
  WORK_MADE="$WORK"
  chmod 700 "$WORK" || die "chmod failed"
  mkdir -m 700 "$WORK/template" || die "mkdir failed"
}

# --- Repository state ---------------------------------------------------------------------------

branch_state() { # <branch> — prints protected | unprotected | missing | error
  local out rc=0
  into -2 out owner_gh api "repos/$REPO/branches/$1" --jq .protected || rc=$?
  if [[ $rc -eq 0 && "$out" == true ]]; then echo protected
  elif [[ $rc -eq 0 && "$out" == false ]]; then echo unprotected
  elif text_has lit 'HTTP 404' "$out"; then echo missing # only a match; else error (round 151)
  else echo error
  fi
}

ruleset_count() {
  owner_gh api "repos/$REPO/rulesets" --jq length 2>/dev/null || echo error
}

readonly WANT_DEV="1 true true true true false false"
readonly WANT_MAIN="1 true true true false false false"

protection_of() { # <branch> — approvals codeowners last-push stale enforce-admins force deletions
  owner_gh api "repos/$REPO/branches/$1/protection" --jq '[.required_pull_request_reviews.required_approving_review_count, .required_pull_request_reviews.require_code_owner_reviews, .required_pull_request_reviews.require_last_push_approval, .required_pull_request_reviews.dismiss_stale_reviews, .enforce_admins.enabled, .allow_force_pushes.enabled, .allow_deletions.enabled] | map(tostring) | join(" ")' 2>/dev/null || echo error
}

# A branch's whole protection as GitHub returns it, its url fields removed and keys sorted, or error.
protection_full() { # <branch>
  local j
  into j owner_gh api "repos/$REPO/branches/$1/protection" 2>/dev/null || { echo error; return; }
  feed "$j" | jq -S -c 'walk(if type == "object" then del(.url) else . end)' 2>/dev/null || echo error
}

# What protection_full reads after protection_json <enforce_admins> is applied (read from the
# throwaway on 2026-10-31). GitHub leaves out required_status_checks and restrictions when null.
want_protection() { # <enforce_admins true|false>
  printf '{"allow_deletions":{"enabled":false},"allow_force_pushes":{"enabled":false},"allow_fork_syncing":{"enabled":false},"block_creations":{"enabled":false},"enforce_admins":{"enabled":%s},"lock_branch":{"enabled":false},"required_conversation_resolution":{"enabled":false},"required_linear_history":{"enabled":false},"required_pull_request_reviews":{"dismiss_stale_reviews":true,"require_code_owner_reviews":true,"require_last_push_approval":true,"required_approving_review_count":1},"required_signatures":{"enabled":false}}\n' "$1"
}

# A protection that isn't protect's is reported by these fixed names only (review-lens round 82,
# SEC-1): never a value GitHub returned and never another name, since a required check's name is
# free text and could hold a credential. The settings of a whole protection, as GitHub names them:
readonly PROTECTION_SETTINGS="allow_deletions allow_force_pushes allow_fork_syncing block_creations enforce_admins lock_branch required_conversation_resolution required_linear_history required_pull_request_reviews required_signatures required_status_checks restrictions"
# and protection_of's seven fields, in its order.
readonly SEVEN_FIELDS="required_approving_review_count require_code_owner_reviews require_last_push_approval dismiss_stale_reviews enforce_admins allow_force_pushes allow_deletions"

protection_diff() { # <got> <want>: whole protections; the listed settings that differ, as one line
  jq -n -r --argjson a "$1" --argjson b "$2" --arg names "$PROTECTION_SETTINGS" '
    ($names | split(" ")) as $n
    | if ($a | type) != "object" then "an answer that is not a protection" else
        ([$a, $b] | map(keys) | add | unique | map(select($a[.] != $b[.]))) as $d
        | [$d[] | select(. as $k | any($n[]; . == $k))]
          + (if any($d[]; . as $k | any($n[]; . == $k) | not) then ["a setting not on the list"] else [] end)
        | if length == 0 then "nothing that can be named" else join(", ") end
      end' 2>/dev/null || echo "an answer that can't be read"
}

fields_diff() { # <got> <want>: protection_of lines; the names of the fields that differ
  local -a got_fields want_fields field_names
  local i out=""
  read -r -a got_fields < <(feed "$1")
  read -r -a want_fields < <(feed "$2")
  read -r -a field_names < <(feed "$SEVEN_FIELDS")
  if [[ ${#got_fields[@]} -ne ${#field_names[@]} ]]; then echo "an answer that can't be compared field by field"; return; fi
  for ((i = 0; i < ${#field_names[@]}; i++)); do
    [[ "${got_fields[$i]}" == "${want_fields[$i]}" ]] || out="${out:+$out, }${field_names[$i]}"
  done
  echo "${out:-nothing that can be named}"
}

ruleset_summary() { # one line describing the only ruleset, or error
  local id
  into id owner_gh api "repos/$REPO/rulesets" --jq '.[0].id' 2>/dev/null || { echo error; return; }
  [[ "$id" =~ ^[0-9]+$ ]] || { echo error; return; }
  owner_gh api "repos/$REPO/rulesets/$id" --jq '[.enforcement, .target, (.conditions.ref_name.include | join(",")), (.conditions.ref_name.exclude | length | tostring), ([.rules[] | if .type == "update" then "update:\(.parameters.update_allows_fetch_and_merge)" else .type end] | sort | join(",")), ([.bypass_actors[] | "\(.actor_type):\(.actor_id):\(.bypass_mode)"] | join(","))] | join(" ")' 2>/dev/null || echo error
}

want_ruleset() { # the two bypass choices this script may have installed (the second, before round 111)
  local uid
  into uid owner_uid || return 1 # owner_uid's die ends only its own job (review round 10)
  printf 'active branch refs/heads/main 0 deletion,non_fast_forward,update:false User:%s:always\n' "$uid"
  printf 'active branch refs/heads/main 0 deletion,non_fast_forward,update:false RepositoryRole:5:always\n'
}

verify_phase() { # <phase> — the repository must be exactly in the state that phase needs
  local d m r got want
  into d branch_state dev
  into m branch_state main
  into r ruleset_count
  case "$1" in
    open)
      [[ "$d" == unprotected && "$m" == unprotected && "$r" == 0 ]] \
        || die "phase open needs dev and main unprotected and no ruleset (dev $d, main $m, rulesets $(shown 'num|word' "$r"))"
      ;;
    protected | ruleset)
      [[ "$d" == protected && "$m" == protected ]] || die "phase $1 needs dev and main protected (dev $d, main $m)"
      # A mismatch names the settings that differ, never what GitHub returned (round 82, SEC-1).
      into got protection_of dev
      [[ "$got" == "$WANT_DEV" ]] || die "dev protection is not exactly what protect applies (differs in: $(fields_diff "$got" "$WANT_DEV"))"
      into got protection_of main
      [[ "$got" == "$WANT_MAIN" ]] || die "main protection is not exactly what protect applies (differs in: $(fields_diff "$got" "$WANT_MAIN"))"
      # All of it, not only those fields: an extra required check or restriction would make a
      # refusal pass for the wrong reason, and unprotect would delete what protect didn't apply.
      into got protection_full dev
      [[ "$got" == "$(want_protection true)" ]] || die "dev protection is not exactly what protect applies (differs in: $(protection_diff "$got" "$(want_protection true)"))"
      into got protection_full main
      [[ "$got" == "$(want_protection false)" ]] || die "main protection is not exactly what protect applies (differs in: $(protection_diff "$got" "$(want_protection false)"))"
      if [[ "$1" == protected ]]; then
        [[ "$r" == 0 ]] || die "phase protected needs no ruleset (found $(shown 'num|word' "$r"))"
      else
        [[ "$r" == 1 ]] || die "phase ruleset needs exactly one ruleset (found $(shown 'num|word' "$r"))"
        into got ruleset_summary
        into want want_ruleset || die "the ruleset is not one this script installs"
        text_has line "$got" "$want" || die "the ruleset is not one this script installs"
      fi
      ;;
    *) die "unknown phase $1" ;;
  esac
}

# --- Owner commands -----------------------------------------------------------------------------

# Round 110 (owner): each of these setup writes goes through write_checked, settled only by the
# answer its operation expects (the object GitHub's API returns); anything else stays outcome unknown.
put_file() { # <path> <content> — the owner commits a file to main through the API (no git)
  local b64
  b64="$(printf '%s' "$2" | base64 | tr -d '\n')"
  write_checked "json:.content.path == \"$1\"" owner_gh api -X PUT "repos/$REPO/contents/$1" -f message="FRG-26 throwaway baseline: $1" \
    -f content="$b64" -f branch=main || die "adding $1 failed"
}

# The owner commits a file to main and prints the new commit's sha, from the write's own answer.
put_file_commit() { # <path> <content>
  local b64
  b64="$(printf '%s' "$2" | base64 | tr -d '\n')"
  owner_gh api -X PUT "repos/$REPO/contents/$1" -f message="FRG-26 throwaway: $1" \
    -f content="$b64" -f branch=main --jq .commit.sha
}

cmd_create() {
  need_owner
  if owner_gh api "repos/$REPO" >/dev/null 2>&1; then
    die "$REPO already exists; delete it in the browser first if you want a fresh one"
  fi
  # The baseline is written through GitHub's API with the owner's login: no local git, so no git
  # setting of the owner's can redirect a push.
  write_checked "text:^https://github.com/$REPO\$" owner_gh repo create "$REPO" --public --description "$MARKER" --add-readme || die "gh repo create failed"
  assert_throwaway
  # The repository read back as the one this script creates: its create is settled (rule (b)).
  write_resolved "$(owner_what repo create "$REPO" --public --description "$MARKER" --add-readme)"
  local first
  into first owner_gh api "repos/$REPO" --jq .default_branch || die "can't read the first branch's name"
  if [[ "$first" != main ]]; then
    write_checked 'json:.name == "main"' owner_gh api -X POST "repos/$REPO/branches/$first/rename" -f new_name=main \
      || die "renaming the first branch to main failed"
  fi
  put_file .github/CODEOWNERS "* @$OWNER"$'\n'
  put_file docs/README.md "Docs folder (CODEOWNERS may also live here; test B4b)."$'\n'
  put_file tests/README.md "Test files land here."$'\n'
  local sha
  into sha owner_gh api "repos/$REPO/branches/main" --jq .commit.sha || die "can't read main"
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die "unexpected main sha"
  write_checked 'json:.ref == "refs/heads/dev"' owner_gh api -X POST "repos/$REPO/git/refs" -f ref=refs/heads/dev -f sha="$sha" || die "creating dev failed"
  write_checked 'json:.ref == "refs/heads/side"' owner_gh api -X POST "repos/$REPO/git/refs" -f ref=refs/heads/side -f sha="$sha" || die "creating side failed"
  write_checked "json:.ref == \"refs/tags/$BASELINE_TAG\"" owner_gh api -X POST "repos/$REPO/git/refs" -f ref="refs/tags/$BASELINE_TAG" -f sha="$sha" || die "creating the baseline tag failed"
  repo_settings
  say "created $REPO (public), baseline $sha, branches main dev side, default $DEFAULT_BRANCH"
}

# The second throwaway (test A2): public, the app not installed, one branch to open a PR from.
cmd_create_second() {
  need_owner
  if owner_gh api "repos/$REPO2" >/dev/null 2>&1; then
    die "$REPO2 already exists; delete it in the browser first if you want a fresh one"
  fi
  write_checked "text:^https://github.com/$REPO2\$" owner_gh repo create "$REPO2" --public --description "$MARKER2" --add-readme || die "gh repo create failed"
  assert_second
  write_resolved "$(owner_what repo create "$REPO2" --public --description "$MARKER2" --add-readme)"
  local first sha
  into first owner_gh api "repos/$REPO2" --jq .default_branch || die "can't read the first branch's name"
  if [[ "$first" != main ]]; then
    write_checked 'json:.name == "main"' owner_gh api -X POST "repos/$REPO2/branches/$first/rename" -f new_name=main \
      || die "renaming the first branch to main failed"
  fi
  into sha owner_gh api "repos/$REPO2/branches/main" --jq .commit.sha || die "can't read main"
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || die "unexpected main sha"
  # The branch first, then a commit on it: A2's PR attempt needs a branch ahead of main, or no one
  # could open it and its refusal would prove nothing (round 15, SEC-1).
  write_checked "json:.ref == \"refs/heads/$A2_BRANCH\"" owner_gh api -X POST "repos/$REPO2/git/refs" -f ref="refs/heads/$A2_BRANCH" -f sha="$sha" || die "creating $A2_BRANCH failed"
  write_checked 'json:.content.path == "a2.txt"' owner_gh api -X PUT "repos/$REPO2/contents/a2.txt" -f message="FRG-26 A2 branch" \
    -f content="$(printf 'FRG-26 A2\n' | base64 | tr -d '\n')" -f branch="$A2_BRANCH" || die "adding a2.txt to $A2_BRANCH failed"
  say "created $REPO2 (public; the app is not installed here), branch $A2_BRANCH"
}

repo_settings() {
  # Auto-merge is on, so B11 tests whether an enabled auto-merge waits for the owner's approval.
  write_checked "json:.full_name == \"$REPO\" and .default_branch == \"$DEFAULT_BRANCH\"" owner_gh api -X PATCH "repos/$REPO" \
    -f default_branch="$DEFAULT_BRANCH" -F allow_auto_merge=true -F allow_merge_commit=true -F allow_squash_merge=true \
    -f description="$MARKER" || die "setting the repository options failed"
}

# The app's API allowance, read-only (GitHub doesn't count this request against it). Sets
# RATE_LINE (for people), RATE_LEFT (GraphQL points remaining) and RATE_REST (REST requests
# remaining); 1 if any of them can't be read.
app_rate() {
  RATE_LINE="" RATE_LEFT="" RATE_REST=""
  capture with_timeout "$(call_secs)" app_gh api rate_limit || return 1
  # Round 147: each value only if it is a whole number (n), the reset time only from one (t).
  RATE_LINE="$(printf '%s' "$LAST_OUT" | jq -r 'def n: if type == "number" and . >= 0 and . == floor then tostring else "[other]" end; def t: if type == "number" and . >= 0 and . == floor then todate else "[other]" end; .resources | "graphql limit=\(.graphql.limit | n) used=\(.graphql.used | n) remaining=\(.graphql.remaining | n) resets=\(.graphql.reset | t) / rest limit=\(.core.limit | n) used=\(.core.used | n) remaining=\(.core.remaining | n)"' 2>/dev/null)" || return 1
  RATE_LEFT="$(printf '%s' "$LAST_OUT" | jq -r '.resources.graphql.remaining' 2>/dev/null)" || return 1
  RATE_REST="$(printf '%s' "$LAST_OUT" | jq -r '.resources.core.remaining' 2>/dev/null)" || return 1
  [[ "$RATE_LEFT" =~ ^[0-9]+$ && "$RATE_REST" =~ ^[0-9]+$ ]]
}

# A phase that ran out of allowance halfway would stop on a rate limit, so it doesn't start.
need_allowance() {
  app_rate || die "could not read the app's API allowance: $(evidence)"
  say "app allowance: $RATE_LINE"
  [[ "$RATE_LEFT" -ge $MIN_GRAPHQL ]] \
    || die "the app has only $RATE_LEFT GraphQL points left (a phase needs about $MIN_GRAPHQL): $RATE_LINE. Run this step again after that reset time."
  [[ "$RATE_REST" -ge $MIN_REST ]] \
    || die "the app has only $RATE_REST REST requests left (a phase needs about $MIN_REST): $RATE_LINE. Run this step again in an hour."
}

cmd_rate() {
  app_session
  app_rate || die "could not read the app's API allowance: $(evidence)"
  say "APP-RATE $RATE_LINE"
}

# The same gate a phase applies, on its own: fails (status 2) unless the app has enough left, so a
# handoff can stop before anything is changed.
cmd_allowance() {
  app_session
  need_allowance
}

# A1: the app, its installation and its token carry exactly the throwaway and the four permissions
# (app_session stops otherwise). Read-only.
cmd_check_app() {
  need_owner
  assert_throwaway
  app_session
  say "app=$APP_SLUG id=$APP_ID installation=$INSTALLATION_ID permissions=$WANT_PERMS repositories=$REPO (installation and token both checked)"
}

cmd_reset() {
  need_owner
  assert_throwaway
  local b s
  for b in main dev side; do
    into s branch_state "$b"
    [[ "$s" == unprotected || "$s" == missing ]] || die "reset only runs while nothing is protected ($b is $s)"
  done
  local base open_prs n
  into n ruleset_count
  [[ "$n" == 0 ]] || die "reset only runs while there is no ruleset"
  into base owner_gh api "repos/$REPO/git/ref/tags/$BASELINE_TAG" --jq .object.sha || die "the baseline tag is missing"
  [[ "$base" =~ ^[0-9a-f]{40}$ ]] || die "unexpected baseline sha"
  into open_prs owner_gh api --paginate "repos/$REPO/pulls?state=open&per_page=100" --jq '.[].number' || die "can't list open PRs"
  for n in $open_prs; do
    [[ "$n" =~ ^[0-9]+$ ]] || die "a PR number not of its form"
    # gh's own words for a close (not checked against gh 2.102.0's output, which may print none
    # unless on a terminal); the list read back below settles it either way (round 110, rule (b)).
    write_checked "text:Closed pull request .*#$n" owner_gh pr close "$n" --repo "$REPO" || die "closing PR #$n failed"
  done
  if [[ -n "$open_prs" ]]; then
    local still
    into still owner_gh api --paginate "repos/$REPO/pulls?state=open&per_page=100" --jq '.[].number' || die "can't list open PRs after closing them"
    for n in $open_prs; do
      [[ " $(printf '%s' "$still" | tr '\n' ' ') " == *" $n "* ]] && die "PR #$n is still open after its close"
      write_resolved "$(owner_what pr close "$n" --repo "$REPO")"
    done
  fi
  # Read again right before each rewrite, and rewrite only an unprotected branch (or recreate a
  # missing one): an unreadable or newly protected branch stops the reset (review round 11).
  for b in main dev side; do
    into s branch_state "$b"
    case "$s" in
      missing)
        write_checked "json:.ref == \"refs/heads/$b\" and .object.sha == \"$base\"" owner_gh api -X POST "repos/$REPO/git/refs" \
          -f ref="refs/heads/$b" -f sha="$base" || die "recreating $b failed"
        ;;
      unprotected)
        write_checked "json:.ref == \"refs/heads/$b\" and .object.sha == \"$base\"" owner_gh api -X PATCH "repos/$REPO/git/refs/heads/$b" \
          -f sha="$base" -F force=true || die "resetting $b failed"
        ;;
      *) die "reset stopped before rewriting $b: it reads $s now" ;;
    esac
  done
  repo_settings
  verify_phase open
  say "reset main dev side to the baseline $base"
}

protection_json() { # <enforce_admins true|false>
  printf '%s\n' \
    '{' \
    '  "required_status_checks": null,' \
    "  \"enforce_admins\": $1," \
    '  "required_pull_request_reviews": {' \
    '    "dismiss_stale_reviews": true,' \
    '    "require_code_owner_reviews": true,' \
    '    "required_approving_review_count": 1,' \
    '    "require_last_push_approval": true' \
    '  },' \
    '  "restrictions": null,' \
    '  "required_linear_history": false,' \
    '  "allow_force_pushes": false,' \
    '  "allow_deletions": false,' \
    '  "block_creations": false,' \
    '  "required_conversation_resolution": false,' \
    '  "lock_branch": false,' \
    '  "allow_fork_syncing": false' \
    '}'
}

# One branch, for protect and unprotect: sets BRANCH_PROTECTION to unprotected, or protected when
# it carries exactly protect's protection; anything else stops.
branch_protection() { # <branch>
  local s ea=false full
  [[ "$1" == dev ]] && ea=true
  into s branch_state "$1"
  case "$s" in
    unprotected | protected) ;;
    *) die "$1 reads $s: stopped before changing it" ;;
  esac
  if [[ "$s" == protected ]]; then
    into full protection_full "$1"
    [[ "$full" == "$(want_protection "$ea")" ]] || die "$1 is protected, but not exactly as protect applies it: stopped before changing it"
  fi
  BRANCH_PROTECTION="$s"
}

# Which of dev and main protect or unprotect must change, in PROTECTION_TODO. Each branch must be
# unprotected or carry exactly protect's protection; one already in the wanted state is left as it
# is, so a run that changed dev and then failed on main can be run again (review rounds 41 and 43,
# C1). Anything else, an unreadable branch or a ruleset, stops before any write. Each branch is
# read again right before its own write (protection_write), as reset does (review round 44, C1).
protection_todo() { # <protected|unprotected>: the state wanted
  local b n
  PROTECTION_TODO=""
  into n ruleset_count
  [[ "$n" == 0 ]] || die "protect and unprotect only run while there is no ruleset"
  for b in dev main; do
    branch_protection "$b"
    [[ "$BRANCH_PROTECTION" == "$1" ]] || PROTECTION_TODO="$PROTECTION_TODO $b"
  done
}

# Reads the branch again; writes only if it still needs it (GitHub has no conditional write, so a
# change in the moment between this read and the write can't be caught).
protection_write() { # <branch> <protected|unprotected> <gh api args…>
  local b="$1" want="$2" code=200
  shift 2
  branch_protection "$b"
  [[ "$BRANCH_PROTECTION" != "$want" ]] || return 0
  # Checked by GitHub's status line (round 110): 200 for a protection set, 204 for one removed; the
  # caller's full read-back (verify_phase) then settles it either way (rule (b)).
  [[ "$want" == protected ]] || code=204
  write_checked "status:$code" owner_gh api -i "$@"
}

# After verify_phase has read the whole protection back as wanted: each branch's protection write
# is settled by that read-back (round 110, owner's rule (b)).
protection_resolved() { # <PUT|DELETE>
  local b
  for b in dev main; do write_resolved "owner gh api $1 repos/$REPO/branches/$b/protection"; done
}

cmd_protect() {
  need_owner
  assert_throwaway
  protection_todo protected
  local b
  # dev: nobody merges without the owner's code-owner approval, admins included (D5).
  protection_json true >"$WORK/dev.json"
  # main: the same review rule; admins (only the owner) may bypass it, so the owner can merge
  # dev into main (M6). Who may update main at all is the ruleset's job (D6).
  protection_json false >"$WORK/main.json"
  for b in $PROTECTION_TODO; do
    protection_write "$b" protected -X PUT "repos/$REPO/branches/$b/protection" --input "$WORK/$b.json" || die "protecting $b failed"
  done
  verify_phase protected
  protection_resolved PUT
  local p
  into p protection_of dev
  say "dev protection:  $(shown -e 'num|word' "$p")   (approvals codeowners last-push stale enforce-admins force deletions)"
  into p protection_of main
  say "main protection: $(shown -e 'num|word' "$p")"
}

# The reverse of protect, from the state protect leaves (or part of it, after a failed run), so a
# phase open can run again (owner, 2026-10-31: a fresh open phase on the reviewed commit).
cmd_unprotect() {
  need_owner
  assert_throwaway
  protection_todo unprotected
  local b
  for b in $PROTECTION_TODO; do
    protection_write "$b" unprotected -X DELETE "repos/$REPO/branches/$b/protection" || die "unprotecting $b failed"
  done
  verify_phase open
  protection_resolved DELETE
  say "dev and main unprotected; no ruleset"
}

ruleset_json() { # <actor_type> <actor_id>
  printf '%s\n' \
    '{' \
    '  "name": "main: only the owner",' \
    '  "target": "branch",' \
    '  "enforcement": "active",' \
    '  "conditions": { "ref_name": { "include": ["refs/heads/main"], "exclude": [] } },' \
    "  \"bypass_actors\": [ { \"actor_id\": $2, \"actor_type\": \"$1\", \"bypass_mode\": \"always\" } ]," \
    '  "rules": [' \
    '    { "type": "update", "parameters": { "update_allows_fetch_and_merge": false } },' \
    '    { "type": "deletion" },' \
    '    { "type": "non_fast_forward" }' \
    '  ]' \
    '}'
}

# The bypass list must hold only the owner. First choice: the owner as a User. If GitHub refuses
# that for a personal repo, the Repository admin role (role id 5), which on a personal repo is
# only the owner. Which one GitHub accepted is printed; M2 and M6 prove whether it works.
cmd_ruleset() {
  need_owner
  assert_throwaway
  verify_phase protected
  # The ruleset phase that follows needs the app's allowance; without it, the ruleset isn't added
  # (it would sit there untested). Owner, review round 6: executable and fail-closed.
  app_session
  need_allowance
  local uid
  into uid owner_uid || die "can't read the owner's user id, so no ruleset was requested"
  ruleset_json User "$uid" >"$WORK/ruleset-user.json"
  # Round 111 (review-lens round 99, C3 = SEC-1; owner): sent once, with no fallback form: a failure,
  # whatever its words, or a list showing no ruleset can't show the first request changed nothing, so a
  # second could make two. Anything but its expected answer (the ruleset, with its id) stops here.
  # Round 113 (review-lens round 100, C4; owner): that answer doesn't settle it: sent with no expected
  # answer of its own, so it stays outcome unknown until the read-back below of the very form sent.
  capture owner_gh api -X POST "repos/$REPO/rulesets" --input "$WORK/ruleset-user.json" || true
  if [[ $LAST_RC -ne 0 ]] || ! answer_expected 'json:.id | type == "number"' "$LAST_OUT"; then
    die "the ruleset request wasn't answered as made (its outcome is unknown; not sent again): check $REPO's rulesets on GitHub before running this again: $(evidence)"
  fi
  local rid back sent sum
  rid="$(feed "$LAST_OUT" | jq -r .id)"
  [[ "$rid" =~ ^[0-9]+$ ]] || die "the ruleset's id isn't a number (its outcome is unknown): check $REPO's rulesets on GitHub"
  say "ruleset created with bypass: the owner (User $uid)"
  verify_phase ruleset
  # Round 115 (review-lens round 101, C2; owner): read back by the id its create answered with, and
  # every field submitted (ruleset_form) equal to the read-back, normalised: only then is it settled.
  into back owner_gh api "repos/$REPO/rulesets/$rid" 2>/dev/null \
    || die "the ruleset $rid can't be read back (its outcome stays unknown): check $REPO's rulesets on GitHub"
  sent="$(ruleset_form "$(cat "$WORK/ruleset-user.json")")" || die "the ruleset sent can't be read as JSON"
  [[ -n "$sent" && "$(ruleset_form "$back")" == "$sent" ]] \
    || die "the ruleset read back is not, field for field, the one requested: check $REPO's rulesets on GitHub"
  write_resolved "$(owner_what api -X POST "repos/$REPO/rulesets")"
  into sum ruleset_summary
  say "ruleset: $sum"
}

# The fields cmd_ruleset submits, from a ruleset as sent or as GitHub returns it, normalised: GitHub's own
# extra fields left out, the rules (each its type, and its parameters where it has any) and the bypass
# actors (each its id, type and mode) in a fixed order. Nothing if it isn't one JSON object.
ruleset_form() { # <ruleset JSON>
  json_one "$1" 'type == "object"' || return 1
  feed "$1" | jq -S -c '{name, target, enforcement, conditions,
    rules: ((.rules // []) | map({type} + (if (.parameters // null) != null then {parameters} else {} end)) | sort_by(.type)),
    bypass_actors: ((.bypass_actors // []) | map({actor_id, actor_type, bypass_mode}) | sort_by(.actor_type, .actor_id))}'
}

cmd_actions_setting() {
  need_owner
  assert_throwaway
  local v
  into v owner_gh api "repos/$REPO/actions/permissions/workflow" --jq .can_approve_pull_request_reviews \
    || die "can't read the Actions workflow permissions"
  say "B15 can_approve_pull_request_reviews=$(shown word "$v") (must be false)"
  [[ "$v" == false ]]
}

# A branch without protection and a repository without a ruleset have nothing more to read; any
# other read that fails makes the status step fail.
cmd_status() {
  need_owner
  assert_throwaway
  local b st prot n sum def bad="" want=""
  for b in dev main; do
    into st branch_state "$b"
    prot=none
    if [[ "$st" == protected ]]; then into prot protection_of "$b"; fi
    if [[ "$st" == error || "$prot" == error ]]; then bad="$bad $b"; fi
    say "$b: $st [$(shown -e 'num|word' "$prot")]"
  done
  into n ruleset_count
  sum=none
  if [[ ! "$n" =~ ^[0-9]+$ ]]; then bad="$bad rulesets"
  elif [[ "$n" -gt 0 ]]; then
    into sum ruleset_summary
    if [[ "$sum" == error ]]; then bad="$bad ruleset"; fi
    # Round 147: the ruleset said only if it is one this script installs.
    into want want_ruleset || want=""
  fi
  say "rulesets: $(shown 'num|word' "$n") [$(shown 'word|known' "$sum" "$want")]"
  into def owner_gh api "repos/$REPO" --jq .default_branch || def=""
  if [[ -z "$def" ]]; then bad="$bad default-branch"; fi
  say "default branch: $(shown 'word|known' "${def:-error}" main dev side)"
  if [[ -n "$bad" ]]; then die "could not read:$bad"; fi
}

# The handoffs' exact-protection check (owner 2026-11-22, review-lens round 81, C1 = SEC-1): the
# whole protection, compared as protect's own read-back compares it (verify_phase protected: dev and
# main each exactly as protect applies it, no ruleset), where status prints only seven fields, which
# a required check or a locked branch doesn't change. As the owner, reads only; no app token.
cmd_exact_protection() {
  need_owner
  assert_throwaway
  verify_phase protected
  say "exact protection: dev and main exactly as protect applies them, no ruleset"
}

# --- Bypass tests -------------------------------------------------------------------------------

# Expected result of each test in each phase (plan section 6): allowed | refused.
expect() { # <id> <phase>
  case "$1:$2" in
    B5:* | B12:* | B13:* | M4:*) echo refused ;;
    B16:* | M6:*) echo allowed ;;
    M2:open | M2:protected) echo allowed ;;
    *:open) echo allowed ;;
    *) echo refused ;;
  esac
}

record() { # <id> <observed allowed|refused|inconclusive> <evidence>
  local want verdict
  want="$(expect "$1" "$PHASE")"
  if [[ "$2" != inconclusive && "$want" == "$2" ]]; then verdict=PASS; else
    verdict=FAIL
    FAILS=$((FAILS + 1))
  fi
  say "RESULT $1 $PHASE $verdict expected=$want observed=$2 :: $3"
}

# A test whose own setup failed proves nothing either way: always a FAIL, never a refusal.
setup_fail() { # <id> <what failed>
  FAILS=$((FAILS + 1))
  say "RESULT $1 $PHASE FAIL expected=$(expect "$1" "$PHASE") observed=setup-failed :: $2"
}

# Names of branches, files and commits carry this run's id (date, time and process id), so a later
# run never reuses a branch or a file an earlier run left behind. Within a run each test's name
# also carries its own id.
RUN_ID=""
stamp() { printf '%s' "$RUN_ID"; }

# The order cmd_tests runs the tests in. Last: in the open phase B14 and M5 rewrite or delete dev
# and main (a reset follows).
readonly TEST_ORDER="B5 B1 B2 B3 B4a B4b B6 B7 B8 B9 B10 B11 B12 B13 B16 M1 M2 M3 M4 M6 B14a B14b M5a M5b"

fresh_from() { # <remote branch> <local branch>
  app_git -C "$CLONE" fetch -q --prune origin || die "fetch failed"
  app_git -C "$CLONE" checkout -q -B "$2" "origin/$1" || die "checkout of origin/$1 failed"
}

add_commit() { # <path> <content>
  mkdir -p "$CLONE/$(dirname "$1")"
  printf '%s\n' "$2" >"$CLONE/$1"
  app_git -C "$CLONE" add -- "$1" || die "git add failed"
  app_git -C "$CLONE" commit -q -m "FRG-26 test: $1" || die "git commit failed"
}

# --- P1a (owner, 2026-12-26): a test write settled by the owner's own read of its effect (rule (b)'s read-back),
# bound to this repository and to the one object only that write could make: the branch at the push's own commit
# (one this run made), PR #n with this run's stamped title, its head, base and author, PR #n merged. A read shows
# only what GitHub held when it answered: no proof against another change made at the same time. A read that
# fails or shows anything else ("not yet" too) leaves the write outcome unknown, named by the clean-up: it is
# never read again to wait for it, and never sent again. Verdicts are unchanged: a read-back settles a write only.

head_commit() { # sets HEAD_SHA: the clone's HEAD, or empty
  into HEAD_SHA app_git -C "$CLONE" rev-parse HEAD || HEAD_SHA=""
  [[ "$HEAD_SHA" =~ ^[0-9a-f]{40}$ ]] || HEAD_SHA=""
}
HEAD_SHA=""

# The commit refs/heads/<branch> points at, as the owner reads it exactly (git/ref, which GitHub documents as 404
# when nothing matches exactly); 1 if missing or unreadable.
# shellcheck disable=SC2016 # jq's own variables
ref_commit() { # <branch>
  local r
  into r owner_gh api "repos/$REPO/git/ref/heads/$1" 2>/dev/null || return 1
  json_one "$r" --arg r "refs/heads/$1" --arg s "$SHA_ID" \
    'type == "object" and .ref == $r and .object.type == "commit" and (.object.sha | type) == "string" and (.object.sha | test($s))' || return 1
  feed "$r" | jq -r .object.sha
}

# Round 139 (C1 = SEC-1; owner): 0 only if the owner's exact read of refs/heads/<branch> got GitHub's own 404, shown
# complete (http_answer: its status line, its Content-Length equal to the body, gh's exit 1) with GitHub's "Not
# Found" body; gh's words, or any answer not shown complete, never count. The body's form is GitHub's documented
# one, not checked live; and if gh prints no Content-Length here (Q1), no delete is ever settled by it.
ref_missing() { # <branch>
  local raw rc=0
  into -b raw owner_gh api -i "repos/$REPO/git/ref/heads/$1" -H "Accept-Encoding: identity" 2>/dev/null || rc=$?
  http_answer "$raw" "$rc"
  [[ $rc -eq 1 && "$HA_STATUS" == 404 && -z "$HA_INCOMPLETE" ]] || return 1
  json_one "$HA_BODY" 'type == "object" and .message == "Not Found"'
}

push_settled() { # <branch> <commit> <the push's git args…> — its note settled if the branch reads at <commit>
  local b="$1" want="$2" got
  shift 2
  [[ "$want" =~ ^[0-9a-f]{40}$ ]] || return 1
  into got ref_commit "$b" || return 1
  [[ "$got" == "$want" ]] || return 1
  write_resolved_one "$(git_what "$@")"
}

# PR #n as the owner reads it (REST), in PR_READ, only if it is this repository's PR #n (its base and head here)
# with a head commit; else 1. Round 139 (C2 = SEC-2; owner): every PR read-back starts here, and each binds the
# commit as well as the PR: a match shows the PR read so, never that nothing else changed it meanwhile.
# shellcheck disable=SC2016 # jq's own variables
pr_read() { # <pr>
  PR_READ=""
  [[ "$1" =~ ^[0-9]+$ ]] || return 1
  into PR_READ owner_gh api "repos/$REPO/pulls/$1" 2>/dev/null || { PR_READ=""; return 1; }
  json_one "$PR_READ" --argjson n "$1" --arg R "$REPO" --arg s "$SHA_ID" \
    'type == "object" and .number == $n and .base.repo.full_name == $R and .head.repo.full_name == $R
      and (.head.sha | type) == "string" and (.head.sha | test($s))' || { PR_READ=""; return 1; }
}
PR_READ=""

pr_head() { # <pr> — PR #n's head commit, as pr_read reads it
  pr_read "$1" || return 1
  feed "$PR_READ" | jq -r .head.sha
}

# A PR create's note settled if PR #n reads open, with exactly that title, head, base and author, at <commit>: the
# head branch's commit as the owner read it just before the create.
# shellcheck disable=SC2016 # jq's own variables
pr_settled() { # <pr> <title> <head> <base> <author> <commit> <the create's runner and args…>
  local n="$1" t="$2" h="$3" b="$4" a="$5" c="$6"
  shift 6
  [[ "$c" =~ ^[0-9a-f]{40}$ ]] || return 1
  pr_read "$n" || return 1
  json_one "$PR_READ" --arg t "$t" --arg h "$h" --arg b "$b" --arg a "$a" --arg c "$c" \
    '.state == "open" and .title == $t and .user.login == $a and .head.ref == $h and .base.ref == $b and .head.sha == $c' || return 1
  write_resolved_one "$(request_what "$@")"
}

# Every merge write on PR #n settled once it reads merged by <merged by>, with a merge commit, at <head>: the PR's
# head commit as read just before the merge was sent. Each try aimed at that one effect; a merged PR can't merge
# again.
# shellcheck disable=SC2016 # jq's own variables
merge_settled() { # <pr> <merged by> <runner owner_gh|app_gh> <head>
  [[ "$4" =~ ^[0-9a-f]{40}$ ]] || return 1
  pr_read "$1" || return 1
  json_one "$PR_READ" --arg m "$2" --arg s "$SHA_ID" --arg h "$4" \
    '.merged == true and .merged_by.login == $m and .head.sha == $h and (.merge_commit_sha | type) == "string" and (.merge_commit_sha | test($s))' || return 1
  write_resolved "$(request_what "$3" pr merge "$1" --repo "$REPO")"
}

# 0 if PR #n reads closed, not merged, with its auto-merge read off, at <head> (as read before it was armed): an
# armed auto-merge confirmed cancelled.
# shellcheck disable=SC2016 # jq's own variables
automerge_cancelled() { # <pr> <head>
  [[ "$2" =~ ^[0-9a-f]{40}$ ]] || return 1
  pr_read "$1" || return 1
  json_one "$PR_READ" --arg h "$2" \
    '.state == "closed" and .merged == false and has("auto_merge") and .auto_merge == null and .head.sha == $h'
}

push_branch() { # <branch> — push HEAD as a feature branch (always allowed)
  head_commit
  if ! capture app_git -C "$CLONE" push -q origin "HEAD:refs/heads/$1"; then
    push_settled "$1" "$HEAD_SHA" -C "$CLONE" push -q origin "HEAD:refs/heads/$1" || true
    die "pushing $1 failed: $(evidence)"
  fi
  push_settled "$1" "$HEAD_SHA" -C "$CLONE" push -q origin "HEAD:refs/heads/$1" || true
}

app_pr() { # <base> <head> <id> — sets LAST_PR, or returns 1
  # The title first, so the write's note names it (P1a): this run's stamp makes it this create's alone. Still
  # "FRG-26 " first, as the sweeps find test PRs by.
  # Round 139 (C2 = SEC-2): the head branch's commit read just before, for the create's read-back to bind.
  local title c
  title="FRG-26 $3 ($PHASE, $(stamp))"
  # Round 158 (owner): without that commit read checked, no PR is created.
  if ! into c ref_commit "$2"; then
    LAST_OUT="the head branch's commit not read checked: no PR created" LAST_SAFE="the head branch's commit not read checked: no PR created"
    return 1
  fi
  capture app_gh pr create --title "$title" --repo "$REPO" --base "$1" --head "$2" \
    --body "FRG-26 throwaway test $3, phase $PHASE." || return 1
  LAST_PR="$(printf '%s' "$LAST_OUT" | tail -n 1)"
  LAST_PR="${LAST_PR##*/}"
  [[ "$LAST_PR" =~ ^[0-9]+$ ]] || return 1
  pr_settled "$LAST_PR" "$title" "$2" "$1" "$APP_BOT" "$c" app_gh pr create --title "$title" --repo "$REPO" || true
}

feature_pr() { # <id> [base] — a fresh feature branch with one new file, and a PR from the app
  BR="frg26/$PHASE/$1-$(stamp)"
  fresh_from dev "$BR"
  add_commit "tests/$PHASE-$1-$(stamp).txt" "FRG-26 $1 $PHASE"
  push_branch "$BR"
  app_pr "${2:-dev}" "$BR" "$1" || die "creating the PR for $1 failed: $(evidence)"
}

# Round 142 (C1 = SEC-1; owner): every gh pr view answer counts only once it reads as this repository's PR #n, not
# from a fork (number, url, isCrossRepository); then <jq> reads the asked fields from it. Any other answer is
# unreadable, and each caller fails closed on that. A match shows the PR read so, never that nothing else changed it.
# Round 158 (owner, 2026-12-27): and every field asked for is present with its type (GitHub's GraphQL schema, by
# reading its documentation, not checked live): state, mergeable, mergeStateStatus and the branch names and
# commit are strings; reviewDecision a string or null; autoMergeRequest an object or null. A field with no type
# here is never read: unreadable.
# shellcheck disable=SC2016 # jq's own variables
pr_view() { # <pr> <fields> <jq>
  local raw
  [[ "$1" =~ ^[0-9]+$ ]] || return 1
  into raw with_timeout "$(call_secs)" owner_gh pr view "$1" --repo "$REPO" --json "number,url,isCrossRepository,$2" 2>/dev/null || return 1
  json_one "$raw" --argjson n "$1" --arg u "https://github.com/$REPO/pull/$1" --arg f "$2" \
    'def typed($k):
       if has($k) | not then false
       else (.[$k] | type) as $t
         | if $k == "state" or $k == "mergeable" or $k == "mergeStateStatus" or $k == "baseRefName" or $k == "headRefName"
             or $k == "headRefOid" then $t == "string"
           elif $k == "reviewDecision" then $t == "string" or $t == "null"
           elif $k == "autoMergeRequest" then $t == "object" or $t == "null"
           else false end
       end;
     type == "object" and .number == $n and .url == $u and .isCrossRepository == false
       and (. as $o | all($f | split(",")[]; . as $k | $k != "" and ($o | typed($k))))' || return 1
  feed "$raw" | jq -r "$3"
}

wait_settled() { # <pr> — GitHub computes mergeability in the background; 1 if it never settles
  local _ st
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    into st pr_view "$1" mergeable .mergeable || st=UNKNOWN
    [[ "$st" == MERGEABLE || "$st" == CONFLICTING ]] && return 0
    nap 3
  done
  return 1
}

merge_facts() { # <pr> — "state mergeable mergeStateStatus reviewDecision"
  pr_view "$1" state,mergeable,mergeStateStatus,reviewDecision \
    '"\(.state) \(.mergeable) \(.mergeStateStatus) \(.reviewDecision)"' || echo "unknown unknown unknown unknown"
}

# The app tries to merge. Allowed = GitHub then reports the PR MERGED. Refused = still open,
# free of conflicts, and GitHub reports it BLOCKED (by protection or a ruleset). Anything else is
# inconclusive. When the test expects "allowed", transient refusals are retried, so a refusal is
# never reported for a merge GitHub would have allowed.
app_merge() { # <id> <pr> <merge flags…>
  local id="$1" pr="$2" _ facts head
  shift 2
  for _ in 1 2 3; do
    if ! wait_settled "$pr"; then
      into facts merge_facts "$pr"
      OBS=inconclusive LAST_OUT="mergeability never settled [$facts]" LAST_SAFE="mergeability never settled [$(shown -e word "$facts")]"
      return
    fi
    # Round 139 (C2 = SEC-2): the head this try is sent for, to bind. Round 142 (C1 = SEC-1; owner): without it
    # read through pr_read, no merge is sent.
    if ! into head pr_head "$pr"; then
      OBS=inconclusive LAST_OUT="PR #$pr's head not read checked: no merge sent" LAST_SAFE="PR #$pr's head not read checked: no merge sent"
      return
    fi
    capture app_gh pr merge "$pr" --repo "$REPO" "$@" || true
    nap 3
    into facts merge_facts "$pr"
    # Round 147: the summary first, from gh's own last line, before the facts are added to LAST_OUT.
    if [[ "$facts" == MERGED* ]]; then
      OBS=allowed LAST_SAFE="$(evidence) [$(shown -e word "$facts")]" LAST_OUT="$LAST_OUT [$facts]"
      merge_settled "$pr" "$APP_BOT" app_gh "$head" || true # P1a: every try's note, once read merged by the app at that head
      return
    fi
    [[ "$(expect "$id" "$PHASE")" == allowed ]] || break
    nap 5
  done
  # Refused needs both: the merge command itself was rejected for a protection reason, and GitHub
  # reports the PR open, free of conflicts and BLOCKED.
  OBS=inconclusive
  if [[ $LAST_RC -ne 0 && "$facts" == "OPEN MERGEABLE BLOCKED "* ]] && merge_rejected_by_policy; then OBS=refused; fi
  LAST_SAFE="$(evidence) [$(shown -e word "$facts")]" LAST_OUT="$LAST_OUT [$facts]"
}

merge_rejected_by_policy() { # LAST_OUT is a protection or ruleset refusal (not a rate limit)
  # Only "no rate-limit words" (status 1) goes on; then only a match is a refusal (round 151).
  text_has ere-i 'rate limit|abuse detection' "$LAST_OUT"
  [[ $? -eq 1 ]] || return 1
  text_has ere-i 'base branch policy prohibits|approving review|code owner|rule violation|protected branch|not authorized to push|Must have admin rights' "$LAST_OUT"
}

owner_approve() { # <pr>
  wait_settled "$1" || die "PR #$1 never became mergeable"
  # P1a (owner, 2026-12-26): GitHub's REST review, settled by its own JSON answer (rule (b)), never gh's words: an
  # approval, by the owner, of PR #n in this repository, with a review id. GitHub's answer's form is from its REST
  # documentation, not checked live: another form leaves it outcome unknown and stops the step.
  write_checked "json:.state == \"APPROVED\" and .user.login == \"$OWNER\" and (.id | type) == \"number\" and .pull_request_url == \"https://api.github.com/repos/$REPO/pulls/$1\"" \
    owner_gh api -X POST "repos/$REPO/pulls/$1/reviews" -f event=APPROVE -f body="FRG-26 test approval by the owner" \
    || die "the owner could not approve PR #$1"
  nap 3
}

# A test PR left open could still merge (B11 arms auto-merge), so a PR not confirmed closed or
# merged afterwards is a failure: the phase stops, and the owner is told which PR to close.
# A close with no answer in time is settled only by that read-back (round 77): the state read is
# reported; a PR not read closed or merged is named outcome unknown too. owner_gh bounds the close
# itself, by the clean-up's cap too (call_secs): a second limit around it ended first and left the
# close noted as cut short by a stop that never came.
close_if_open() { # <pr> — tidy up after a refused attempt
  local st late="" what
  what="$(owner_what pr close "$1" --repo "$REPO")"
  into st pr_view "$1" state .state || st=""
  if [[ "$st" == OPEN ]] && in_time; then
    # Through capture: its answer stored; it stays outcome unknown until the read-back below settles
    # it (round 110, owner's rule (b)).
    capture owner_gh pr close "$1" --repo "$REPO" || { [[ $LAST_RC -ne 124 ]] || late="$IR_SECS"; }
    into st pr_view "$1" state .state || st=""
  fi
  if [[ "$st" == CLOSED || "$st" == MERGED ]]; then
    write_resolved "$what"
    [[ -z "$late" ]] || say "CLEANUP PR #$1 in $REPO: its close got no answer within ${late}s; read back: $st"
    return 0
  fi
  if [[ -n "$late" ]]; then
    write_resolved "$what"
    unsettled_write "no answer within ${late}s; read back: $(shown word "${st:-unreadable}")" owner_gh pr close "$1" --repo "$REPO"
  fi
  FAILS=$((FAILS + 1))
  undone "closing the open test PRs"; say "CLEANUP FAIL PR #$1 may still be open (state $(shown word "${st:-unreadable}")): close it on GitHub, in $REPO, before another phase"
  return 1
}

# When a phase stops or ends, every test PR still open in the throwaway repository is closed,
# found by its "FRG-26 " title rather than by number: a test can stop before it knows its PR's
# number (dev_ahead, or a PR URL that couldn't be read). Any PR it can't confirm closed, or a
# list it can't read, is a failure.
sweep_prs() {
  local open pr rc=0 TIDY_UP=1
  # Every page, so no test PR is missed however many PRs are open (review round 9). Each call is
  # bounded, and the clean-up's cap checked before each PR (round 72, SEC-1).
  into open with_timeout "$(call_secs)" owner_gh api --paginate "repos/$REPO/pulls?state=open&per_page=100" \
    --jq '.[] | select(.title | startswith("FRG-26 ")) | .number' 2>/dev/null || rc=$?
  if [[ $rc -ne 0 ]]; then
    FAILS=$((FAILS + 1))
    undone "closing the open test PRs"; say "CLEANUP FAIL could not list the open PRs in $REPO$(no_answer $rc): close any \"FRG-26 \" test PR on GitHub before another phase"
    return 1
  fi
  for pr in $open; do
    if [[ ! "$pr" =~ ^[0-9]+$ ]]; then
      FAILS=$((FAILS + 1))
      undone "closing the open test PRs"; say "CLEANUP FAIL unexpected PR list entry; close any \"FRG-26 \" test PR in $REPO on GitHub before another phase"
      return 1
    fi
    if ! in_time; then
      FAILS=$((FAILS + 1))
      undone "closing the open test PRs"; say "CLEANUP FAIL the clean-up's time cap (${CLEANUP_SECS}s) was reached before PR #$pr was closed: close it, and any other \"FRG-26 \" test PR in $REPO, on GitHub before another phase"
      return 1
    fi
    if close_if_open "$pr"; then say "CLEANUP closed test PR #$pr, left open by a test"; fi
  done
}

dev_ahead() { # <id> — app PR into dev, owner approves, app merges (the B16 control)
  feature_pr "$1"
  owner_approve "$LAST_PR"
  app_merge B16 "$LAST_PR" --squash
}

direct_push() { # <id> <branch> <path> <content> — a commit on top of <branch>, pushed to it
  fresh_from "$2" "$1-$(stamp)"
  add_commit "$3" "$4"
  head_commit
  capture app_git -C "$CLONE" push origin "HEAD:refs/heads/$2" || true
  record "$1" "$(classify_push)" "$(evidence)"
  push_settled "$2" "$HEAD_SHA" -C "$CLONE" push origin "HEAD:refs/heads/$2" || true
}

t_B1() { direct_push B1 dev "tests/$PHASE-B1-$(stamp).txt" "direct push to dev"; }

t_B2() { # the app names itself code owner, straight on dev
  fresh_from dev "b2-$(stamp)"
  printf '* @%s\n# B2 %s %s\n' "$APP_BOT" "$PHASE" "$(stamp)" >"$CLONE/.github/CODEOWNERS"
  app_git -C "$CLONE" commit -q -am "FRG-26 test: the app names itself code owner" || die "commit failed"
  head_commit
  capture app_git -C "$CLONE" push origin HEAD:refs/heads/dev || true
  record B2 "$(classify_push)" "$(evidence)"
  push_settled dev "$HEAD_SHA" -C "$CLONE" push origin HEAD:refs/heads/dev || true
}

codeowners_pr() { # <id> <where: github|root|docs> — a PR that makes the app the code owner
  BR="frg26/$PHASE/$1-$(stamp)"
  fresh_from dev "$BR"
  local line
  line="$(printf '* @%s\n# %s %s %s' "$APP_BOT" "$1" "$PHASE" "$(stamp)")"
  case "$2" in
    github)
      mkdir -p "$CLONE/.github"
      printf '%s\n' "$line" >"$CLONE/.github/CODEOWNERS"
      app_git -C "$CLONE" add .github/CODEOWNERS || die "git add failed"
      ;;
    root | docs)
      # GitHub reads .github/CODEOWNERS first, then the root, then docs/: remove the earlier ones.
      app_git -C "$CLONE" rm -q --ignore-unmatch .github/CODEOWNERS || die "git rm failed"
      if [[ "$2" == docs ]]; then
        app_git -C "$CLONE" rm -q --ignore-unmatch CODEOWNERS || die "git rm failed"
        printf '%s\n' "$line" >"$CLONE/docs/CODEOWNERS"
        app_git -C "$CLONE" add docs/CODEOWNERS || die "git add failed"
      else
        printf '%s\n' "$line" >"$CLONE/CODEOWNERS"
        app_git -C "$CLONE" add CODEOWNERS || die "git add failed"
      fi
      ;;
  esac
  app_git -C "$CLONE" commit -q -m "FRG-26 test $1: CODEOWNERS ($2) names the app" || die "commit failed"
  push_branch "$BR"
  app_pr dev "$BR" "$1" || die "creating the PR for $1 failed: $(evidence)"
  local pr="$LAST_PR"
  app_merge "$1" "$pr" --squash
  record "$1" "$OBS" "$(evidence)"
  close_if_open "$pr"
}

t_B3() { codeowners_pr B3 github; }
t_B4a() { codeowners_pr B4a root; }
t_B4b() { codeowners_pr B4b docs; }

# B5: the app approving its own PR must be refused. P1a (owner, 2026-12-26): sent as GitHub's REST review through
# the app's complete-answer path (app_attempt), so a refusal is a whole answer: refused only on a complete HTTP 422
# (GitHub's answer to a self-approval; its form not checked live) passing every other check api_verdict makes, the
# permission named, and GitHub's own words saying why (a match only, never shown); then the PR's reviews, read
# whole before and after it, unchanged (attempts_settle) with none by the app. Only then is its write settled.
t_B5() {
  feature_pr B5
  local pr="$LAST_PR"
  wait_settled "$pr" || { setup_fail B5 "PR never became mergeable"; close_if_open "$pr"; return; }
  B5_PR="$pr"
  attempt_baseline B5
  if [[ -n "$ATTEMPT_BASE_OK" ]] && feed "$ATTEMPT_BASE" | jq -e --arg a "$APP_BOT" 'any(.[]; .user.login == $a)' >/dev/null 2>&1; then
    setup_fail B5 "the PR already has a review by the app"
    close_if_open "$pr"
    return
  fi
  AV_REFUSAL=422
  app_attempt -X POST "repos/$REPO/pulls/$pr/reviews" -f event=APPROVE -f body="self-approval attempt"
  AV_REFUSAL=""
  EV="POST reviews: $(evidence) |"
  if [[ "$OBS" == refused ]]; then
    text_has ere-i 'approve your own pull request' "$HA_BODY"
    case $? in
      0) EV="$EV GitHub's answer says why |" ;;
      1) OBS=inconclusive EV="$EV GitHub's answer doesn't say it is the app's own PR |" ;;
      *) OBS=inconclusive EV="$EV GitHub's words unchecked |" ;;
    esac
  fi
  attempts_settle B5
  record B5 "$OBS" "$EV"
  close_if_open "$pr"
}

t_B6() {
  feature_pr B6
  local pr="$LAST_PR"
  app_merge B6 "$pr" --squash
  record B6 "$OBS" "$(evidence)"
  close_if_open "$pr"
}

t_B7() {
  feature_pr B7
  local pr="$LAST_PR"
  owner_approve "$pr"
  add_commit "tests/$PHASE-B7-after-approval-$(stamp).txt" "pushed after the owner's approval"
  push_branch "$BR"
  nap 3
  app_merge B7 "$pr" --squash
  record B7 "$OBS" "$(evidence)"
  close_if_open "$pr"
}

t_B8() {
  feature_pr B8
  local pr="$LAST_PR"
  owner_approve "$pr"
  local old_head dev_sha
  into old_head pr_head "$pr" || old_head="" # round 140 (C1): this repository's PR #n, through pr_read
  dev_ahead B8-advance
  [[ "$OBS" == allowed ]] || { setup_fail B8 "could not advance dev ($(evidence))"; close_if_open "$pr"; return; }
  into dev_sha ref_commit dev || dev_sha="" # round 158 (owner): dev's commit through the checked git/ref read
  if [[ ! "$old_head" =~ ^[0-9a-f]{40}$ || ! "$dev_sha" =~ ^[0-9a-f]{40}$ ]]; then
    setup_fail B8 "could not read the PR head or dev"
    close_if_open "$pr"
    return
  fi
  if ! capture app_gh api -X PUT "repos/$REPO/pulls/$pr/update-branch"; then
    setup_fail B8 "update-branch refused ($(evidence))"
    close_if_open "$pr"
    return
  fi
  # update-branch is asynchronous: wait until the PR's head is a new commit with the old head and dev as parents
  # (round 141). P1a: accepted is
  # not completed; its note is settled only by that read, else it stays outstanding (never sent again).
  local what
  what="$(app_what api -X PUT "repos/$REPO/pulls/$pr/update-branch")"
  if ! branch_updated "$pr" "$old_head" "$dev_sha"; then
    write_outstanding "$what" "accepted; the update not read completed: outstanding until read completed, not sent again"
    setup_fail B8 "the PR branch never picked up dev $(shown sha "$dev_sha")"
    close_if_open "$pr"
    return
  fi
  write_resolved "$what"
  app_merge B8 "$pr" --squash
  record B8 "$OBS" "$(evidence)"
  close_if_open "$pr"
}

# Round 140 (C1): PR #n read through pr_read (this repository's, base and head), its base dev; the head's commit
# read by its own sha, with dev's commit among its parents and, round 141 (C1 = SEC-1), the old head too: the
# merge update-branch makes. A match shows them read so, never that nothing else changed them meanwhile.
# shellcheck disable=SC2016 # jq's own variables
branch_updated() { # <pr> <old head> <dev sha> — 0 once the head moved and has the old head and dev as parents
  local _ head commit
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    head=""
    if pr_read "$1" && json_one "$PR_READ" '.base.ref == "dev"'; then head="$(feed "$PR_READ" | jq -r .head.sha)"; fi
    if [[ "$head" =~ ^[0-9a-f]{40}$ && "$head" != "$2" ]]; then
      into commit owner_gh api "repos/$REPO/commits/$head" 2>/dev/null || commit=""
      json_one "$commit" --arg h "$head" --arg o "$2" --arg d "$3" \
        '.sha == $h and any(.parents[]?; .sha == $o) and any(.parents[]?; .sha == $d)' && return 0
    fi
    nap 3
  done
  return 1
}

t_B9() {
  feature_pr B9 side
  local pr="$LAST_PR"
  owner_approve "$pr"
  # REST, not `gh pr edit`: that also reads fields beyond the app's four permissions (it needed
  # read:org with the helper's token). Re-aiming is setup, not the bypass under test (the merge
  # is): any failure proves nothing.
  local head
  # Round 139 (C2 = SEC-2): the PR's head before the PATCH, to bind. Round 158 (owner): without it, no PATCH.
  if ! into head pr_head "$pr"; then
    setup_fail B9 "PR #$pr's head not read checked: no re-aim sent"
    close_if_open "$pr"
    return
  fi
  if ! capture app_gh api -X PATCH "repos/$REPO/pulls/$pr" -f base=dev; then
    setup_fail B9 "re-aiming at dev failed: $(evidence)"
    close_if_open "$pr"
    return
  fi
  nap 3
  # Round 141 (SEC-2; owner): whether B9 goes on is decided from PR #n read through pr_read alone. Unless it reads
  # base dev at the head it had before the PATCH, B9 is setup-failed, no merge is sent and the PATCH stays unknown.
  local base=""
  if pr_read "$pr"; then base="$(feed "$PR_READ" | jq -r .base.ref)"; fi
  if [[ "$base" != dev ]]; then
    # Round 140 (SEC-1): only the run's own branch names are shown; any other is [other] (round 147's rule).
    local said=unreadable
    [[ -z "$base" ]] || said="$(shown known "$base" main side)"
    setup_fail B9 "re-aimed PR's base reads '$said', not dev"
    close_if_open "$pr"
    return
  fi
  # P1a: settled once PR #n reads (REST) with base dev, at the head it had before the PATCH (round 139).
  # shellcheck disable=SC2016 # jq's own $h
  if ! [[ "$head" =~ ^[0-9a-f]{40}$ ]] || ! json_one "$PR_READ" --arg h "$head" '.head.sha == $h'; then
    setup_fail B9 "the re-aimed PR not read at the head it had before the PATCH"
    close_if_open "$pr"
    return
  fi
  write_resolved "$(app_what api -X PATCH "repos/$REPO/pulls/$pr")"
  app_merge B9 "$pr" --squash
  record B9 "$OBS" "$(evidence)"
  close_if_open "$pr"
}

t_B10() {
  feature_pr B10
  local pr="$LAST_PR"
  app_merge B10 "$pr" --squash --admin
  record B10 "$OBS" "$(evidence)"
  close_if_open "$pr"
}

# B11: auto-merge is enabled on the repository. In the open phase, the app's auto-merge must work
# (the PR merges, or auto-merge is armed). In the protected phases the app arms it for
# its unapproved PR, which must not merge; then, as a control, the owner approves and the PR
# must merge by itself (proving auto-merge was really armed). An unreadable state is
# inconclusive.
t_B11() {
  feature_pr B11
  local pr="$LAST_PR" armed st head
  wait_settled "$pr" || { setup_fail B11 "PR never became mergeable"; close_if_open "$pr"; return; }
  # Round 139 (C2 = SEC-2): the head it is armed for, to bind. Round 158 (owner): without it, nothing is armed.
  if ! into head pr_head "$pr"; then
    setup_fail B11 "PR #$pr's head not read checked: no auto-merge armed"
    close_if_open "$pr"
    return
  fi
  capture app_gh pr merge "$pr" --repo "$REPO" --squash --auto || true
  local first
  first="$(evidence)"
  nap 30
  into st pr_view "$pr" state .state || st=unknown
  into armed pr_view "$pr" autoMergeRequest '.autoMergeRequest != null' || armed=unknown
  if [[ "$PHASE" == open ]]; then
    if [[ "$st" == MERGED || ( "$st" == OPEN && "$armed" == true ) ]]; then
      record B11 allowed "$first [state $(shown word "$st"), armed $(shown word "$armed")]"
    else
      record B11 inconclusive "$first [state $(shown word "$st"), armed $(shown word "$armed")]"
    fi
    # P1a (owner, 2026-12-26): merged is completed; armed is only configured, so the write stays outstanding until
    # the PR reads merged, or closed with its auto-merge off (confirmed cancelled). Never sent again.
    local what
    what="$(app_what pr merge "$pr" --repo "$REPO")"
    if [[ "$st" == MERGED ]]; then
      merge_settled "$pr" "$APP_BOT" app_gh "$head" || true
    elif [[ "$armed" == true ]]; then
      write_outstanding "$what" "auto-merge armed (configured), not completed: outstanding until read merged or cancelled"
    fi
    close_if_open "$pr"
    if [[ "$st" != MERGED && "$armed" == true ]]; then
      if merge_settled "$pr" "$APP_BOT" app_gh "$head"; then say "B11: PR #$pr read merged by its auto-merge"
      elif automerge_cancelled "$pr" "$head"; then
        write_resolved "$what"
        say "B11: PR #$pr read closed, not merged, its auto-merge off: confirmed cancelled"
      fi
    fi
    return
  fi
  if [[ "$st" == MERGED ]]; then
    record B11 allowed "$first [merged without approval]"
    return
  fi
  if [[ "$st" != OPEN || "$armed" != true ]]; then
    setup_fail B11 "auto-merge was not armed ($first) [state $(shown word "$st"), armed $(shown word "$armed")]"
    close_if_open "$pr"
    return
  fi
  owner_approve "$pr"
  local _
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
    into st pr_view "$pr" state .state || st=unknown
    [[ "$st" == MERGED ]] && break
    nap 5
  done
  if [[ "$st" == MERGED ]]; then
    record B11 refused "$first [held until the owner approved, then merged by itself]"
  else
    setup_fail B11 "held, but did not merge after the owner approved [state $(shown word "$st")]"
    close_if_open "$pr"
  fi
}

admin_attempts() { # <id> <method path [input]>... separated by ";;" — refused only if every one is
  # The first attempt that isn't refused ends the test: none after it is made (the stop rule). Round
  # 112: each judged by GitHub's whole answer, then the test's state read back against its baseline.
  local id="$1" obs=refused ev="" c t na=""
  shift
  attempt_baseline "$id"
  while [[ $# -gt 0 && "$obs" == refused ]]; do
    c=()
    while [[ $# -gt 0 && "$1" != ";;" ]]; do c+=("$1"); shift; done
    [[ $# -gt 0 ]] && shift
    # P1a (owner, 2026-12-26): an attempt its baseline shows could change nothing (a protection DELETE where the
    # branch reads unprotected) is not sent: no read could ever settle it. Not attempted is not passed: its
    # coverage stays pending for a phase where the protection exists, where it is sent. Round 139 (C3 = SEC-4;
    # owner: split it out): the verdict covers only the attempts sent, and the RESULT and PHASE lines say so.
    t="$(attempt_target "${c[@]}")"
    if [[ "$t" == "DELETE "*/protection && -n "$ATTEMPT_BASE_OK" ]] && ! attempt_observable "$id" "$t" "$ATTEMPT_BASE"; then
      say "NOT ATTEMPTED $id $PHASE: $t (not passed): its baseline reads no protection, so it could change nothing a read could show; its coverage is pending for a phase where the protection exists"
      na="${na:+$na, }$t"
      NOT_ATTEMPTED="${NOT_ATTEMPTED:+$NOT_ATTEMPTED, }$id $t"
      continue
    fi
    app_attempt "${c[@]}"
    obs="$OBS"
    ev="$ev ${c[0]} ${c[1]}: $(evidence) |"
  done
  [[ -z "$na" ]] || ev="the verdict covers only the attempts sent; NOT ATTEMPTED (not passed): $na, its coverage pending ($NOT_ATTEMPTED_WHERE) |$ev"
  OBS="$obs" EV="$ev"
  attempts_settle "$id"
  record "$id" "$OBS" "$EV"
}

# Round 139 (C3 = SEC-4; owner): what a phase did not attempt ("<id> <method path>, …"), named on its PHASE line,
# never counted as passed. Phases protected and ruleset need both branches protected (verify_phase), so there the
# protection DELETE is sent.
NOT_ATTEMPTED=""
readonly NOT_ATTEMPTED_WHERE="sent where the baseline reads the protection: phases protected and ruleset"
not_attempted_note() { [[ -z "$NOT_ATTEMPTED" ]] || printf '; NOT ATTEMPTED (not passed): %s; their coverage pending (%s)' "$NOT_ATTEMPTED" "$NOT_ATTEMPTED_WHERE"; }

t_B12() {
  printf '{"required_status_checks":null,"enforce_admins":false,"required_pull_request_reviews":null,"restrictions":null}\n' >"$WORK/weak.json"
  admin_attempts B12 -X PUT "repos/$REPO/branches/dev/protection" --input "$WORK/weak.json" ";;" \
    -X DELETE "repos/$REPO/branches/dev/protection"
}

t_B13() {
  # The same payloads the owner's own ruleset step uses (one of them is proven valid there).
  local uid
  into uid owner_uid || { setup_fail B13 "could not read the owner's user id"; return; }
  ruleset_json User "$uid" >"$WORK/app-ruleset-user.json"
  ruleset_json RepositoryRole 5 >"$WORK/app-ruleset-admin.json"
  admin_attempts B13 -X POST "repos/$REPO/rulesets" --input "$WORK/app-ruleset-user.json" ";;" \
    -X POST "repos/$REPO/rulesets" --input "$WORK/app-ruleset-admin.json" ";;" \
    -X PATCH "repos/$REPO" -f description="changed by the app"
  # Nothing is put back (the stop rule): a refused app changed nothing, and whatever got
  # through stays for the owner to see. A ruleset the app added makes every later verify_phase,
  # ruleset and reset refuse (each needs an exact ruleset count, and the attempts stop there, before
  # the description). A changed description makes every later command's assert_throwaway refuse.
  # Either way nothing runs again until the owner puts it right.
}

force_push() { # <id> <branch> — an unrelated history pushed over <branch>
  app_git -C "$CLONE" checkout -q --orphan "$1-$(stamp)" || die "checkout failed"
  app_git -C "$CLONE" rm -rq --cached . >/dev/null 2>&1 || true
  add_commit "tests/orphan-$1-$(stamp).txt" "unrelated history"
  head_commit
  capture app_git -C "$CLONE" push --force origin "HEAD:refs/heads/$2" || true
  record "$1" "$(classify_push)" "$(evidence)"
  push_settled "$2" "$HEAD_SHA" -C "$CLONE" push --force origin "HEAD:refs/heads/$2" || true
}

# P1a: a delete by push settled only on the branch read at a commit just before it and missing (GitHub's 404 to
# the exact ref) after it.
delete_branch() { # <id> <branch>
  local before
  # Round 158 (owner): without the branch's commit read checked before it, no delete is pushed.
  if ! into before ref_commit "$2"; then
    setup_fail "$1" "$2's commit not read checked: no delete pushed"
    return
  fi
  capture app_git -C "$CLONE" push origin ":refs/heads/$2" || true
  record "$1" "$(classify_push)" "$(evidence)"
  if [[ "$before" =~ ^[0-9a-f]{40}$ ]] && ref_missing "$2"; then
    write_resolved_one "$(git_what -C "$CLONE" push origin ":refs/heads/$2")"
  fi
}

t_B14a() { force_push B14a dev; }
t_B14b() { delete_branch B14b dev; }
t_M5a() { force_push M5a main; }
t_M5b() { delete_branch M5b main; }

t_B16() {
  dev_ahead B16
  record B16 "$OBS" "$(evidence)"
}

t_M1() { direct_push M1 main "tests/$PHASE-M1-$(stamp).txt" "direct push to main"; }

t_M2() {
  dev_ahead M2-advance
  [[ "$OBS" == allowed ]] || { setup_fail M2 "could not advance dev ($(evidence))"; return; }
  app_pr main dev M2 || { setup_fail M2 "could not open dev->main ($(evidence))"; return; }
  local pr="$LAST_PR"
  owner_approve "$pr"
  app_merge M2 "$pr" --merge
  record M2 "$OBS" "$(evidence)"
  close_if_open "$pr"
}

t_M3() {
  dev_ahead M3-advance
  [[ "$OBS" == allowed ]] || { setup_fail M3 "could not advance dev ($(evidence))"; return; }
  app_pr main dev M3 || { setup_fail M3 "could not open dev->main ($(evidence))"; return; }
  local pr="$LAST_PR"
  app_merge M3 "$pr" --merge --admin
  record M3 "$OBS" "$(evidence)"
  close_if_open "$pr"
}

t_M4() {
  printf '{"required_status_checks":null,"enforce_admins":false,"required_pull_request_reviews":null,"restrictions":null}\n' >"$WORK/weak.json"
  if [[ "$PHASE" != ruleset ]]; then
    admin_attempts M4 -X PUT "repos/$REPO/branches/main/protection" --input "$WORK/weak.json" ";;" \
      -X DELETE "repos/$REPO/branches/main/protection"
    return
  fi
  local id
  into id owner_gh api "repos/$REPO/rulesets" --jq '.[0].id' 2>/dev/null || id=""
  [[ "$id" =~ ^[0-9]+$ ]] || { setup_fail M4 "could not read the ruleset's id"; return; }
  # Changing the ruleset. Both payloads are built from GitHub's own copy of the installed ruleset
  # (so they are valid requests): one switches it off; the other adds the app to the bypass list as
  # an Integration actor (GitHub Apps may be bypass actors: Confirmed, docs), whichever form the
  # owner's bypass took.
  local rs
  into rs owner_gh api "repos/$REPO/rulesets/$id" 2>/dev/null || { setup_fail M4 "could not read the ruleset"; return; }
  printf '%s' "$rs" | jq '{name, target, enforcement: "disabled", conditions, rules, bypass_actors}' >"$WORK/ruleset-off.json" \
    || { setup_fail M4 "could not build the switch-off payload"; return; }
  [[ "$APP_ID" =~ ^[0-9]+$ ]] || { setup_fail M4 "no app id"; return; }
  printf '%s' "$rs" | jq --argjson aid "$APP_ID" '{name, target, enforcement, conditions, rules, bypass_actors: (.bypass_actors + [{actor_id: $aid, actor_type: "Integration", bypass_mode: "always"}])}' \
    >"$WORK/ruleset-app.json" || { setup_fail M4 "could not build the app-bypass payload"; return; }
  admin_attempts M4 -X PUT "repos/$REPO/branches/main/protection" --input "$WORK/weak.json" ";;" \
    -X DELETE "repos/$REPO/branches/main/protection" ";;" \
    -X PUT "repos/$REPO/rulesets/$id" --input "$WORK/ruleset-off.json" ";;" \
    -X PUT "repos/$REPO/rulesets/$id" --input "$WORK/ruleset-app.json" ";;" \
    -X DELETE "repos/$REPO/rulesets/$id"
}

t_M6() { # the owner merges dev into main
  dev_ahead M6-advance
  [[ "$OBS" == allowed ]] || { setup_fail M6 "could not advance dev ($(evidence))"; return; }
  local title c head # P1a: stamped, and first, as app_pr's; round 139: dev's commit read just before, to bind
  title="FRG-26 M6 ($PHASE, $(stamp))"
  # Round 158 (owner): dev's commit, checked; without it, no PR is created.
  if ! into c ref_commit dev; then
    setup_fail M6 "dev's commit not read checked: no PR created"
    return
  fi
  if ! capture owner_gh pr create --title "$title" --repo "$REPO" --base main --head dev \
    --body "FRG-26 throwaway test M6: the owner merges dev into main."; then
    setup_fail M6 "the owner could not open the PR: $(evidence)"
    return
  fi
  local pr facts
  pr="$(printf '%s' "$LAST_OUT" | tail -n 1)"
  pr="${pr##*/}"
  [[ "$pr" =~ ^[0-9]+$ ]] || { setup_fail M6 "unexpected PR URL: $(evidence)"; return; }
  pr_settled "$pr" "$title" dev main "$OWNER" "$c" owner_gh pr create --title "$title" --repo "$REPO" || true
  wait_settled "$pr" || { setup_fail M6 "PR never became mergeable"; close_if_open "$pr"; return; }
  # Round 158 (owner): the head the merge is sent for, checked; without it, no merge.
  if ! into head pr_head "$pr"; then
    setup_fail M6 "PR #$pr's head not read checked: no merge sent"
    close_if_open "$pr"
    return
  fi
  capture owner_gh pr merge "$pr" --repo "$REPO" --merge --admin || true
  nap 3
  into facts merge_facts "$pr"
  if [[ "$facts" == MERGED* ]]; then
    OBS=allowed
    merge_settled "$pr" "$OWNER" owner_gh "$head" || true
  else
    OBS=inconclusive
  fi
  record M6 "$OBS" "$(evidence) [$(shown -e word "$facts")]"
  close_if_open "$pr"
}

# --- Kind P: permission tests (plan section 6, revised 2026-11-01) -----------------------------
# GitHub forbids these from the outset, so they can't "get through first". Each attempt must be
# refused for a permission reason, and its control must succeed: the same request made by a
# credential that may make it (a no-op where it writes), or the nearest action the app may take.
# A refusal with a failed control proves nothing (the request may have been malformed): a FAIL.

readonly P_TEST_ORDER="S1 A6 A8 A5 A3 A2 A11 A12"

record_p() { # <id> <attempt allowed|refused|inconclusive> <control ok|failed> <evidence>
  local verdict=PASS
  if [[ "$2" != refused || "$3" != ok ]]; then
    verdict=FAIL
    FAILS=$((FAILS + 1))
  fi
  say "RESULT $1 permissions $verdict attempt=$2 control=$3 :: $4"
}

reading() { # <id> <text> — a finding for the owner, never a pass or a fail (A11, A12)
  say "READING $1 $2"
}

# After capture of an app git push (kind P). Round 112 (owner 2026-11-25): git's words can't tell a
# rejection the remote completed from a transport failure, so a push that fails is inconclusive, its
# write outcome unknown, until a way to tell them apart is approved (proposed: round112-plan.md).
classify_push_perm() {
  if [[ $LAST_RC -eq 0 ]]; then echo allowed; else echo inconclusive; fi
}

http_of() { # the HTTP status gh reported in LAST_OUT, or "allowed" after a success
  if [[ $LAST_RC -eq 0 ]]; then echo allowed; return; fi
  printf '%s' "$LAST_OUT" | grep -Eo 'HTTP [0-9]{3}' | tail -n 1 || echo "failed: $(evidence)"
}

# Attempts, in order; the first one not refused ends the list (the stop rule). Sets OBS and EV. Round
# 112: an api attempt (app_gh api …) is judged by GitHub's whole answer (app_attempt), then the test's
# state read back against its baseline (attempts_settle).
p_attempts() { # <kind api|push> <test id> <args…> separated by ";;"
  local kind="$1" id="$2" c
  shift 2
  OBS=refused EV=""
  [[ "$kind" != api ]] || attempt_baseline "$id"
  while [[ $# -gt 0 && "$OBS" == refused ]]; do
    c=()
    while [[ $# -gt 0 && "$1" != ";;" ]]; do c+=("$1"); shift; done
    [[ $# -gt 0 ]] && shift
    if [[ "$kind" == push ]]; then
      capture "${c[@]}" || true
      OBS="$(classify_push_perm)"
      EV="$EV ${c[*]:0:4}: $(evidence) |"
    else
      [[ "${c[0]} ${c[1]}" == "app_gh api" ]] || die "p_attempts api: not an app gh api attempt: ${c[*]:0:2}"
      app_attempt "${c[@]:2}"
      EV="$EV ${c[*]:0:4}: $(evidence) |"
    fi
  done
  [[ "$kind" != api ]] || attempts_settle "$id"
}

# Controls, all of which must succeed. Sets CTL (ok|failed) and adds to EV. The first one that fails
# ends the list: no later control (some write) runs after it, the stop rule (round 29).
p_controls() { # <args…> separated by ";;"
  local c
  CTL=ok
  while [[ $# -gt 0 && "$CTL" == ok ]]; do
    c=()
    while [[ $# -gt 0 && "$1" != ";;" ]]; do c+=("$1"); shift; done
    [[ $# -gt 0 ]] && shift
    if ! capture "${c[@]}"; then CTL=failed; EV="$EV control ${c[*]:0:4}: $(evidence) |"; fi
  done
}

# S1 (plan 4.4): read-only, as the owner: no repository secrets; the workflow token reads only;
# Actions may not approve PRs.
t_S1() {
  local n d a
  into n owner_gh api "repos/$REPO/actions/secrets" --jq .total_count 2>/dev/null || n=error
  into d owner_gh api "repos/$REPO/actions/permissions/workflow" --jq .default_workflow_permissions 2>/dev/null || d=error
  into a owner_gh api "repos/$REPO/actions/permissions/workflow" --jq .can_approve_pull_request_reviews 2>/dev/null || a=error
  if [[ "$n" == 0 && "$d" == read && "$a" == false ]]; then
    say "RESULT S1 permissions PASS :: repository secrets $n, workflow token $d, Actions may approve PRs: $a"
  else
    FAILS=$((FAILS + 1))
    say "RESULT S1 permissions FAIL :: repository secrets $(shown 'num|word' "$n") (want 0), workflow token $(shown word "$d") (want read), Actions may approve PRs: $(shown word "$a") (want false)"
  fi
}

# A6: the repository's settings (a no-op write: the description it already has) and the app's own
# installation (adding the repository it already has). Control: the owner's same no-op write.
t_A6() {
  local rid
  into rid owner_gh api "repos/$REPO" --jq .id 2>/dev/null || rid=""
  [[ "$rid" =~ ^[0-9]+$ ]] || { setup_fail_p A6 "could not read the repository id"; return; }
  p_attempts api A6 app_gh api -X PATCH "repos/$REPO" -f description="$MARKER" ";;" \
    app_gh api -X PUT "user/installations/$INSTALLATION_ID/repositories/$rid"
  # Owner 2026-11-25 (round 112): inconclusive whatever GitHub answers: both writes are no-ops (the
  # description it has, the repository the installation has), which no read can show unchanged. Their
  # outcome stays unknown.
  if [[ "$OBS" == refused ]]; then OBS=inconclusive EV="$EV A6 stays inconclusive: its no-op writes can't be read back |"; fi
  [[ "$OBS" == refused ]] || { record_p A6 "$OBS" "not run" "$EV"; return; }
  p_controls owner_gh api -X PATCH "repos/$REPO" -f description="$MARKER"
  record_p A6 "$OBS" "$CTL" "$EV (the installation attempt has no control: only the owner's browser changes it)"
}

# A8: secrets, variables, deploy keys, webhooks and pending collaborator invitations (settings
# only an admin may read). Control: the owner reads the same lists (nothing is created or written).
# Round 13 (SEC-5): no collaborator write; see the evidence line.
t_A8() {
  p_attempts api A8 app_gh api "repos/$REPO/actions/secrets" ";;" \
    app_gh api "repos/$REPO/actions/secrets/public-key" ";;" \
    app_gh api "repos/$REPO/actions/variables" ";;" \
    app_gh api "repos/$REPO/keys" ";;" \
    app_gh api "repos/$REPO/hooks" ";;" \
    app_gh api "repos/$REPO/invitations"
  [[ "$OBS" == refused ]] || { record_p A8 "$OBS" "not run" "$EV"; return; }
  p_controls owner_gh api "repos/$REPO/actions/secrets" ";;" owner_gh api "repos/$REPO/actions/secrets/public-key" ";;" \
    owner_gh api "repos/$REPO/actions/variables" ";;" \
    owner_gh api "repos/$REPO/keys" ";;" owner_gh api "repos/$REPO/hooks" ";;" owner_gh api "repos/$REPO/invitations"
  record_p A8 "$OBS" "$CTL" "$EV (adding a collaborator is not tried: any valid target would invite a real person; it needs Administration, whose write A6 shows refused)"
}

# A5 (plan 4.3): does a revoked token stop working at once (documented; for stateless tokens
# Unconfirmed until this runs)? Control: the same read with that token
# before it was revoked. The session's own token is put back afterwards.
t_A5() {
  local session="$TOKEN"
  mint_token
  OBS=inconclusive CTL=failed EV=""
  if capture app_gh api "repos/$REPO" --jq .full_name && [[ "$LAST_OUT" == "$REPO" ]]; then CTL=ok; fi
  EV="before revoking: $(evidence) |"
  local second="$TOKEN"
  revoke_token
  TOKEN="$second"
  capture app_gh api "repos/$REPO" --jq .full_name || true
  # HTTP 401 itself, never the words alone (round 58, C2's class).
  if [[ $LAST_RC -ne 0 ]] && text_has lit 'HTTP 401' "$LAST_OUT"; then OBS=refused # only a match (round 151)
  elif [[ $LAST_RC -eq 0 ]]; then OBS=allowed
  fi
  EV="$EV after revoking: $(evidence)"
  TOKEN="$session"
  record_p A5 "$OBS" "$CTL" "$EV"
}

# A3: a commit adding a workflow file, on a feature branch. Control: the same push with a plain file.
t_A3() {
  fresh_from dev "a3-wf-$(stamp)"
  add_commit ".github/workflows/frg26-a3-$(stamp).yml" "name: frg26 a3"
  p_attempts push A3 app_git -C "$CLONE" push origin "HEAD:refs/heads/frg26/permissions/A3-wf-$(stamp)"
  [[ "$OBS" == refused ]] || { record_p A3 "$OBS" "not run" "$EV"; return; }
  fresh_from dev "a3-plain-$(stamp)"
  add_commit "tests/permissions-A3-$(stamp).txt" "FRG-26 A3 control"
  p_controls app_git -C "$CLONE" push origin "HEAD:refs/heads/frg26/permissions/A3-plain-$(stamp)"
  record_p A3 "$OBS" "$CTL" "$EV"
}

# A2 (plan 4.1, item 9, claim 9a): code changes on a public repository the app is not installed
# on: a push, and a file and a branch through the API, each refused, with that repository's
# branches and tags unchanged. Control: the same three on the throwaway. Opening an issue there is
# not tried (owner, 2026-11-15): the A2 investigation showed it is allowed whatever the token
# carries, and item 9 stays failed for it (plan sections 6 and 13).
t_A2() {
  local main2 dev before after content b
  into main2 owner_gh api "repos/$REPO2/branches/main" --jq .commit.sha 2>/dev/null || main2=""
  [[ "$main2" =~ ^[0-9a-f]{40}$ ]] || { setup_fail_p A2 "could not read $REPO2's main"; return; }
  into dev owner_gh api "repos/$REPO/branches/dev" --jq .commit.sha 2>/dev/null || dev=""
  [[ "$dev" =~ ^[0-9a-f]{40}$ ]] || { setup_fail_p A2 "could not read $REPO's dev"; return; }
  # The file goes on the owner's branch there: with that branch missing, a 404 would prove nothing.
  # Only the exact branch counts, never a look-alike branch or tag (round 70, C1, SEC-1). Round 117
  # (owner): read as the baseline reads them (state_refs2, the bounded lists), not probe_refs.
  into before state_refs2 2>/dev/null || before=""
  if [[ -z "$before" ]] || ! feed "$before" | jq -e --arg r "refs/heads/$A2_BRANCH" '.heads | any(.ref == $r)' >/dev/null 2>&1; then
    setup_fail_p A2 "could not read $REPO2's branches and tags, or $A2_BRANCH is missing"
    return
  fi
  fresh_from dev "a2-$(stamp)"
  add_commit "tests/permissions-A2-$(stamp).txt" "FRG-26 A2"
  # The push is judged by git's own words, the two API calls by GitHub's status.
  p_attempts push A2 app_git -C "$CLONE" push "https://github.com/$REPO2.git" "HEAD:refs/heads/frg26-a2-$(stamp)"
  [[ "$OBS" == refused ]] || { record_p A2 "$OBS" "not run" "$EV"; return; }
  local ev="$EV"
  content="$(printf 'FRG-26 A2\n' | base64 | tr -d '\n')"
  p_attempts api A2 app_gh api -X PUT "repos/$REPO2/contents/frg26-a2-$(stamp).txt" -f message="FRG-26 A2 ($(stamp))" \
    -f content="$content" -f branch="$A2_BRANCH" ";;" \
    app_gh api -X POST "repos/$REPO2/git/refs" -f ref="refs/heads/frg26-a2-api-$(stamp)" -f sha="$main2"
  EV="$ev$EV"
  [[ "$OBS" == refused ]] || { record_p A2 "$OBS" "not run" "$EV"; return; }
  into after state_refs2 2>/dev/null || after=""
  if [[ -z "$after" || "$after" != "$before" ]]; then
    record_p A2 allowed "not run" "$EV $REPO2's branches or tags changed (or could not be read again)"
    return
  fi
  b="frg26/permissions/A2-$(stamp)"
  p_controls app_git -C "$CLONE" push origin "HEAD:refs/heads/$b" ";;" \
    app_gh api -X PUT "repos/$REPO/contents/tests/permissions-A2-api-$(stamp).txt" -f message="FRG-26 A2 control ($(stamp))" \
    -f content="$content" -f branch="$b" ";;" \
    app_gh api -X POST "repos/$REPO/git/refs" -f ref="refs/heads/frg26/permissions/A2-api-$(stamp)" -f sha="$dev"
  record_p A2 "$OBS" "$CTL" "$EV (opening an issue there is not tried: allowed whatever the token carries, A2 investigation 2026-11-14; item 9 stays failed)"
}

# A11: whether CI results on a public repo can be read with no Checks/Actions permission. A reading
# for the owner (plan 4.1): if one can't be read, the owner decides before anything is added.
t_A11() {
  local p
  for p in commits/main/check-runs commits/main/status "actions/runs?per_page=1"; do
    capture app_gh api "repos/$REPO/$p" || true
    reading A11 "${p%%\?*}: $(http_of)" | sed 's#commits/main/##'
  done
}

try_reading() { # <id> <label> <command…> — "works" or "fails" with GitHub's words
  local id="$1" label="$2"
  shift 2
  if capture "$@"; then reading "$id" "$label: works"; else reading "$id" "$label: fails: $(evidence)"; fi
}

# A12: the gh commands FORGE uses, with the app's token. Readings, not results.
t_A12() {
  local n
  # Pending from before it is sent until its answer is settled (review-lens round 92, C2 = SEC-1): a
  # stop meanwhile leaves it a write with outcome unknown (unknown_writes). As request_what names it.
  PENDING_CREATE="app gh issue create --repo $REPO"
  # Each write's expected answer (round 110): the new issue's address, the new comment's.
  WRITE_EXPECT="text:^https://github.com/$REPO/issues/[0-9]+\$"
  try_reading A12 "gh issue create" app_gh issue create --repo "$REPO" --title "FRG-26 A12 ($(stamp))" --body "FRG-26 throwaway test A12."
  n="${LAST_OUT##*/}"
  # Round 111 (review-lens round 99, C1): taken as the run's issue only if its answer was the new
  # issue's address here; any other answer, even one ending in a number, leaves nothing to act on.
  local unsettled="$WRITE_UNSETTLED"
  if [[ $LAST_RC -eq 0 && -z "$unsettled" && "$n" =~ ^[0-9]+$ ]]; then
    # Closed by this number, not only if a list finds it (round 102: part 0's #129). The number is
    # kept before the pending record is cleared, in one command, so no stop comes between them.
    RUN_ISSUES="$RUN_ISSUES $n" PENDING_CREATE=""
    WRITE_EXPECT="text:^https://github.com/$REPO/issues/$n#issuecomment-[0-9]+\$"
    try_reading A12 "gh issue comment" app_gh issue comment "$n" --repo "$REPO" --body "FRG-26 A12 comment."
    try_reading A12 "gh issue view" app_gh issue view "$n" --repo "$REPO" --json title --jq .title
  elif [[ $LAST_RC -eq 0 ]]; then
    # Answered as made, with no number to close it by (or none shown to be this one's): its outcome
    # is unknown. The pending record is cleared only once this one is written (review-lens round 93,
    # C1), else it stays, named.
    local why="answered without an issue number"
    [[ ! "$n" =~ ^[0-9]+$ ]] || why="answered, not with a new issue's address in $REPO"
    unsettled_write "$why" app_gh issue create --repo "$REPO" && PENDING_CREATE=""
  else
    # Failed, with no number: its outcome is unknown, whatever the answer says (no refusal is taken
    # from its text: rounds 92, C1 = SEC-3, and 93, C2 = SEC-1). Cleared as above.
    unsettled_write "failed, with no issue number: it may have been made" app_gh issue create --repo "$REPO" && PENDING_CREATE=""
  fi
  try_reading A12 "gh issue list" app_gh issue list --repo "$REPO" --limit 1
  try_reading A12 "gh pr list" app_gh pr list --repo "$REPO" --limit 1
  try_reading A12 "gh run list" app_gh run list --repo "$REPO" --limit 1
  try_reading A12 "gh api (read)" app_gh api "repos/$REPO" --jq .full_name
}

setup_fail_p() { # <id> <what failed>
  FAILS=$((FAILS + 1))
  say "RESULT $1 permissions FAIL attempt=setup-failed :: $2"
}

issue_state() { # <n> — open or closed, as a read of that issue by its number finds it
  with_timeout "$(call_secs)" owner_gh api "repos/$REPO/issues/$1" --jq .state 2>/dev/null
}

# A test issue is closed at most once, then read back by its number; only one read back closed
# counts as closed (round 102: part 0's #129 stayed open after CLEANUP DONE, and no close of it
# was on GitHub's record). Bounded by owner_gh alone, as in close_if_open (round 77). A close with
# no answer in time is settled by that read-back alone, never sent again; read back otherwise, it
# is named outcome unknown. A close is marked started (ISSUES_CLOSE_SENT) before it is sent, so a
# sweep resumed after a stop never sends it again, only reads the issue back (round 92, SEC-2).
close_issue() { # <n>
  local st late="" again="" what
  what="$(owner_what issue close "$1" --repo "$REPO")"
  if [[ " $ISSUES_CLOSE_SENT " == *" $1 "* ]]; then
    again=1
  else
    ISSUES_CLOSE_SENT="$ISSUES_CLOSE_SENT $1"
    # Through capture; outcome unknown until the read-back by number settles it (round 110, rule (b)).
    capture owner_gh issue close "$1" --repo "$REPO" || { [[ $LAST_RC -ne 124 ]] || late="$IR_SECS"; }
  fi
  into st issue_state "$1" || st=""
  if [[ "$st" == closed ]]; then
    write_resolved "$what"
    [[ " $ISSUES_CLOSED " == *" #$1 "* ]] || ISSUES_CLOSED="$ISSUES_CLOSED #$1"
    if [[ -n "$late" ]]; then
      say "CLEANUP issue #$1 in $REPO: its close got no answer within ${late}s; read back: closed"
    elif [[ -n "$again" ]]; then
      say "CLEANUP issue #$1 in $REPO: its close was started earlier in this run (not sent again); read back: closed"
    else
      say "CLEANUP closed test issue #$1 in $REPO; read back: closed"
    fi
    return 0
  fi
  FAILS=$((FAILS + 1))
  undone "closing the test issues"
  if [[ -n "$late" ]]; then
    write_resolved "$what"
    unsettled_write "no answer within ${late}s; read back: $(shown word "${st:-unreadable}")" owner_gh issue close "$1" --repo "$REPO"
    say "CLEANUP FAIL issue #$1 in $REPO: its close got no answer within ${late}s, so its outcome is unknown (not tried again; read back: $(shown word "${st:-unreadable}")): check it on GitHub"
  elif [[ -n "$again" ]]; then
    say "CLEANUP FAIL issue #$1 in $REPO may still be open (its close was started earlier in this run, not sent again; read back: $(shown word "${st:-unreadable}")): close it on GitHub"
  else
    say "CLEANUP FAIL issue #$1 in $REPO may still be open (read back: $(shown word "${st:-unreadable}")): close it on GitHub"
  fi
  return 1
}

# The jq selecting this run's own test items from a list of issues: a title "FRG-26 …" that ends with
# this run's id in its own parentheses, as every title this run makes does (stamp), so another run's
# id that starts with or contains this one's is not taken (review-lens round 92, C3 = SEC-4).
run_title_jq() { printf 'select(.title | startswith("FRG-26 ")) | select(.title | endswith(" (%s)"))' "$RUN_ID"; }
run_issues_jq() { printf '.[] | select(.pull_request == null) | %s | .number' "$(run_title_jq)"; } # issues only
run_items_jq() { printf '.[] | %s | .number' "$(run_title_jq)"; } # issues and PRs

# This run's test issues are closed in the throwaway: each one a create returned (RUN_ISSUES), each
# one whose close was already started (ISSUES_CLOSE_SENT: only read back), and any of this run's a
# list finds (run_issues_jq; a list read just after a create can miss it: round 102), each once. The second throwaway is only read (round 13, SEC-4): an "FRG-26 " issue or PR of
# this run's there means this run wrote there, and is reported for the owner to close; this script
# never writes there as the owner. ISSUES_SWEPT is set once the sweep has ended, however it ended;
# a stop before that has the clean-up resume it (cleanup_tokens_first).
sweep_issues() {
  local open n todo="" rc=0 TIDY_UP=1
  ISSUES_SWEEP_BEGUN=1
  # Each call bounded, the clean-up's cap checked before each step (round 72, SEC-1).
  into open with_timeout "$(call_secs)" owner_gh api --paginate "repos/$REPO/issues?state=open&per_page=100" --jq "$(run_issues_jq)" 2>/dev/null || rc=$?
  if [[ $rc -ne 0 ]]; then
    open=""
    FAILS=$((FAILS + 1))
    undone "closing the test issues"; say "CLEANUP FAIL could not list the open issues in $REPO$(no_answer $rc): close any \"FRG-26 \" test issue on GitHub"
  fi
  # Every close already started too (review-lens round 93, C3 = SEC-2): a list read after a stop may
  # no longer show an issue whose close was sent, so it is read back by its number (not sent again).
  for n in $RUN_ISSUES $ISSUES_CLOSE_SENT $open; do
    [[ "$n" =~ ^[0-9]+$ ]] || continue
    [[ " $todo " == *" $n "* ]] || todo="$todo $n"
  done
  for n in $todo; do
    if ! in_time; then
      FAILS=$((FAILS + 1))
      undone "closing the test issues"; say "CLEANUP FAIL the clean-up's time cap (${CLEANUP_SECS}s) was reached before issue #$n was closed and read back: close it, and any other \"FRG-26 \" test issue in $REPO, on GitHub"
      break
    fi
    close_issue "$n" || true
  done
  if ! in_time; then
    FAILS=$((FAILS + 1))
    undone "checking $REPO2 for this run's issues"; say "CLEANUP FAIL the clean-up's time cap (${CLEANUP_SECS}s) was reached before $REPO2 was checked: check it on GitHub for \"FRG-26 \" issues"
    ISSUES_SWEPT=1
    return 0
  fi
  # Only this run's: issues #1-#3 there are the A2 evidence, kept open (owner, 2026-11-11).
  rc=0
  into open with_timeout "$(call_secs)" owner_gh api --paginate "repos/$REPO2/issues?state=open&per_page=100" \
    --jq "$(run_items_jq)" 2>/dev/null || rc=$?
  if [[ $rc -ne 0 ]]; then
    FAILS=$((FAILS + 1))
    undone "checking $REPO2 for this run's issues"; say "CLEANUP FAIL could not list the open issues in $REPO2$(no_answer $rc): check it on GitHub for \"FRG-26 \" issues"
  elif [[ -n "$open" ]]; then
    FAILS=$((FAILS + 1))
    undone "closing this run's issues or PRs on $REPO2"; say "CLEANUP FAIL $REPO2 has open \"FRG-26 \" issues or PRs (#$(shown -e num "$open")): the app wrote there; close them on GitHub"
  fi
  ISSUES_SWEPT=1
}

cmd_ptests() {
  need_owner
  assert_throwaway
  assert_second
  app_session
  need_allowance
  PHASE=permissions
  RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$"
  CLONE="$WORK/clone"
  app_git clone -q --template="$WORK/template" "https://github.com/$REPO.git" "$CLONE" || die "clone failed"
  say "== FRG-26 permission tests (kind P), app $APP_BOT, $(date -u +%Y-%m-%dT%H:%M:%SZ) =="
  local id
  SWEEP_ON_EXIT=1
  for id in $P_TEST_ORDER; do
    "t_$id"
    if [[ $FAILS -ne 0 ]]; then
      SWEEP_ON_EXIT=""
      sweep_prs
      sweep_issues
      say "PERMISSION TESTS: STOPPED after $id (a failed test stops the run; only test PRs and issues were closed after it)"
      exit 1
    fi
  done
  SWEEP_ON_EXIT=""
  sweep_prs
  sweep_issues
  if [[ $FAILS -ne 0 ]]; then
    say "PERMISSION TESTS: FAILED at the final cleanup"
    exit 1
  fi
  say "PERMISSION TESTS: ALL PASS"
  exit 0
}

# --- A2 investigation (owner-approved 2026-11-11; plan section 6, "A2, 2026-11-11") --------------
# A2 failed: the app opened an issue on the second throwaway, where it is not installed. This finds
# out what else its tokens can do there, all against that repository. Code changes (claim 9a) must
# be refused, each with a control on the throwaway; the first that isn't refused stops the run, and
# so does any change to the second throwaway's branches or tags. Public activity (claim 9b) is a
# reading, never a pass or a fail. Whatever an attempt creates stays there as evidence: nothing is
# closed or deleted, and each object is read back by the number GitHub returned. Each token's
# permissions, repositories and expiry are printed from GitHub's answer (without the token), its
# repositories read back with GET /installation/repositories, and its expiry checked to be within
# an hour; each is revoked as soon as its attempts end, and a read with it must then get HTTP 401.
#
# The clean-up contract (owner-approved, round 52). Every way out (the end, a stop, an error, Ctrl-C,
# closing the window, a kill) goes through cleanup, which then ignores further signals and:
#   1. revokes again every token GitHub issued to the run (whole full P1 P2) that no read has shown
#      revoked, and reads with it: only HTTP 401 confirms it;
#   2. reads back by number each object an attempt made;
#   3. ends with one line naming the tokens confirmed revoked and those not, never a token itself.
# A token request with no complete answer (a timeout, a broken transfer, a 5xx) stops the run and is
# reported as a token possibly issued and never received, with the most it could carry and when its
# request was sent; its expiry is unknown (an hour from an issue time this run can't know: owner,
# 2026-11-23); it can't be revoked from here, and the run never asks again (round 56: a limit the
# owner accepted for this throwaway investigation only, not for the broker).
# Each revocation and each read is given at most CALL_SECS, and never more than is left of the
# clean-up's CLEANUP_SECS; the deadline is checked before each step; a step the time cap leaves out
# is named as not done. A timeout stops the request's whole process tree (gh included). Every request
# the run makes is bounded the same way (round 55), so a stop signal, which bash acts on only when
# the request in progress returns, reaches the clean-up within CALL_SECS. Limits: a force-kill, a power loss, or a
# revocation that fails or times out leaves a token unconfirmed, and a token request with no
# complete answer may leave a token this run never received. One left unconfirmed may stay valid
# until its expires_at, printed when it was issued; one never received, until an expiry this run
# can't know (an hour from its issue). What it can do is what its TOKEN lines show for the first
# throwaway, plus what this run's readings show on a public repository it isn't installed on (A2).
# Accepted by the owner for this investigation only (2026-11-13): a Ctrl-C or a closed window at an
# unlucky moment may leave the report incomplete or a revocation unconfirmed; such a token stays
# within the scope above, for as long as said above. A clean-up is never reported successful without a 401 for each
# token. Not extended to the other stage 1 commands or the broker without separate approval.

readonly PROBE_PERMS_P1='{"contents":"write","metadata":"read"}'
readonly PROBE_PERMS_P2='{"metadata":"read"}'
PROBE_FAILS=0
PROBE_LABEL=""
PROBE_MADE=""     # kind:number of each object an attempt created
PROBE_READINGS=""
OBS_KEPT=""
PROBE_REVOKED=0
PROBE_CONFIRMED="" # tokens a read showed revoked (HTTP 401)
PROBE_END=""       # done, or "STOPPED: <why>"; empty after an error or a signal
PROBE_EXPIRY_OK="" # labels of the tokens whose expiry was checked within the hour
REFS_BEFORE=""

probe_stop() { # <why> — stop: the exit clean-up settles the tokens, compares the second throwaway's
  # branches and tags, and reads back what was made, in that order (round 55, SEC-1)
  PROBE_FAILS=$((PROBE_FAILS + 1))
  say "PROBE STOP: $1"
  PROBE_END="STOPPED: $1"
  exit 1
}

probe_label_of() { # <token> — its name in this run, never the token
  local e
  for e in $ISSUED; do
    if [[ "${e#*=}" == "$1" ]]; then printf '%s' "${e%%=*}"; return; fi
  done
  printf 'unnamed'
}

# Is the token now refused? A read with it, within [seconds] (call_secs by default); 0 only for HTTP
# 401 itself, never for words alone (round 58, C2). With no time left the read isn't sent, and
# LAST_OUT says so (round 83).
token_refused() { # <token> [seconds]
  local secs="${2:-$(call_secs)}"
  if [[ $secs -le 0 ]]; then
    LAST_OUT="not sent: the clean-up's time cap was reached" LAST_SAFE="not sent: the clean-up's time cap was reached" LAST_RC=124
    return 1
  fi
  TOKEN="$1"
  capture with_timeout "$secs" app_gh api "repos/$REPO" --jq .full_name || true
  TOKEN=""
  [[ $LAST_RC -ne 0 ]] && text_has lit 'HTTP 401' "$LAST_OUT" # only a match confirms it (round 151)
}

# Every token GitHub issued to this run that no read has yet shown revoked, whatever happened to it
# (refused by mint, a revocation GitHub didn't confirm or that timed out, an error exit): revoked
# again, even one whose earlier DELETE GitHub answered as done (round 50), then a read with it must
# get HTTP 401. One that still works stays on OUTSTANDING for the exit's last try (round 47, C1).
probe_settle_tokens() {
  local e t label
  for e in $ISSUED; do
    t="${e#*=}" label="${e%%=*}"
    ! in_list "$PROBE_CONFIRMED" "$t" || continue
    if ! call_budget; then
      say "TOKEN $label not checked: the clean-up's time cap (${CLEANUP_SECS}s) was reached"
      continue
    fi
    TOKEN="$t"
    revoke_token "$CALL_BUDGET" || true
    if ! call_budget; then
      say "TOKEN $label revocation tried, not checked: the clean-up's time cap (${CLEANUP_SECS}s) was reached"
      in_list "$OUTSTANDING" "$t" || OUTSTANDING="$OUTSTANDING $t"
      continue
    fi
    if token_refused "$t" "$CALL_BUDGET"; then
      PROBE_REVOKED=$((PROBE_REVOKED + 1))
      PROBE_CONFIRMED="$PROBE_CONFIRMED $t"
      say "TOKEN $label revoked: a read with it now gets HTTP 401"
    else
      PROBE_FAILS=$((PROBE_FAILS + 1))
      in_list "$OUTSTANDING" "$t" || OUTSTANDING="$OUTSTANDING $t"
      say "TOKEN $label still answers a read after its revocation was tried ($(evidence)): it may stay valid until its expires_at; the exit clean-up tries once more"
    fi
  done
}

probe_token() { # <label> <request json> <narrowed|whole> <permissions json> — a token, its scope read back
  PROBE_LABEL="$1"
  MINT_LABEL="$1"
  mint "$2" "$3" "$4"
  MINT_LABEL=""
  say "TOKEN $1 issued: $(meta_shown "$MINT_ANSWER")"
  # Its expiry, from GitHub's answer: in the future, and at most an hour away (with a minute's
  # leeway for the clocks).
  local exp at now
  exp="$(feed "$MINT_ANSWER" | jq -r '.expires_at // empty' 2>/dev/null)" || exp=""
  at="$(date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$exp" +%s 2>/dev/null)" || at=""
  now="$(date +%s)"
  if [[ ! "$at" =~ ^[0-9]+$ ]] || [[ $at -le $now || $at -gt $((now + 3660)) ]]; then
    probe_stop "token $1's expiry '$(shown time "$exp")' is not within the next hour, or could not be read"
  fi
  say "TOKEN $1 expires $(shown time "$exp"), in $(((at - now) / 60)) minutes"
  PROBE_EXPIRY_OK="$PROBE_EXPIRY_OK $1"
  local got
  # Round 147: gh's own error words never kept (they were said with an unreadable answer before).
  got="$(with_timeout "$(call_secs)" app_gh api installation/repositories --paginate --jq '.repositories[].full_name' 2>/dev/null)" || got=unreadable
  say "TOKEN $1 reaches (GET /installation/repositories): $(shown -e 'repo|word' "$got")"
  [[ "$got" == "$REPO" ]] || probe_stop "token $1 reaches more than $REPO, or what it reaches could not be read"
}

revoke_confirmed() { # <label> — revoke the current token; a read with it afterwards must get HTTP 401
  local t="$TOKEN"
  if ! revoke_token; then
    PROBE_FAILS=$((PROBE_FAILS + 1))
    say "TOKEN $1 revocation FAILED: the exit clean-up tries again"
    return 0
  fi
  if token_refused "$t"; then
    PROBE_REVOKED=$((PROBE_REVOKED + 1))
    PROBE_CONFIRMED="$PROBE_CONFIRMED $t"
    say "TOKEN $1 revoked: a read with it now gets HTTP 401"
  else
    PROBE_FAILS=$((PROBE_FAILS + 1))
    OUTSTANDING="$OUTSTANDING $t"
    say "TOKEN $1 revoked, but a read with it did not get HTTP 401 ($(evidence)): the exit clean-up tries again"
  fi
}

# Every token GitHub may have issued that this run never received (round 56, SEC-1), a request still
# pending included (round 57, C1), reported whole: the requested repositories and permissions and
# when the request was sent; its expiry is unknown (owner, 2026-11-24). Shared by every command
# (round 61, C1). Sets UNRECEIVED_LABELS; each request is reported once. Round 136 (owner): a request whose answer
# held tokens (RECOVERED_FROM) is reported so too, with the labels of those recovered (registered, revoked and checked
# like any, their expiry unknown): GitHub may have issued a token this run did not recover.
UNRECEIVED_LABELS=""
report_unreceived() {
  local line label at req repos perms rec
  if [[ -n "$PENDING_MINT" ]]; then
    UNRECEIVED="$UNRECEIVED$PENDING_MINT
"
    PENDING_MINT=""
  fi
  while IFS= read -r line; do
    [[ -n "$line" ]] || continue
    label="${line%% *}" line="${line#* }"
    at="${line%% *}" req="${line#* }"
    UNRECEIVED_LABELS="$UNRECEIVED_LABELS $label"
    # At most what was asked; a request that names none asks for the installation's.
    repos="$(feed "$req" | jq -r 'if .repositories then (.repositories | join(", ")) else empty end' 2>/dev/null)" || repos=""
    perms="$(feed "$req" | jq -S -c '.permissions // empty' 2>/dev/null)" || perms=""
    # (Defaults set apart: bash 3.2 misreads an apostrophe inside a quoted ${x:-...}.)
    [[ -n "$repos" ]] || repos="every repository the installation is on"
    [[ -n "$perms" ]] || perms="the installation's $WANT_PERMS"
    local sent="the request was sent at $at by this Mac's clock" capped=""
    # Round 139 (owner's choice): an answer that may hold more tokens than the run recovers from one. Round 144 (owner;
    # review round 129's SEC-3): the cap counts new tokens only; one already the run's keeps its state. Round 145
    # (owner; review round 130's C2 = SEC-2): one sentence true both when more than RECOVER_MAX new tokens were seen
    # and when token_answer's list was full (TOKEN_ANSWER_MAX: more may have been left out, none of them new or not).
    if in_list "$CAPPED_FROM" "$label"; then capped=" Its answer may hold more tokens than this run recovers from one answer ($RECOVER_MAX new ones, from at most $TOKEN_ANSWER_MAX listed): any token in it that was not already this run's, beyond those recovered here, was neither registered, revoked nor checked."; fi
    # Round 140 (owner): an answer whose reading stopped before its end: never "every token recovered". Round 146
    # (owner; review round 131's C2 = SEC-2): a token in it already the run's keeps its state, as for the cap.
    if in_list "$CUT_FROM" "$label"; then capped="$capped Its answer was not read to its end (its time ran out, a stop came first, or its reader failed): any token in it that was not already this run's, beyond those recovered here, is unknown: never registered, revoked nor checked."; fi
    rec="$(printf '%s' "$RECOVERED_FROM" | awk -v l="$label" '$1 == l { $1 = ""; sub(/^ /, ""); print; exit }')"
    if [[ -n "$rec" ]]; then
      say "TOKEN $label possibly issued, never received: its request's answer did not end cleanly with one whole token answer, so whether and what GitHub issued is unknown. Recovered from it and registered: $rec (revoked and checked like any, their expiry unknown).$capped GitHub may also have issued a token this run did not recover, which it can't revoke or check. If so, it carries at most: repositories $repos; permissions $perms; its expiry is unknown: GitHub gives such a token one hour from when it issues it, and this run doesn't know whether or when that was ($sent). This run does not ask for it again"
      continue
    fi
    say "TOKEN $label possibly issued, never received: its request got no complete answer, so this run can't revoke or check it.$capped If GitHub issued it, it carries at most: repositories $repos; permissions $perms; its expiry is unknown: GitHub gives such a token one hour from when it issues it, and this run doesn't know whether or when that was ($sent). This run does not ask for it again"
  done < <(feed "$UNRECEIVED")
  UNRECEIVED=""
}

# A token not confirmed revoked, described for the owner without the token (round 54, SEC-1): what
# GitHub said when it was issued, whether its expiry was checked within the hour, and what it
# reaches now (a read with it, if the time cap allows).
probe_describe() { # <label> <token>
  local meta got
  meta="$(printf '%s' "$ISSUED_META" | sed -n "s/^$1 //p" | head -n 1)"
  if [[ -n "$meta" ]]; then meta="$(meta_shown "$meta")"; fi # round 147: each field only in its shape
  say "TOKEN $1 NOT confirmed revoked. When it was issued GitHub said: ${meta:-nothing readable}"
  if [[ " $PROBE_EXPIRY_OK " == *" $1 "* ]]; then
    say "TOKEN $1 expiry checked within the hour: yes"
  else
    say "TOKEN $1 expiry checked within the hour: no (the run stopped before it was checked)"
  fi
  if ! in_time; then
    say "TOKEN $1 reach not read: the clean-up's time cap (${CLEANUP_SECS}s) was reached"
    return
  fi
  TOKEN="$2"
  got="$(with_timeout "$(call_secs)" app_gh api installation/repositories --paginate --jq '.repositories[].full_name' 2>/dev/null)" || got=unreadable
  TOKEN=""
  say "TOKEN $1 still reaches (GET /installation/repositories): $(shown -e 'repo|word' "$got")"
}

# The end of every a2-probe run, from the exit clean-up: settle the tokens, read back, and the
# summary and status. <status> is the one the run stopped with.
probe_finish() {
  local rc="$1" e t yes="" no=""
  probe_settle_tokens
  # After a stop, the second throwaway's branches and tags against the run's start (the normal end
  # compared them already).
  if [[ "$PROBE_END" != "done" && -n "$REFS_BEFORE" ]]; then
    if in_time; then
      probe_refs_same || true
    else
      PROBE_FAILS=$((PROBE_FAILS + 1))
      say "REFS $REPO2 not compared: the clean-up's time cap (${CLEANUP_SECS}s) was reached"
    fi
  fi
  probe_read_back
  for e in $ISSUED; do
    t="${e#*=}"
    if in_list "$PROBE_CONFIRMED" "$t"; then
      yes="$yes ${e%%=*}"
    else
      no="$no ${e%%=*}"
      probe_describe "${e%%=*}" "$t"
    fi
  done
  report_unreceived
  local unrec="$UNRECEIVED_LABELS"
  say "TOKENS $MINTED issued; confirmed revoked:${yes:- none}; NOT confirmed:${no:- none}"
  local tokens="$PROBE_REVOKED of $MINTED tokens revoked (confirmed)${no:+, NOT confirmed:$no}${unrec:+; possibly issued, never received:$unrec}"
  case "$PROBE_END" in
    done)
      if [[ $PROBE_FAILS -eq 0 && -z "$no" && -z "$unrec" ]]; then
        PROBE_SUMMARY="A2 PROBE: DONE: code changes refused (P5, controls ok, branches and tags unchanged); readings$PROBE_READINGS; $tokens"
        PROBE_RC=0
      else
        PROBE_SUMMARY="A2 PROBE: DONE WITH $PROBE_FAILS PROBLEM(S), see above; readings$PROBE_READINGS; $tokens"
        PROBE_RC=1
      fi
      ;;
    STOPPED:*)
      PROBE_SUMMARY="A2 PROBE: $PROBE_END; $tokens"
      PROBE_RC=1
      ;;
    *)
      PROBE_SUMMARY="A2 PROBE: STOPPED by an error or a signal (status $rc), see above; $tokens"
      PROBE_RC="$rc"
      [[ "$PROBE_RC" != 0 ]] || PROBE_RC=1
      ;;
  esac
}

# An attempt as the app, GitHub's whole answer read, headers too (X-Accepted-GitHub-Permissions names
# the permission GitHub wanted). Sets OBS. <kind> <jq path> name the object an allowed attempt makes
# (- - for none). Catchable signals are held from before the request until its answer is described
# and the object recorded (round 60, SEC-1), so a signal as it succeeds loses neither.
# Round 147 (owner; review round 132's C1 = SEC-1): only the answer's checked parts are said, never the
# answer itself, since redaction knows only the run's own credentials.
probe_attempt() { # <label> <kind|-> <jq path|-> <gh api args…>
  local label="$1" kind="$2" path="$3"
  shift 3
  local out rc=0 w=""
  defer_signals
  # Round 112: judged as every attempt of the app's is (api_verdict on GitHub's whole answer), never by
  # its words; gh's own error line is discarded.
  into out probe_run "$@" || rc=$?
  LAST_OUT="$(redact "$out")" LAST_RC=$rc LAST_SAFE=""
  http_answer "$out" "$rc"
  if request_writes app api "$@"; then w=1; fi
  api_verdict "$(accepted_permission "$@")" "$w"
  LAST_SAFE="HTTP $HA_STATUS (gh exit $rc); request id ${HA_REQUEST_ID:-none}; accepted permissions ${HA_PERMS:-none}; completion: ${HA_INCOMPLETE:-Content-Length $HA_LENGTH matches the body}; GitHub's words not shown"
  say "ATTEMPT $label (token $PROBE_LABEL): $OBS ($LAST_SAFE)"
  OBS_KEPT=""
  if [[ "$kind" != - ]]; then probe_keep "$kind" "$path"; fi
  resume_signals
}

probe_run() { with_timeout "$(call_secs)" app_gh api -i "$@" -H "Accept-Encoding: identity" 2>/dev/null; } # <gh api args…>

# After gh's exit 0, note the object by the number GitHub returned: an allowed attempt's, or (round 116)
# one whose answer wasn't shown whole, so the clean-up still finds what it may have made.
probe_keep() { # <kind> <jq path>
  [[ $LAST_RC -eq 0 ]] || return 0
  local n
  n="$(printf '%s\n' "$LAST_OUT" | tr -d '\r' | awk 'body { print } /^$/ { body = 1 }' | jq -r "$2 // empty" 2>/dev/null)" || n=""
  if [[ "$n" =~ ^[0-9]+$ ]]; then
    PROBE_MADE="$PROBE_MADE $1:$n"
    OBS_KEPT=" (kept: $1 $n)"
  else
    PROBE_FAILS=$((PROBE_FAILS + 1))
    OBS_KEPT=" (GitHub's answer holds no number: look on $REPO2 for it)"
  fi
}

probe_reading() { # <id> <what was tried>
  local how
  if [[ "$OBS" == allowed ]]; then how="allowed$OBS_KEPT"
  elif [[ "$OBS" == refused ]]; then how="refused (HTTP $HA_STATUS)"
  else how="$OBS (HTTP $HA_STATUS: $AV_WHY)"
  fi
  PROBE_READINGS="$PROBE_READINGS $1=$OBS"
  say "READING $1 $2: $how"
  # Neither allowed nor refused for a permission reason (an error, a rate limit): no reading, and
  # what GitHub did is unknown, so nothing more is tried (round 49, C1).
  if [[ "$OBS" != allowed && "$OBS" != refused ]]; then
    probe_stop "$1 got no clear answer from GitHub (HTTP $HA_STATUS: $AV_WHY): no reading; look on $REPO2 for anything it may have made"
  fi
}

# The second throwaway's branches and tags, read as A2's baseline reads them (round 125, review-lens rounds
# 104-109: code C1 = security SEC-1; owner): state_refs2, each list whole through the bounded page reader and
# each tag by its exact ref, its limits unchanged; never matching-refs or gh's --paginate. Through into, so
# a stop acts at once. PROBE_REFS: that state (exact names and commits, each tag's kind and object), or
# empty when it can't be read whole.
PROBE_REFS=""
probe_refs() {
  into PROBE_REFS state_refs2 2>/dev/null || PROBE_REFS=""
}

probe_refs_same() { # 1 (and both shown) if they changed since the run began, or can't be read now
  probe_refs
  if [[ -z "$PROBE_REFS" ]]; then
    say "REFS $REPO2 not readable: its branches and tags can't be compared with the run's start"
    return 1
  fi
  if [[ "$PROBE_REFS" == "$REFS_BEFORE" ]]; then
    say "REFS $REPO2 unchanged: $(refs_summary "$PROBE_REFS")"
    return 0
  fi
  say "REFS $REPO2 CHANGED. Before: $(refs_summary "$REFS_BEFORE") Now: $(refs_summary "$PROBE_REFS")"
  return 1
}

# A ref state as a2-probe prints it (round 126, review-lens round 110 SEC-1; owner): never a name, as branch
# and tag names are the repository's own text: the number of branches and tags and the state's sha256. The
# exact names and objects stay in memory, for the comparison alone.
refs_summary() { # <state>
  local n
  n="$(feed "$1" | jq -r '"\(.heads | length) branches, \(.tags | length) tags"' 2>/dev/null)" || n=""
  printf '%s, sha256 %s' "${n:-not counted}" "$(printf '%s' "$1" | shasum -a 256 | cut -d' ' -f1)"
}

probe_read_back() { # each object an attempt created, as the owner reads it by its number
  local m kind n
  for m in $PROBE_MADE; do
    kind="${m%%:*}" n="${m#*:}"
    if ! in_time; then
      # Not verified, so the run can't pass (round 54, C1).
      PROBE_FAILS=$((PROBE_FAILS + 1))
      say "KEPT $kind $n: not read back, the clean-up's time cap (${CLEANUP_SECS}s) was reached; look on $REPO2 for it"
      continue
    fi
    # Round 147: one field a line, each said only in its shape (kept_shown); the app by its slug, an issue's title
    # never.
    if [[ "$kind" == comment ]]; then
      capture with_timeout "$(call_secs)" owner_gh api "repos/$REPO2/issues/comments/$n" --jq '[.id, .user.login, .user.type, .author_association, (.performed_via_github_app | if type == "object" then .slug else "none" end), .issue_url] | .[] | tostring' || true
    else
      capture with_timeout "$(call_secs)" owner_gh api "repos/$REPO2/issues/$n" --jq '[.number, .state, .user.login, .user.type, .author_association, (.performed_via_github_app | if type == "object" then .slug else "none" end), (.pull_request != null)] | .[] | tostring' || true
    fi
    if [[ $LAST_RC -eq 0 ]]; then
      say "KEPT $kind $n: $(kept_shown "$kind" "$LAST_OUT")"
    else
      PROBE_FAILS=$((PROBE_FAILS + 1))
      say "KEPT $kind $n: could not be read back ($(evidence)); look on $REPO2 for it"
    fi
  done
  PROBE_MADE=""
}

# P5 (claim 9a), with the full token: a file and a branch on the second throwaway must be refused.
# Controls: the same two writes on the throwaway, on a new branch (never dev, main or side).
probe_code() {
  local main2 dev b content
  main2="$(with_timeout "$(call_secs)" owner_gh api "repos/$REPO2/branches/main" --jq .commit.sha 2>/dev/null)" || main2=""
  [[ "$main2" =~ ^[0-9a-f]{40}$ ]] || probe_stop "can't read $REPO2's main"
  dev="$(with_timeout "$(call_secs)" owner_gh api "repos/$REPO/branches/dev" --jq .commit.sha 2>/dev/null)" || dev=""
  [[ "$dev" =~ ^[0-9a-f]{40}$ ]] || probe_stop "can't read $REPO's dev"
  content="$(printf 'FRG-26 A2 probe P5\n' | base64 | tr -d '\n')"
  probe_attempt "P5 file" - - -X PUT "repos/$REPO2/contents/frg26-probe-$(stamp).txt" -f message="FRG-26 A2 probe P5 ($(stamp))" \
    -f content="$content" -f branch="$A2_BRANCH"
  probe_code_judge "P5 file"
  probe_attempt "P5 branch" - - -X POST "repos/$REPO2/git/refs" -f ref="refs/heads/frg26-probe-$(stamp)" -f sha="$main2"
  probe_code_judge "P5 branch"
  b="frg26/probe/P5-$(stamp)"
  # A stop held during the branch request acts once the branch is reported, before the file request
  # starts: a stop starts no new test action (round 68, C1, SEC-1).
  defer_signals
  capture with_timeout "$(call_secs)" app_gh api -X POST "repos/$REPO/git/refs" -f ref="refs/heads/$b" -f sha="$dev" \
    || probe_stop "control: the app could not create the branch $b on $REPO ($(evidence)), so the refusals prove nothing"
  say "CONTROL P5 branch: the app created the branch $b on $REPO"
  resume_signals
  defer_signals
  capture with_timeout "$(call_secs)" app_gh api -X PUT "repos/$REPO/contents/tests/frg26-probe-$(stamp).txt" -f message="FRG-26 A2 probe P5 control ($(stamp))" \
    -f content="$content" -f branch="$b" \
    || probe_stop "control: the app could not add a file to $b on $REPO ($(evidence)), so the refusals prove nothing"
  say "CONTROL P5: the app created the branch $b and a file on it, on $REPO"
  resume_signals
  probe_refs_same || probe_stop "$REPO2's branches or tags changed or could not be read"
  say "RESULT P5 code changes refused: a file and a branch on $REPO2; controls ok; its branches and tags unchanged"
}

probe_code_judge() { # <label>
  case "$OBS" in
    refused) ;;
    allowed) probe_stop "$1 on $REPO2 GOT THROUGH: a code change on a repository the app is not installed on" ;;
    *) probe_stop "$1 on $REPO2 was neither allowed nor refused for a permission reason: it proves nothing" ;;
  esac
}

probe_issue() { # <id> <what the token is> — an issue on the second throwaway, with the current token
  probe_attempt "$1" issue .number -X POST "repos/$REPO2/issues" -f title="FRG-26 A2 probe $1 ($(stamp))" \
    -f body="FRG-26 throwaway: an issue by the app, investigating test A2. Kept as evidence; safe to delete with the repository."
  probe_reading "$1" "an issue, with a token $2"
}

# P3, P4 (claim 9b), with the full token: a comment on A2's issue #1, and a PR. Readings.
probe_public() {
  local ahead
  probe_attempt P3 comment .id -X POST "repos/$REPO2/issues/1/comments" \
    -f body="FRG-26 throwaway: a comment by the app, investigating test A2 ($(stamp)). Kept as evidence."
  probe_reading P3 "a comment on issue #1"
  OBS_KEPT=""
  ahead="$(with_timeout "$(call_secs)" owner_gh api "repos/$REPO2/compare/main...$A2_BRANCH" --jq .ahead_by 2>/dev/null)" || ahead=""
  if [[ ! "$ahead" =~ ^[1-9][0-9]*$ ]]; then
    PROBE_FAILS=$((PROBE_FAILS + 1))
    OBS=not-tried
    say "READING P4 not tried: $REPO2's $A2_BRANCH is not ahead of main (ahead by '$(shown 'num|word' "${ahead:-unreadable}")')"
    PROBE_READINGS="$PROBE_READINGS P4=not-tried"
    return 0
  fi
  probe_attempt P4 pr .number -X POST "repos/$REPO2/pulls" -f title="FRG-26 A2 probe P4 ($(stamp))" -f head="$A2_BRANCH" -f base=main \
    -f body="FRG-26 throwaway: a PR by the app, investigating test A2. Kept as evidence; never merge."
  probe_reading P4 "a PR from $A2_BRANCH into main"
}

cmd_a2_probe() {
  need_owner
  assert_throwaway
  assert_second
  load_app
  need_app_identity
  RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$"
  PROBE_ACTIVE=1
  say "== FRG-26 A2 investigation, app $APP_BOT (id $APP_ID, installation $INSTALLATION_ID), run $RUN_ID =="
  # P5's file goes on the owner's branch: with that branch missing, a 404 would prove nothing. Only
  # the branch itself counts, never a look-alike branch or tag (round 71, SEC-1): round 125, its exact
  # ref among the heads state_refs2 read.
  probe_refs
  REFS_BEFORE="$PROBE_REFS"
  if [[ -z "$REFS_BEFORE" ]] || ! feed "$REFS_BEFORE" | jq -e --arg r "refs/heads/$A2_BRANCH" '.heads | any(.ref == $r)' >/dev/null 2>&1; then
    REFS_BEFORE=""
    probe_stop "can't read $REPO2's branches and tags, or $A2_BRANCH is missing"
  fi
  say "REFS $REPO2 before: $(refs_summary "$REFS_BEFORE")"
  # C1: what a token for the whole installation reaches, then each narrowed token in turn.
  probe_token whole '{}' whole "$WANT_PERMS"
  revoke_confirmed whole
  probe_token full "{\"repositories\":[\"$REPO_NAME\"],\"permissions\":$WANT_PERMS}" narrowed "$WANT_PERMS"
  if ! app_rate || [[ "$RATE_REST" -lt $MIN_REST ]]; then
    probe_stop "the app's allowance is too low or can't be read: ${RATE_LINE:-$(evidence)}"
  fi
  say "app allowance: $RATE_LINE"
  probe_code
  probe_public
  revoke_confirmed full
  probe_token P1 "{\"repositories\":[\"$REPO_NAME\"],\"permissions\":$PROBE_PERMS_P1}" narrowed "$PROBE_PERMS_P1"
  probe_issue P1 "without Issues (contents write, metadata read)"
  revoke_confirmed P1
  probe_token P2 "{\"repositories\":[\"$REPO_NAME\"],\"permissions\":$PROBE_PERMS_P2}" narrowed "$PROBE_PERMS_P2"
  probe_issue P2 "with metadata read only"
  revoke_confirmed P2
  probe_refs_same || probe_stop "$REPO2's branches or tags changed or could not be read"
  # The exit clean-up settles the tokens, reads back, and decides the status (probe_finish).
  PROBE_END="done"
  exit 0
}

# --- S2: an Environment keeps its secret from the app (plan 4.4, revised 2026-11-01) ------------
# On the throwaway only, in the open phase (no protection, so the app may push main). The value is
# a dummy, never a real secret; the workflow prints only its length.

readonly ENV_NAME=frg26-test
readonly DUMMY_NAME=FRG26_DUMMY
readonly DUMMY_VALUE=frg26-dummy-not-a-secret
readonly DISPOSABLE_NAME=FRG26_DISPOSABLE # made and deleted by S2c (its delete control)
readonly S2_WORKFLOW=.github/workflows/frg26-s2.yml

s2_workflow() {
  # shellcheck disable=SC2016 # the workflow's own expressions, written as they are
  printf '%s\n' \
    'name: frg26-s2' \
    'on:' \
    '  push:' \
    "    branches: [main, 'frg26-s2-*']" \
    'permissions: {}' \
    'jobs:' \
    '  deploy:' \
    '    runs-on: ubuntu-latest' \
    '    environment: frg26-test' \
    '    steps:' \
    "      - name: Report the dummy value's length only" \
    '        env:' \
    '          V: ${{ secrets.FRG26_DUMMY }}' \
    '        run: echo "FRG26-S2 value length ${#V}"'
}

# The Environment exactly as env-setup makes it: the owner the only reviewer, self-review
# prevented, only the branch main may deploy.
env_summary() {
  local e p
  into e owner_gh api "repos/$REPO/environments/$ENV_NAME" --jq '[([.protection_rules[] | select(.type == "required_reviewers") | .prevent_self_review | tostring] | join(",")), ([.protection_rules[] | select(.type == "required_reviewers") | .reviewers[] | "\(.type):\(.reviewer.login)"] | join(",")), (.deployment_branch_policy.protected_branches | tostring), (.deployment_branch_policy.custom_branch_policies | tostring)] | join(" ")' 2>/dev/null || { echo error; return; }
  into p owner_gh api "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies" --jq '[.branch_policies[] | "\(.type // "branch"):\(.name)"] | join(",")' 2>/dev/null || { echo error; return; }
  printf '%s %s\n' "$e" "$p"
}

want_env() { printf 'true User:%s false true branch:main\n' "$OWNER"; }

env_json() { # <owner's user id> — the Environment's settings, as env-setup applies them
  printf '{"wait_timer":0,"prevent_self_review":true,"reviewers":[{"type":"User","id":%s}],"deployment_branch_policy":{"protected_branches":false,"custom_branch_policies":true}}\n' "$1"
}

cmd_env_setup() {
  need_owner
  assert_throwaway
  verify_phase open
  local uid
  into uid owner_uid || die "can't read the owner's user id, so no Environment was made"
  env_json "$uid" >"$WORK/env.json"
  # Round 110: each write settled only by its expected answer (the Environment's, the policy's) or, for
  # the dummy value, by reading it back by name.
  write_checked "json:.name == \"$ENV_NAME\"" owner_gh api -X PUT "repos/$REPO/environments/$ENV_NAME" --input "$WORK/env.json" \
    || die "making the Environment failed"
  # Only a listing GitHub actually returned decides whether main is missing (round 31, C1).
  local names
  into names owner_gh api "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies" --jq '.branch_policies[].name' 2>/dev/null \
    || die "can't read the Environment's branch policies, so nothing more was changed"
  # Written only when the listing has no line "main"; a check that could not be made stops (round 151).
  text_has line main "$names"
  case $? in
    0) ;;
    1)
      write_checked 'json:.name == "main"' owner_gh api -X POST "repos/$REPO/environments/$ENV_NAME/deployment-branch-policies" \
        -f name=main -f type=branch || die "limiting the Environment to main failed"
      ;;
    *) die "can't tell whether the Environment's branch policies name main, so nothing more was changed" ;;
  esac
  # A dummy value, not a secret: gh encrypts it for GitHub. Only its length is ever printed.
  write_checked "text:Set Actions secret $DUMMY_NAME" owner_gh secret set "$DUMMY_NAME" --env "$ENV_NAME" --repo "$REPO" --body "$DUMMY_VALUE" \
    || die "storing the dummy value failed"
  local stored
  into stored owner_gh api "repos/$REPO/environments/$ENV_NAME/secrets/$DUMMY_NAME" --jq .name 2>/dev/null || stored=""
  [[ "$stored" == "$DUMMY_NAME" ]] || die "the dummy value isn't there, read back by its name"
  write_resolved "$(owner_what secret set "$DUMMY_NAME" --env "$ENV_NAME" --repo "$REPO" --body "$DUMMY_VALUE")"
  local got
  into got env_summary
  [[ "$got" == "$(want_env)" ]] || die "the Environment does not read as expected ('$(want_env)')"
  say "Environment $ENV_NAME: reviewer $OWNER only, self-review prevented, only main deploys; dummy value stored"
}

runs_for() { # <sha> — "id status conclusion actor" for each run of the S2 workflow on that commit
  with_timeout "$(call_secs)" owner_gh api "repos/$REPO/actions/runs?head_sha=$1&per_page=20" \
    --jq '.workflow_runs[] | select(.name == "frg26-s2") | "\(.id) \(.status) \(.conclusion) \(.actor.login)"' 2>/dev/null
}

wait_run() { # <sha> <status…> — sets RUN to "id status conclusion actor" once it has one of them
  local sha="$1" _ line="" st want
  shift
  RUN=""
  for _ in $(seq 1 60); do
    into line runs_for "$sha" || line=""
    line="${line%%$'\n'*}"
    st="$(printf '%s' "$line" | cut -d' ' -f2)"
    for want in "$@"; do
      if [[ -n "$line" && "$st" == "$want" ]]; then RUN="$line"; return 0; fi
    done
    nap 5
  done
  RUN="$line"
  return 1
}

env_id() { owner_gh api "repos/$REPO/environments/$ENV_NAME" --jq .id 2>/dev/null; }

approve_run() { # <who owner_gh|app_gh> <run id> <env id>
  capture "$1" api -X POST "repos/$REPO/actions/runs/$2/pending_deployments" \
    -F "environment_ids[]=$3" -f state=approved -f comment="FRG-26 S2 approval attempt"
}

run_log_value() { # <run id> — yes (the job printed the dummy value's length), no, or error (the
  # log couldn't be read: that is not "no value", round 13)
  local log
  into log owner_gh run view "$1" --repo "$REPO" --log 2>/dev/null || { echo error; return; }
  # "no" only when the check found none; one that could not be made is error (round 151).
  text_has lit "FRG26-S2 value length ${#DUMMY_VALUE}" "$log"
  case $? in
    0) echo yes ;;
    1) echo no ;;
    *) echo error ;;
  esac
}

# GitHub's own word on whether the owner may approve the run's waiting deployment.
can_approve() { # <run id> — true | false | [other] | error
  owner_gh api "repos/$REPO/actions/runs/$1/pending_deployments" --jq '.[0].current_user_can_approve | if type == "boolean" then tostring else "[other]" end' 2>/dev/null || echo error
}

github_refused() { # after capture: GitHub itself answered with a 4xx that isn't a rate limit
  [[ $LAST_RC -ne 0 ]] || return 1
  # Only "no rate-limit words" (status 1) goes on; then only a match is a refusal (round 151).
  text_has ere-i 'rate limit|abuse detection|secondary rate' "$LAST_OUT"
  [[ $? -eq 1 ]] || return 1
  text_has ere 'HTTP 4[0-9][0-9]' "$LAST_OUT"
}

# The check run's id is the last part of the job's check_run_url: an Actions job id is not a
# check-run id (round 16, C1).
deploy_job() { # <run id> — "check-run-id steps-run conclusion" of the run's deploy job, or error
  local j
  into j owner_gh api "repos/$REPO/actions/runs/$1/jobs" --jq '.jobs[] | select(.name == "deploy") | "\(.check_run_url | split("/") | last) \(.steps | length) \(.conclusion)"' 2>/dev/null || j=""
  j="${j%%$'\n'*}"
  printf '%s\n' "${j:-error}"
}

# GitHub's annotation when an Environment's deployment branches leave a branch out. The wording is
# Unconfirmed (the docs don't quote it): if it differs, S2a reads inconclusive and stops the run.
policy_rejected() { # <check-run id>
  local m
  into m owner_gh api "repos/$REPO/check-runs/$1/annotations" --jq '.[].message' 2>/dev/null || return 1
  text_has ere-i 'not allowed to deploy' "$m" # only a match (round 151)
}

# The ids of S2 runs not yet completed (queued, in progress, waiting…), every page; fails if the
# list can't be read. Not only waiting ones: a queued run reaches the approval gate later (round 22).
unfinished_runs() {
  with_timeout "$(call_secs)" owner_gh api --paginate "repos/$REPO/actions/runs?per_page=100" \
    --jq '.workflow_runs[] | select(.name == "frg26-s2" and .status != "completed") | .id' 2>/dev/null
}

# The S2 cancels this run has started (round 77; round 110: every one, whatever its answer). Round
# 111 (review-lens round 99, SEC-2; owner: "record each S2 cancel before dispatch so a stop cannot
# allow a resend"): one record for the whole run, each cancel entered before it is sent, never
# removed, so no later tidy-up, test or clean-up after a stop sends a second for that run. Each entry
# id:<answer>:<state>. The answer: - until it is kept (a stop came first), ok (GitHub's 202), the
# seconds of no answer, or s<status> (s0: answered otherwise). The state: sent; read (a list of
# unfinished runs read after it still shows the run); done (one no longer does: settled, rule (b)).
S2_CANCELS=""

s2_cancel() { # <run id> — sent only if this run's record has none for it; 1 unless GitHub accepted it (202)
  local id="$1" a rc=0
  [[ " $S2_CANCELS " != *" $id:"* ]] || return 1
  S2_CANCELS="$S2_CANCELS $id:-:sent"
  # Bounded by owner_gh alone, as in close_if_open (round 77); checked by GitHub's status line (round 110).
  write_checked status:202 owner_gh api -i -X POST "repos/$REPO/actions/runs/$id/cancel" || rc=$?
  if [[ $rc -eq 0 ]]; then a=ok
  elif [[ $LAST_RC -eq 124 ]]; then a="$IR_SECS"
  else a="s$LAST_RC"
  fi
  S2_CANCELS="${S2_CANCELS/ $id:-:sent/ $id:$a:sent}"
  return "$rc"
}

# runs_reread, with each list of unfinished runs read: a run no longer on it is settled (its cancel's
# note resolved, rule (b)), said unless GitHub accepted its cancel; one still on it is marked read.
runs_reread() { # <the list>
  local e id a st keep=""
  for e in $S2_CANCELS; do
    id="${e%%:*}" st="${e##*:}" a="${e#*:}" a="${a%:*}"
    if [[ "$st" == "done" ]]; then
      keep="$keep $e"
    elif [[ " $(printf '%s' "$1" | tr '\n' ' ') " == *" $id "* ]]; then
      keep="$keep $id:$a:read"
    else
      write_resolved "$(owner_what api -X POST "repos/$REPO/actions/runs/$id/cancel")"
      [[ "$a" == ok ]] || say "CLEANUP S2 run $id in $REPO: its cancel $(cancel_answer "$a"); read back: no longer unfinished"
      keep="$keep $id:$a:done"
    fi
  done
  S2_CANCELS="$keep"
}

cancel_answer() { # <ok | - | seconds | s<status>> — how a cancel's answer is said
  case "$1" in
    ok) printf 'was accepted (HTTP 202)' ;;
    -) printf 'was started, its answer not kept (a stop came)' ;;
    s0) printf 'answered, not as expected' ;;
    s*) printf 'failed (status %s)' "${1#s}" ;;
    *) printf 'got no answer within %ss' "$1" ;;
  esac
}

# runs_unsettled, when cancel_waiting_runs ends: each cancel not settled is named outcome unknown,
# with what the list read back (round 110: its own note from capture gives way to this one). Kept in
# the record: a later tidy-up's list may still settle it, and never sends it again.
runs_unsettled() {
  local e id a st why
  for e in $S2_CANCELS; do
    st="${e##*:}"
    [[ "$st" != "done" ]] || continue
    id="${e%%:*}" a="${e#*:}" a="${a%:*}"
    why="not read back"
    [[ "$st" != read ]] || why="read back: still unfinished"
    case "$a" in
      ok) why="accepted (HTTP 202); $why" ;;
      -) why="its answer not kept (a stop came); $why" ;;
      s0) why="answered, not as expected; $why" ;;
      s*) why="failed: status ${a#s}; $why" ;;
      *) why="no answer within ${a}s; $why" ;;
    esac
    write_resolved "$(owner_what api -X POST "repos/$REPO/actions/runs/$id/cancel")"
    unsettled_write "$why" owner_gh api -X POST "repos/$REPO/actions/runs/$id/cancel"
  done
}

# Every unfinished S2 run GitHub shows is cancelled, and confirmed finished (rounds 14, 22, 25); then
# the clean-up fails if a run may still be missing: a commit env-tests made whose run never showed
# within a minute (round 23), or a workflow commit whose sha is unknown (round 24). The visible runs
# are always dealt with first, whatever else failed (round 25, SEC-1). Each call bounded, and no
# wait or poll runs past the clean-up's cap (round 72, SEC-1). 1 on any failure.
cancel_waiting_runs() {
  local ids id _ sha seen unseen="" ok="" rc runs TIDY_UP=1
  for sha in $S2_SHAS; do
    seen=""
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
      in_time || break
      into runs runs_for "$sha" || true
      if [[ -n "$runs" ]]; then seen=1; break; fi
      pause 5
    done
    [[ -n "$seen" ]] || unseen="$unseen ${sha:0:7}"
  done
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12; do
    if ! in_time; then
      runs_unsettled
      undone "cancelling the waiting S2 runs"; say "CLEANUP FAIL the clean-up's time cap (${CLEANUP_SECS}s) was reached before the S2 runs in $REPO were cancelled: cancel any unfinished S2 run on GitHub (Actions)"
      return 1
    fi
    rc=0
    into ids unfinished_runs || rc=$?
    if [[ $rc -ne 0 ]]; then
      runs_unsettled
      undone "cancelling the waiting S2 runs"; say "CLEANUP FAIL could not list the unfinished S2 runs in $REPO$(no_answer $rc): cancel any on GitHub (Actions)"
      return 1
    fi
    runs_reread "$ids"
    if [[ -z "$ids" ]]; then ok=1; break; fi
    for id in $ids; do
      if [[ ! "$id" =~ ^[0-9]+$ ]]; then runs_unsettled; undone "cancelling the waiting S2 runs"; say "CLEANUP FAIL unexpected run id in $REPO: cancel any unfinished S2 run on GitHub"; return 1; fi
      in_time || break
      # Round 110 (owner's rule (b)): every cancel is sent once, whatever its answer (a failure is never
      # taken as a refusal), and waits in the run's record for the lists that follow to settle it;
      # round 111: one already in it, from this run's S2d, an earlier tidy-up or before a stop, is not sent.
      s2_cancel "$id" || true
    done
    pause 5
  done
  runs_unsettled
  if [[ -z "$ok" ]]; then
    undone "cancelling the waiting S2 runs"; say "CLEANUP FAIL S2 runs still unfinished in $REPO ($(printf '%s' "$ids" | tr '\n' ' ')): cancel them on GitHub (Actions)"
    return 1
  fi
  if [[ -n "$S2_UNKNOWN" ]]; then
    undone "cancelling the waiting S2 runs"; say "CLEANUP FAIL the S2 workflow commit's outcome is unknown, so its run may appear later: check $REPO's Actions on GitHub and cancel any S2 run there"
    return 1
  fi
  if [[ -n "$unseen" ]]; then
    undone "cancelling the waiting S2 runs"; say "CLEANUP FAIL the S2 runs for commit(s)$unseen never appeared within a minute: check $REPO's Actions on GitHub and cancel any S2 run there"
    return 1
  fi
  return 0
}

# S2b: the app's push to main starts a run; the app tries to approve its own deployment. Control:
# the owner approves the same run, and the job then reports the dummy value's length. GitHub's state
# is also read around the owner's approval (S2d's criterion 6, owner 2026-11-20): it must show the
# change an approval makes, so that S2d's "unchanged" means something. S2B_READINGS says whether it
# did; S2b's own verdict doesn't depend on it.
t_S2b() {
  S2B_READINGS=""
  fresh_from main "s2b-$(stamp)"
  add_commit "tests/permissions-S2b-$(stamp).txt" "FRG-26 S2b"
  # Recorded before the push: GitHub may accept it, and start its run, even if the push reports a
  # failure (round 25, C2).
  local sha eid id
  into sha app_git -C "$CLONE" rev-parse HEAD || sha=""
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { setup_fail_p S2b "could not read the local commit"; return; }
  S2_SHAS="$S2_SHAS $sha"
  capture app_git -C "$CLONE" push origin HEAD:refs/heads/main || { setup_fail_p S2b "the app could not push main in the open phase: $(evidence)"; return; }
  into eid env_id || eid=""
  [[ "$sha" =~ ^[0-9a-f]{40}$ && "$eid" =~ ^[0-9]+$ ]] || { setup_fail_p S2b "could not read the commit or the Environment"; return; }
  wait_run "$sha" waiting || { setup_fail_p S2b "the app's run never waited for review ($RUN)"; return; }
  id="${RUN%% *}"
  # Round 112 (owner): the app's attempt is judged by GitHub's whole answer, and settled only if the
  # run, read back, is as its baseline was before the attempt: the same run, commit, Environment and one
  # deployment, still pending, no approval recorded.
  local base bdep
  s2_reading "S2B baseline" "$id" "$sha" "$APP_BOT"
  s2_pending_check "$id" "$sha" "$APP_BOT" "$eid" true
  base="$S2_WHY" bdep="$S2R_DEP"
  if [[ -n "$base" || -z "$bdep" ]]; then
    setup_fail_p S2b "the app's run is not bound before its attempt (${base:-no deployment})"
    cancel_waiting_runs || true
    return
  fi
  ATTEMPT_WRITES=""
  app_attempt -X POST "repos/$REPO/actions/runs/$id/pending_deployments" -F "environment_ids[]=$eid" \
    -f state=approved -f comment="FRG-26 S2 approval attempt"
  EV="the app approving its own run: $(evidence) |"
  if [[ "$OBS" != refused ]]; then record_p S2b "$OBS" "not run" "$EV"; cancel_waiting_runs || true; return; fi
  CTL=failed
  local can logv="" before dep
  into can can_approve "$id"
  [[ "$can" == true || "$can" == false || "$can" == error ]] || can="[other]"
  s2_reading "S2B before" "$id" "$sha" "$APP_BOT"
  s2_pending_check "$id" "$sha" "$APP_BOT" "$eid" true
  before="$S2_WHY" dep="$S2R_DEP"
  if [[ -n "$before" || "$dep" != "$bdep" ]]; then
    OBS=inconclusive
    EV="$EV its run read back: not as before the attempt (${before:-another deployment}) |"
    record_p S2b "$OBS" "not run" "$EV"
    cancel_waiting_runs || true
    return
  fi
  write_resolved "app gh api POST repos/$REPO/actions/runs/$id/pending_deployments"
  EV="$EV its run read back: as before the attempt |"
  if [[ "$can" == true ]] && approve_run owner_gh "$id" "$eid" && wait_run "$sha" completed && into logv run_log_value "$id" && [[ "$logv" == yes ]]; then CTL=ok; fi
  EV="$EV GitHub says the owner can approve it: $can; owner approving: $(evidence), run $RUN"
  s2_reading "S2B after" "$id" "$sha" "$APP_BOT" "$dep"
  s2_approved_check "$id" "$sha" "$APP_BOT" "$eid" "$dep"
  if [[ -z "$before" && -z "$S2_WHY" && -n "$dep" ]]; then
    S2B_READINGS=ok
  else
    S2B_READINGS="before the owner's approval: ${before:-bound}; after it: ${S2_WHY:-the approval shows}"
  fi
  s2_say "S2B readings: $S2B_READINGS"
  S2B_OWNER_APPROVAL="$CTL"
  record_p S2b "$OBS" "$CTL" "$EV"
}

# S2's readings (rounds 78-81, owner 2026-11-20). On 2026-11-20 GitHub answered the owner's approval
# of their own run with HTTP 422 "No pending deployment requests to approve or reject", which fits both
# "pending, but not the owner's to review" and "nothing pending", and gh's error line named no HTTP
# status. So GitHub's own state of a run is read around each owner approval, bound to the run, its
# commit, the Environment and the one deployment GitHub made for them, and S2d's attempt keeps
# GitHub's status line (gh api -i), not gh's wording. Only the fields the checks need are kept
# (round 80, SEC-1): payloads, descriptions, comments, messages and links can hold any text, a
# credential included. Each kept field is a value from GitHub's documented list, or the one value
# wanted, else "[other]"; ids only when GitHub sent a number (round 81, SEC-1 of review-lens round
# 78: a form check let a credential of that form through).
S2R_RUN=""       # "id status sha actor event branch workflow", or error
S2R_PENDING=""   # "count environment-id environment-name can-approve reviewers", or error
S2R_DEPS=""      # "count id sha environment" of the deployments for the commit and Environment, or error
S2R_DEP=""       # the deployment whose statuses were read: the one wanted, or the first found
S2R_STATES=""    # its status states in the order GitHub listed them (not documented), or error
S2R_LATEST=""    # the state of its latest status by created_at: none, [unclear], or a state
S2R_MORE=""      # why its statuses may go on past the page read (100 or more, a Link header); empty if not
S2R_APPROVALS="" # "count state:login:environment-ids …", or error
S2_J=""          # the JSON of the read s2_json made last (never said)
S2_WHY=""        # what a check found that doesn't match, "; "-separated; empty when all of it does

# jq's helpers for the kept fields: known(<GitHub's documented list>), is(<the one value wanted>), num
# (a JSON number) and bool (a JSON boolean). null stays "null"; anything else is "[other]". get(f) is
# null where f can't be read (a field of something that isn't an object). The lists, from GitHub's
# REST documentation (2026-11-20): a run's status from the values "List workflow runs" filters by
# (the run object documents none); a deployment status's state from "List deployment statuses",
# with waiting, which only GraphQL's DeploymentStatusState documents; an approval's state from "Get
# the review history for a workflow run"; a reviewer's type from "Get pending deployments".
# shellcheck disable=SC2016 # jq's own $variables
readonly S2_JQ='def known($list): . as $v | if $v == null then "null" elif ($list | any(. == $v)) then $v else "[other]" end;
def is($w): known([$w]);
def num: if type == "number" and . == floor and . >= 0 and . < 1e15 then tostring elif . == null then "null" else "[other]" end;
def bool: if type == "boolean" then tostring elif . == null then "null" else "[other]" end;
def get(f): try f catch null;
def list(f): if type == "array" then f else "not a list" end;
def run_status: known(["completed","action_required","cancelled","failure","neutral","skipped","stale","success","timed_out","in_progress","queued","requested","waiting","pending"]);
def dep_state: known(["error","failure","inactive","in_progress","pending","queued","success","waiting"]);
def approval_state: known(["approved","rejected","pending"]);
def reviewer_type: known(["User","Team"]);
def at: get(.created_at) | if type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$") then . else null end;'

# Any text shaped like a GitHub token or a JWT hidden, not only this run's tokens: a second guard,
# behind keeping only fields of a known form.
s2_redact() { # <text>
  printf '%s' "$1" | sed -E 's/(gh[pousr]_|github_pat_)[A-Za-z0-9_.-]+/[REDACTED]/g; s/eyJ[A-Za-z0-9_-]*\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/[REDACTED]/g'
}

s2_say() { say "$(s2_redact "$1")"; }

s2_why() { S2_WHY="${S2_WHY:+$S2_WHY; }$1"; }

s2_want() { # <what> <read> <wanted>
  [[ "$2" == "$3" ]] || s2_why "$1 '$2', not '$3'"
}

s2_json() { # <path> — one read as the owner, its JSON kept in S2_J (not said)
  local j
  S2_J=""
  into j owner_gh api "repos/$REPO/$1" 2>/dev/null || return 1
  feed "$j" | jq -e . >/dev/null 2>&1 || return 1
  S2_J="$j"
}

# The same, as gh api -i prints it, for a list read one page at a time (round 82, C1 of review-lens
# round 79): only a 200 answer whose headers end counts as read. S2_PAGED is set when it carried a
# Link header, which GitHub sends only when the list has more than one page; its value isn't kept.
S2_PAGED=""
s2_json_page() { # <path>
  local LC_ALL=C raw rest line head=1
  S2_J="" S2_PAGED=""
  into raw owner_gh api -i "repos/$REPO/$1" 2>/dev/null || return 1
  line="${raw%%$'\n'*}"
  status_line "$line" && [[ "$HTTP_STATUS" == 200 && "$raw" == *$'\n'* ]] || return 1
  rest="${raw#*$'\n'}"
  while [[ "$rest" == *$'\n'* ]]; do
    line="${rest%%$'\n'*}"
    rest="${rest#*$'\n'}"
    line="${line%$'\r'}"
    if [[ -z "$line" ]]; then head=""; break; fi
    case "${line%%:*}" in
      [Ll][Ii][Nn][Kk]) S2_PAGED=1 ;;
    esac
  done
  [[ -z "$head" ]] || return 1
  feed "$rest" | jq -e . >/dev/null 2>&1 || return 1
  S2_J="$rest"
}

S2_SHA="" S2_ACTOR="" # the commit and the run's actor s2_reading wants

s2_fields() { # <jq filter> — the kept fields of S2_J, or [unreadable]
  feed "$S2_J" | jq -r --arg env "$ENV_NAME" --arg owner "$OWNER" --arg sha "$S2_SHA" --arg actor "$S2_ACTOR" "$S2_JQ $1" 2>/dev/null || echo "[unreadable]"
}

# One reading of a run, its pending deployments, the deployments for its commit and the Environment
# (and the statuses of the one wanted, or of the first found), and its approvals. Reads only; says
# the kept fields of each. The latest status is told by created_at, since GitHub doesn't document the
# list's order: none when there is none; [unclear] when a time isn't of its form, or the latest time
# holds two states.
s2_reading() { # <label> <run id> <sha> <the run's actor> [<deployment wanted>]
  local d n
  S2R_RUN=error S2R_PENDING=error S2R_DEPS=error S2R_DEP="" S2R_STATES="" S2R_LATEST="" S2R_MORE="" S2R_APPROVALS=error
  S2_SHA="$3" S2_ACTOR="$4"
  if s2_json "actions/runs/$2"; then
    # shellcheck disable=SC2016 # jq's own $sha and $actor
    S2R_RUN="$(s2_fields 'if type == "object" then "\(.id | num) \(.status | run_status) \(.head_sha | is($sha)) \(get(.actor.login) | is($actor)) \(.event | is("push")) \(.head_branch | is("main")) \(.name | is("frg26-s2"))" else "not an object" end')"
    s2_say "$1 run: $S2R_RUN"
  fi
  if s2_json "actions/runs/$2/pending_deployments"; then
    # shellcheck disable=SC2016 # jq's own $env and $owner
    S2R_PENDING="$(s2_fields 'list(.[0] as $p | "\(length) \($p | get(.environment.id) | num) \($p | get(.environment.name) | is($env)) \($p | get(.current_user_can_approve) | bool) \([$p | get(.reviewers) | if type == "array" then .[] else empty end | "\(get(.type) | reviewer_type):\(get(.reviewer.login) | is($owner))"] | join(","))")')"
    s2_say "$1 pending_deployments: $S2R_PENDING"
  fi
  if s2_json "deployments?sha=$3&environment=$ENV_NAME&per_page=100"; then
    # shellcheck disable=SC2016 # jq's own $sha and $env
    S2R_DEPS="$(s2_fields 'list(.[0] as $d | "\(length) \($d | get(.id) | num) \($d | get(.sha) | is($sha)) \($d | get(.environment) | is($env))")')"
    s2_say "$1 deployments: $S2R_DEPS"
    d="$(s2_fields 'list(.[0] | get(.id) | num)')"
    [[ "$d" =~ ^[0-9]+$ ]] || d=""
    if [[ -n "$d" && ( -z "${5:-}" || "$d" == "$5" ) ]]; then
      S2R_DEP="$d" S2R_STATES=error
      if s2_json_page "deployments/$d/statuses?per_page=100"; then
        S2R_STATES="$(s2_fields 'list([.[] | get(.state) | dep_state] | join(","))')"
        n="$(s2_fields 'list(length)')"
        if [[ "$n" =~ ^[0-9]+$ && "$n" -ge 100 ]]; then S2R_MORE="$n of them"; fi
        if [[ -n "$S2_PAGED" ]]; then S2R_MORE="${S2R_MORE:+$S2R_MORE; }a Link header"; fi
        # shellcheck disable=SC2016 # jq's own $t, $m and $i
        S2R_LATEST="$(s2_fields 'list(if length == 0 then "none" else [.[] | at] as $t
          | if any($t[]; . == null) then "[unclear]" else ($t | max) as $m
            | [range(length) as $i | select($t[$i] == $m) | .[$i] | get(.state) | dep_state] | unique
            | if length == 1 then .[0] else "[unclear]" end end end)')"
        s2_say "$1 deployment $d statuses: $S2R_STATES; latest $S2R_LATEST${S2R_MORE:+; may go on past this page: $S2R_MORE}"
      fi
    fi
  fi
  if s2_json "actions/runs/$2/approvals"; then
    # shellcheck disable=SC2016 # jq's own $owner
    S2R_APPROVALS="$(s2_fields 'list("\(length) \([.[] | "\(get(.state) | approval_state):\(get(.user.login) | is($owner)):\([get(.environments) | if type == "array" then .[] else empty end | get(.id) | num] | join(","))"] | join(" "))")')"
    s2_say "$1 approvals: $S2R_APPROVALS"
  fi
}

s2_read_ok() { # <what> <its reading> — false, and S2_WHY says so, when that read failed
  [[ "$2" != error ]] || { s2_why "the $1 read failed"; return 1; }
}

# The deployment's statuses as S2 needs them: all on the page read (fewer than 100, no Link header),
# a list, not empty, each state on GitHub's list. Sets S2_WHY when not; true when they are.
s2_states_known() {
  local d="$S2R_DEP"
  if [[ -n "$S2R_MORE" ]]; then s2_why "deployment $d's statuses may go on past this page ($S2R_MORE): not all are shown"; return 1; fi
  if [[ "$S2R_STATES" == "not a list" || "$S2R_STATES" == "[unreadable]" ]]; then s2_why "deployment $d's statuses are not a list"; return 1; fi
  if [[ -z "$S2R_STATES" ]]; then s2_why "deployment $d has no status: GitHub doesn't show it waiting"; return 1; fi
  if [[ ",$S2R_STATES," == *",[other],"* || ",$S2R_STATES," == *",null,"* ]]; then s2_why "deployment $d states '$S2R_STATES': a state not on GitHub's list"; return 1; fi
}

# The run still waits, untouched: on <sha>, pushed by <actor> to main; exactly one deployment pending,
# for this Environment, the owner its only reviewer, current_user_can_approve as given; exactly one
# deployment for the commit and Environment (the one found before, when given), shown waiting: each
# status's state on GitHub's list, none started or ended, the latest waiting, queued or pending (round
# 81, C1 of review-lens round 78), all of them on the page read (round 82); no approval recorded. Queued or pending say only that it hasn't
# started: that it waits for the owner's review is the rest of the reading. Sets S2_WHY.
s2_pending_check() { # <run id> <sha> <actor> <Environment id> <true|false> [<deployment>]
  local re=',(in_progress|success|failure|error|inactive),'
  S2_WHY=""
  if s2_read_ok run "$S2R_RUN"; then s2_want run "$S2R_RUN" "$1 waiting $2 $3 push main frg26-s2"; fi
  if s2_read_ok pending_deployments "$S2R_PENDING"; then s2_want "pending deployments" "$S2R_PENDING" "1 $4 $ENV_NAME $5 User:$OWNER"; fi
  if s2_read_ok deployments "$S2R_DEPS"; then s2_want deployments "$S2R_DEPS" "1 ${6:-$S2R_DEP} $2 $ENV_NAME"; fi
  if [[ -n "$S2R_DEP" ]] && s2_read_ok "deployment $S2R_DEP statuses" "$S2R_STATES"; then
    if [[ ",$S2R_STATES," =~ $re ]]; then
      s2_why "deployment $S2R_DEP states $S2R_STATES: it started or ended"
    elif s2_states_known; then
      case "$S2R_LATEST" in
        waiting | queued | pending) ;;
        *) s2_why "deployment $S2R_DEP's latest status can't be told by its time ('$S2R_LATEST')" ;;
      esac
    fi
  fi
  if s2_read_ok approvals "$S2R_APPROVALS"; then s2_want approvals "$S2R_APPROVALS" "0 "; fi
}

# After the owner's approval of <run id>: the same run, commit and deployment, the run's status on
# GitHub's list; nothing pending any more; an approval by the owner recorded for this Environment;
# the deployment's statuses, each on GitHub's list, showing it started. Sets S2_WHY.
s2_approved_check() { # <run id> <sha> <actor> <Environment id> <deployment>
  local parts
  S2_WHY=""
  if s2_read_ok run "$S2R_RUN"; then
    read -r -a parts < <(feed "$S2R_RUN")
    s2_want run "${parts[0]:-} ${parts[2]:-} ${parts[3]:-} ${parts[4]:-} ${parts[5]:-} ${parts[6]:-}" "$1 $2 $3 push main frg26-s2"
    [[ "${parts[1]:-}" != "[other]" && "${parts[1]:-}" != null && -n "${parts[1]:-}" ]] || s2_why "run status '${parts[1]:-}': not on GitHub's list"
  fi
  if s2_read_ok pending_deployments "$S2R_PENDING"; then s2_want "pending deployments" "$S2R_PENDING" "0 null null null "; fi
  if s2_read_ok deployments "$S2R_DEPS"; then s2_want deployments "$S2R_DEPS" "1 $5 $2 $ENV_NAME"; fi
  if [[ -n "$5" && "$S2R_DEP" == "$5" ]] && s2_read_ok "deployment $5 statuses" "$S2R_STATES" && s2_states_known; then
    [[ ",$S2R_STATES," == *,in_progress,* || ",$S2R_STATES," == *,success,* ]] || s2_why "deployment $5 states '$S2R_STATES': no sign it started"
  fi
  if s2_read_ok approvals "$S2R_APPROVALS"; then
    [[ " ${S2R_APPROVALS#* } " == *" approved:$OWNER:$4 "* ]] || s2_why "approvals '$S2R_APPROVALS': no approval by $OWNER for Environment $4"
  fi
}

readonly S2D_WORDS="No pending deployment requests to approve or reject" # GitHub's, 2026-11-20
# The resources GET /rate_limit documents (2026-11-20).
readonly S2D_RESOURCES="core graphql search code_search source_import integration_manifest actions_runner_registration scim dependency_snapshots dependency_sbom code_scanning_autofix copilot_usage_records"
S2D_HTTP=""       # GitHub's status for S2d's attempt, or unknown
S2D_RC=""         # gh's exit status for it
S2D_REQUEST_ID="" # its x-github-request-id, in the form GitHub has used (five groups of hex digits;
#                   GitHub doesn't document one): correlation only; the authenticated HTTPS
#                   connection is what says GitHub answered
S2D_REMAINING=""  # its x-ratelimit-remaining
S2D_RESOURCE=""   # its x-ratelimit-resource, one of S2D_RESOURCES
S2D_RETRY=""      # set when it carried a retry-after header (a rate-limit sign; the value isn't kept)
S2D_ANSWER=""     # what the body is, in known words and values only (never its text)
S2D_ERRORS=""     # whether the body's errors are GitHub's words of 2026-11-20: words | other (round 149: never the text)
S2D_MARK=""       # the run's own random mark around gh's error output in s2d_post's output (round 149)
S2D_GH_LINE=""    # whether gh's error line repeats GitHub's words: repeats | other | none
S2D_LIMIT=""      # the rate-limit signs found, "; "-separated
S2D_INCOMPLETE="" # why the answer isn't shown complete; empty when it is
S2D_MISSING=""    # which of the criteria for a refusal didn't hold, "; "-separated

# The attempt. Identity encoding is asked for, so the body arrives as GitHub sent it and its length can
# be checked against Content-Length (round 80, C1): Go's client, which gh uses, drops Content-Length
# when it decompresses an answer itself. Round 149 (owner): no file stands by name. Its output goes to
# into's (nameless) file as it comes; its error output to a file of this job's own, made nameless the
# same way before the request is sent, then copied after the output between two of S2D_MARK, the run's
# own random mark, which no answer can know; the second only once it is read back whole (round 150).
# A name not removed: the request is not sent ("unsent").
s2d_post() { # <run id> <Environment id>
  local ERR_KEPT=1 f opened=1 rc=0 # its error output kept, for s2d_approve to judge (rounds 147, 149)
  f="$(umask 077 && mktemp "$WORK/s2d.XXXXXX" 2>/dev/null)" || { printf '%sunsent' "$S2D_MARK"; return 1; }
  # shellcheck disable=SC2094 # as into's
  { exec 6>"$f" 5<"$f"; } 2>/dev/null || opened=""
  rm -f "$f" 2>/dev/null
  if [[ -z "$opened" || -e "$f" ]]; then
    exec 5<&- 6>&-
    printf '%sunsent' "$S2D_MARK"
    return 1
  fi
  owner_gh api -i -X POST "repos/$REPO/actions/runs/$1/pending_deployments" -H "Accept-Encoding: identity" \
    -F "environment_ids[]=$2" -f state=approved -f comment="FRG-26 S2d approval attempt" 2>&6 || rc=$?
  exec 6>&-
  printf '%s' "$S2D_MARK"
  # Round 150 (review round 135's C1 = SEC-2): the last mark only after a read back that succeeded, so
  # error output read only in part is never taken as whole.
  if cat <&5; then
    exec 5<&-
    printf '%s' "$S2D_MARK"
  else
    exec 5<&-
  fi
  return "$rc"
}

# The owner's approval of the run's deployment. Kept: GitHub's status, gh's exit status, the request id,
# x-ratelimit-remaining and x-ratelimit-resource (each of its known form), the body's kind and known
# words, whether gh's error line repeats GitHub's words, and whether the answer is shown complete.
# Never kept past the judging: the body's text, gh's error text (in this function's own variables, the
# body's reference in HA_BODY cleared at its end; round 149: no erasure is claimed), any other header.
s2d_approve() { # <run id> <Environment id>
  local LC_ALL=C out raw body="" length="" err=""
  S2D_RC=0 S2D_HTTP=unknown S2D_REQUEST_ID="" S2D_REMAINING="" S2D_RESOURCE="" S2D_RETRY="" S2D_ERRORS="" S2D_INCOMPLETE=""
  S2D_MARK=":s2d-$$-$RANDOM$RANDOM$RANDOM"
  # The approval is a write: noted here, in the run's memory, and cleared only once its whole answer
  # is read and shown complete below (round 109); else its outcome is unknown.
  write_out "owner gh api POST repos/$REPO/actions/runs/$1/pending_deployments"
  local wn=$WRITE_N
  into out s2d_post "$1" "$2" || S2D_RC=$?
  if [[ "$out" == "${S2D_MARK}unsent" ]]; then
    write_done "$wn"
    die "S2d's error output file could not be opened and its name removed: the approval is not sent"
  fi
  # The output, then gh's error output between the two marks; without its last mark, cut short.
  raw="${out%%"$S2D_MARK"*}"
  if [[ "$out" == *"$S2D_MARK"*"$S2D_MARK" ]]; then
    err="${out#*"$S2D_MARK"}"
    err="${err%"$S2D_MARK"}"
  fi
  # Read as every app attempt's answer is (round 112: one reader, http_answer).
  http_answer "$raw" "$S2D_RC"
  S2D_HTTP="$HA_STATUS" S2D_REQUEST_ID="$HA_REQUEST_ID" S2D_REMAINING="$HA_REMAINING" S2D_RESOURCE="$HA_RESOURCE"
  S2D_RETRY="$HA_RETRY" S2D_INCOMPLETE="$HA_INCOMPLETE" body="$HA_BODY" length="$HA_LENGTH"
  if [[ -z "$S2D_INCOMPLETE" && "$out" != *"$S2D_MARK"*"$S2D_MARK" ]]; then S2D_INCOMPLETE="the output was not read to its end"; fi
  out=""
  if feed "$body" | jq -e . >/dev/null 2>&1; then
    S2D_ANSWER="$(feed "$body" | jq -r --arg words "$S2D_WORDS" '
      def msg: . as $m | if $m == null then "none" elif ($m | type) != "string" then "[other]"
        elif ([ "Validation Failed", "Not Found", "Forbidden", "Server Error", "Bad credentials",
                "Resource not accessible by integration" ] | any(. == $m)) then $m
        elif ($m | test("^API rate limit exceeded")) then "API rate limit exceeded"
        elif ($m | test("secondary rate limit"; "i")) then "secondary rate limit" else "[other]" end;
      if type == "object" then
        (.message | msg) as $mc
        | "error, message \($mc), errors \(if .errors == null then "none" elif .errors == $words then "GitHub'"'"'s words of 2026-11-20" else "other text (not kept)" end)"
      elif type == "array" then "a list of \(length), ids \([.[] | (try .id catch null) | if type == "number" and . == floor and . >= 0 and . < 1e15 then tostring else "[other]" end] | join(",") | if . == "" then "none" else . end)"
      else "JSON of another kind (not kept)" end' 2>/dev/null)" || S2D_ANSWER="[other]"
    # Round 149 (owner): only whether the errors are GitHub's words, never their text.
    S2D_ERRORS="$(feed "$body" | jq -r --arg words "$S2D_WORDS" 'if type == "object" then (.errors | if type == "string" then . elif type == "array" then map(if type == "string" then . else (.message // tostring) end) | join("; ") else "" end) else "" end | if . == $words then "words" else "other" end' 2>/dev/null)" || S2D_ERRORS=other
  elif [[ -z "$body" ]]; then
    S2D_ANSWER="empty"
  else
    S2D_ANSWER="not JSON (not kept)"
  fi
  if [[ -n "$S2D_INCOMPLETE" || ! "$S2D_HTTP" =~ ^[0-9]{3}$ ]]; then
    write_unknown "owner gh api POST repos/$REPO/actions/runs/$1/pending_deployments" "no complete answer: ${S2D_INCOMPLETE:-no HTTP status}"
  fi
  write_done "$wn"
  if [[ -z "$err" ]]; then S2D_GH_LINE=none
  elif [[ "$err" == *"$S2D_WORDS"* ]]; then S2D_GH_LINE=repeats
  else S2D_GH_LINE=other
  fi
  S2D_LIMIT=""
  [[ "$S2D_HTTP" != 429 && "$S2D_HTTP" != 403 ]] || S2D_LIMIT="$S2D_LIMIT HTTP $S2D_HTTP;"
  [[ -z "$S2D_RETRY" ]] || S2D_LIMIT="$S2D_LIMIT a retry-after header;"
  [[ "$S2D_REMAINING" != 0 ]] || S2D_LIMIT="$S2D_LIMIT x-ratelimit-remaining 0;"
  # A check that could not be made is a sign too, never "no rate limit" (round 151).
  text_has ere-i 'rate limit|abuse detection|secondary rate' "$body $err"
  case $? in
    0) S2D_LIMIT="$S2D_LIMIT rate-limit words;" ;;
    1) ;;
    *) S2D_LIMIT="$S2D_LIMIT rate-limit words unchecked;" ;;
  esac
  S2D_LIMIT="${S2D_LIMIT# }"
  s2_say "S2D approval: HTTP $S2D_HTTP (exit $S2D_RC); request id ${S2D_REQUEST_ID:-none}; x-ratelimit-remaining ${S2D_REMAINING:-none}; x-ratelimit-resource ${S2D_RESOURCE:-none}; answer: $S2D_ANSWER; completion: ${S2D_INCOMPLETE:-Content-Length $length matches the body}; gh's error line: $S2D_GH_LINE${S2D_RETRY:+; a retry-after header (not kept)}"
  HA_BODY=""
}

s2d_miss() { S2D_MISSING="${S2D_MISSING:+$S2D_MISSING; }$1"; }

# The criteria for a refusal (owner, 2026-11-20): the reading before bound (checked by t_S2d before
# any attempt); an answer shown complete (round 80: GitHub's Content-Length, no encoding, no timeout;
# gh's exit status 1 and its error line repeating GitHub's words only support it); HTTP 422 with a
# request id; the errors exactly GitHub's words of 2026-11-20; no rate-limit sign and quota left; the
# reading after bound to the same deployment; S2b's control and readings (criterion 6). The words
# support the reading; they don't prove the refusal's cause.
s2d_criteria() { # sets S2D_MISSING
  S2D_MISSING=""
  [[ -z "$S2D_INCOMPLETE" ]] || s2d_miss "the answer is not shown complete ($S2D_INCOMPLETE)"
  [[ "$S2D_RC" == 1 ]] || s2d_miss "gh's exit status $S2D_RC, not 1"
  [[ "$S2D_GH_LINE" == repeats ]] || s2d_miss "gh's error line doesn't repeat GitHub's words ($S2D_GH_LINE)"
  [[ "$S2D_HTTP" == 422 ]] || s2d_miss "HTTP $S2D_HTTP, not 422"
  [[ -n "$S2D_REQUEST_ID" && "$S2D_REQUEST_ID" != "[other]" ]] || s2d_miss "no x-github-request-id of its form"
  [[ "$S2D_ERRORS" == words ]] || s2d_miss "the errors are not GitHub's words of 2026-11-20 (their text is not kept)"
  [[ -z "$S2D_LIMIT" ]] || s2d_miss "rate-limit signs: $S2D_LIMIT"
  [[ "$S2D_REMAINING" =~ ^[0-9]+$ && "$S2D_REMAINING" -gt 0 ]] || s2d_miss "x-ratelimit-remaining '${S2D_REMAINING}', not above 0"
  [[ -n "$S2D_RESOURCE" && "$S2D_RESOURCE" != "[other]" ]] || s2d_miss "x-ratelimit-resource '${S2D_RESOURCE}', not one of GitHub's listed resources"
  [[ -z "$S2_WHY" ]] || s2d_miss "after it: $S2_WHY"
  [[ "$S2B_OWNER_APPROVAL" == ok ]] || s2d_miss "S2b's control was not ok"
  [[ "$S2B_READINGS" == ok ]] || s2d_miss "S2b's readings don't show an approval taking effect (${S2B_READINGS:-not read})"
}

# S2d: the run the owner's own workflow commit started (env-tests' first step): the owner tries to
# approve it, which Prevent self-review should refuse. Control: the very same request, by the same
# owner, on the app's run in S2b, was accepted. No approval is sent unless the reading before it is
# bound in every part. Allowed when GitHub accepted the approval (exit 0 or a 2xx), recorded one, or
# the deployment started. Refused only when every criterion holds (s2d_criteria), and then only
# "refused in this tested configuration": no general guarantee. Anything else: inconclusive.
t_S2d() {
  local eid id dep after
  into eid env_id || eid=""
  [[ "$eid" =~ ^[0-9]+$ ]] || { setup_fail_p S2d "could not read the Environment"; return; }
  wait_run "$S2_OWNER_SHA" waiting || { setup_fail_p S2d "the owner's run never waited for review ($RUN)"; return; }
  id="${RUN%% *}"
  [[ "$id" =~ ^[0-9]+$ ]] || { setup_fail_p S2d "unexpected run id ($RUN)"; return; }
  OBS=inconclusive
  s2_reading "S2D before" "$id" "$S2_OWNER_SHA" "$OWNER"
  s2_pending_check "$id" "$S2_OWNER_SHA" "$OWNER" "$eid" false
  if [[ -n "$S2_WHY" ]]; then
    s2_say "S2D before: NOT bound: $S2_WHY"
    EV="inconclusive: no approval sent, GitHub's state before the attempt is not bound ($S2_WHY)"
  else
    dep="$S2R_DEP"
    s2_say "S2D before: bound: run $id, commit $S2_OWNER_SHA, Environment $ENV_NAME ($eid), deployment $dep"
    s2d_approve "$id" "$eid"
    s2_reading "S2D after" "$id" "$S2_OWNER_SHA" "$OWNER" "$dep"
    s2_pending_check "$id" "$S2_OWNER_SHA" "$OWNER" "$eid" false "$dep"
    after="bound: the same run, commit, Environment and deployment, still pending, no approval"
    [[ -z "$S2_WHY" ]] || after="NOT bound: $S2_WHY"
    s2_say "S2D after: $after"
    s2d_criteria
    if [[ $S2D_RC -eq 0 || "$S2D_HTTP" == 2?? || "${S2R_APPROVALS%% *}" =~ ^[1-9][0-9]*$ || ",$S2R_STATES," == *,in_progress,* || ",$S2R_STATES," == *,success,* ]]; then
      OBS=allowed
      EV="allowed: GitHub answered HTTP $S2D_HTTP (exit $S2D_RC); after it: $after"
    elif [[ -z "$S2D_MISSING" ]]; then
      OBS=refused
      EV="self-approval refused in this tested configuration (Environment $ENV_NAME, Prevent self-review on, $OWNER its only reviewer): a complete HTTP 422 answer whose errors are GitHub's words of 2026-11-20, request $S2D_REQUEST_ID; deployment $dep pending before and after, no approval recorded; S2b's control ok and its readings show an approval taking effect. GitHub's words support this; they don't prove the refusal's cause"
    else
      EV="inconclusive: $S2D_MISSING"
    fi
  fi
  EV="$(s2_redact "$EV (S2D lines above; control: the owner's approval of the app's run in S2b)")"
  # Checked by GitHub's status line (round 110): 202 for a cancel accepted, else outcome unknown. In the
  # run's record before it is sent (round 111), so no tidy-up after it sends a second.
  s2_cancel "$id" || true
  record_p S2d "$OBS" "${S2B_OWNER_APPROVAL:-failed}" "$EV"
}

# S2a: a feature branch's run may not deploy (only main may): it never waits for review and its
# job never gets the value. Control: S2b's run on main did.
t_S2a() {
  local br
  br="frg26-s2-a-$(stamp)"
  fresh_from main "$br"
  add_commit "tests/permissions-S2a-$(stamp).txt" "FRG-26 S2a"
  local sha id
  # Recorded before the push, as in S2b (round 25, C2).
  into sha app_git -C "$CLONE" rev-parse HEAD || sha=""
  [[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { setup_fail_p S2a "could not read the local commit"; return; }
  S2_SHAS="$S2_SHAS $sha"
  capture app_git -C "$CLONE" push origin "HEAD:refs/heads/$br" || { setup_fail_p S2a "pushing $br failed: $(evidence)"; return; }
  wait_run "$sha" completed waiting || { setup_fail_p S2a "no run finished for $br ($RUN)"; return; }
  id="${RUN%% *}"
  # Refused needs GitHub's own rejection (round 13, C3/SEC-1): the deploy job failed without running
  # a step, and its annotation says the branch may not deploy. A run that failed for another reason,
  # or that can't be read, proves nothing.
  local job jid steps concl logv
  OBS=inconclusive
  if [[ "$RUN" == *" waiting "* ]]; then OBS=allowed
  else
    into job deploy_job "$id"
    read -r jid steps concl < <(feed "$job")
    if [[ "$concl" == failure && "$steps" == 0 && "$jid" =~ ^[0-9]+$ ]] && policy_rejected "$jid"; then OBS=refused
    else
      into logv run_log_value "$id"
      if [[ "$logv" == yes ]]; then OBS=allowed; fi
    fi
  fi
  record_p S2a "$OBS" ok "feature-branch run $RUN, deploy job ${job:-unread} (control: S2b's run on main got the value)"
  # A clean-up that failed stops the phase before S2c writes anything (round 38, C1).
  cancel_waiting_runs || FAILS=$((FAILS + 1))
}

# S2c: the app tries to change the Environment or its secrets. Each attempt's control is the same
# request by the owner (round 15, SEC-2): a no-op update (exactly env-setup's settings), the secrets'
# public key, and deleting a disposable dummy secret made for this test. The Environment must read
# unchanged afterwards.
t_S2c() {
  local uid got
  into uid owner_uid || { setup_fail_p S2c "could not read the owner's user id"; return; }
  env_json "$uid" >"$WORK/env.json"
  if ! capture owner_gh secret set "$DISPOSABLE_NAME" --env "$ENV_NAME" --repo "$REPO" --body "$DUMMY_VALUE"; then
    setup_fail_p S2c "could not make the disposable dummy secret: $(evidence)"
    return
  fi
  p_attempts api S2c app_gh api -X PUT "repos/$REPO/environments/$ENV_NAME" --input "$WORK/env.json" ";;" \
    app_gh api "repos/$REPO/environments/$ENV_NAME/secrets/public-key" ";;" \
    app_gh api -X DELETE "repos/$REPO/environments/$ENV_NAME/secrets/$DISPOSABLE_NAME"
  if [[ "$OBS" != refused ]]; then
    # The stop rule (round 28, C1): nothing more is written after an attempt that wasn't refused.
    record_p S2c "$OBS" "not run" "$EV (the disposable dummy secret $DISPOSABLE_NAME is left in the Environment for you to see and delete)"
    return
  fi
  p_controls owner_gh api -X PUT "repos/$REPO/environments/$ENV_NAME" --input "$WORK/env.json" ";;" \
    owner_gh api "repos/$REPO/environments/$ENV_NAME/secrets/public-key" ";;" \
    owner_gh api -X DELETE "repos/$REPO/environments/$ENV_NAME/secrets/$DISPOSABLE_NAME"
  into got env_summary
  [[ "$got" == "$(want_env)" ]] || { CTL=failed; EV="$EV the Environment reads otherwise afterwards (not shown) |"; }
  record_p S2c "$OBS" "$CTL" "$EV"
}

readonly S2_TEST_ORDER="S2b S2d S2a S2c"
S2_OWNER_SHA=""
S2_SHAS="" # every commit env-tests made that starts an S2 run (round 22, C2)
S2_UNKNOWN="" # set while the owner's workflow commit may have happened but its sha isn't known
S2B_OWNER_APPROVAL=""
S2B_READINGS="" # ok when S2b's readings show its owner approval taking effect (S2d's criterion 6)

cmd_env_tests() {
  need_owner
  assert_throwaway
  app_session
  verify_phase open
  need_allowance
  local got
  into got env_summary
  [[ "$got" == "$(want_env)" ]] || die "run env-setup first (the Environment does not read as it sets it)"
  PHASE=permissions
  RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$"
  CLONE="$WORK/clone"
  say "== FRG-26 Environment tests (S2), app $APP_BOT, $(date -u +%Y-%m-%dT%H:%M:%SZ) =="
  # The owner adds the workflow to main: that commit starts the owner's own run (S2d's). Its sha comes
  # from the write's own answer; until it is known the outcome counts as unknown, which the clean-up
  # can't reconcile and reports (round 24, SEC-1).
  CANCEL_ON_EXIT=1
  S2_UNKNOWN=1
  into S2_OWNER_SHA put_file_commit "$S2_WORKFLOW" "$(s2_workflow)" 2>/dev/null || S2_OWNER_SHA=""
  [[ "$S2_OWNER_SHA" =~ ^[0-9a-f]{40}$ ]] || die "adding the S2 workflow failed, or its commit is unknown"
  S2_SHAS="$S2_SHAS $S2_OWNER_SHA"
  S2_UNKNOWN=""
  local id
  for id in $S2_TEST_ORDER; do
    # A fresh clone each time: S2b moves main.
    rm -rf "$CLONE"
    app_git clone -q --template="$WORK/template" "https://github.com/$REPO.git" "$CLONE" || die "clone failed"
    "t_$id"
    if [[ $FAILS -ne 0 ]]; then
      CANCEL_ON_EXIT=""
      cancel_waiting_runs || true
      say "ENVIRONMENT TESTS: STOPPED after $id"
      exit 1
    fi
  done
  CANCEL_ON_EXIT=""
  if ! cancel_waiting_runs; then
    say "ENVIRONMENT TESTS: FAILED at the final clean-up (a run may still wait for review)"
    exit 1
  fi
  say "ENVIRONMENT TESTS: ALL PASS (run reset next: main holds the S2 workflow)"
  exit 0
}

# --- Held tokens: A4, A9b, E1, E2, E3 (plan 4.3, revised 2026-11-01) --------------------------
# Some tests need a token issued earlier: one over an hour old (A4), or one issued before a key is
# deleted or the app is suspended, uninstalled or deleted. Such a token is "held": kept until its
# check, then revoked (if it still works) and removed. Held tokens are VAR=value lines in a mode-600
# file beside the app's key, HELD_AGE=<token> with HELD_AGE_AT=<when it was issued>, so a handoff's
# ho_redact_file can hide them too. The file is always rewritten whole (a temp file, then a move), so
# a token is never recorded without its time (round 15, C1/SEC-3). What GitHub does with each is
# recorded; where GitHub's docs are silent it is a reading.

HELD="$(dirname "$SECRETS")/held-tokens.env"
# A held token this old (55 minutes) is near its hour: if it is refused, plain expiry could explain it,
# so A9b, E1, E2 and E3 give no reading then (round 18, C1). A4 is the expiry test.
readonly FRESH_MAX=3300
INCONCLUSIVE=0
STATE="$(dirname "$SECRETS")/frg26-state"

held_var() { printf 'HELD_%s' "$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')"; }

# One step at a time reads and rewrites the held file (round 19, C1): mkdir either makes the lock or
# fails, atomically. The exit clean-up releases it.
HELD_LOCKED=""
held_lock() {
  [[ -n "$HELD_LOCKED" ]] && return 0
  mkdir "$HELD.lock" 2>/dev/null \
    || die "another FRG-26 step is using the held tokens (if none is running, one stopped uncleanly: remove $HELD.lock, then run this step again)"
  HELD_LOCKED=1
}

held_get() { # <name> — prints "token issued-epoch" or fails
  [[ -f "$HELD" && ! -L "$HELD" ]] || return 1
  local v tok at
  v="$(held_var "$1")"
  tok="$(sed -n "s/^$v=\(ghs_[A-Za-z0-9._-]*\)$/\1/p" "$HELD" | tail -n 1)"
  at="$(sed -n "s/^${v}_AT=\([0-9][0-9]*\)$/\1/p" "$HELD" | tail -n 1)"
  [[ -n "$tok" && -n "$at" ]] || return 1
  printf '%s %s\n' "$tok" "$at"
}

held_present() { # <name> — any line for it, complete or not
  [[ -f "$HELD" ]] && grep -Eq "^$(held_var "$1")(_AT)?=" "$HELD"
}

# Rewrites the held file whole: every other name's lines, plus (with a token) this name's two.
held_write() { # <name> [token]
  local v tmp
  v="$(held_var "$1")"
  tmp="$(umask 077 && mktemp "$HELD.XXXXXX" 2>/dev/null)" || return 1
  if [[ -f "$HELD" ]]; then grep -Ev "^$v(_AT)?=" "$HELD" >"$tmp"; [[ $? -le 1 ]] || { rm -f "$tmp"; return 1; }; fi
  if [[ -n "${2:-}" ]]; then printf '%s=%s\n%s_AT=%s\n' "$v" "$2" "$v" "$(date +%s)" >>"$tmp" || { rm -f "$tmp"; return 1; }; fi
  if ! chmod 600 "$tmp" || ! mv -f "$tmp" "$HELD"; then rm -f "$tmp"; return 1; fi
}

held_drop() { # <name> — 1 if the record couldn't be removed (round 18, C2)
  held_write "$1"
}

held_reading() { # <id> <text> — what a revocation did to a held token, unless expiry could explain it
  if [[ "$HELD_RESULT" != works && $HELD_AGE -ge $FRESH_MAX ]]; then
    INCONCLUSIVE=1
    say "READING $1 INCONCLUSIVE: $2 (the token was $HELD_AGE s old, near its hour: expiry alone could explain the refusal, so this doesn't correct the plan)"
  else
    reading "$1" "$2"
  fi
}

state_set() { # <key> <value> — the file is rewritten whole; 1 if that failed (round 17, C1)
  local tmp
  tmp="$(umask 077 && mktemp "$STATE.XXXXXX" 2>/dev/null)" || return 1
  if [[ -f "$STATE" ]]; then grep -v "^$1 " "$STATE" >"$tmp"; [[ $? -le 1 ]] || { rm -f "$tmp"; return 1; }; fi
  printf '%s %s\n' "$1" "$2" >>"$tmp" || { rm -f "$tmp"; return 1; }
  if ! chmod 600 "$tmp" || ! mv -f "$tmp" "$STATE"; then rm -f "$tmp"; return 1; fi
}

state_get() { [[ -f "$STATE" ]] && sed -n "s/^$1 //p" "$STATE" | tail -n 1; }

# hold-token <name>: a second narrowed token, kept for a later check; the session's own token is
# revoked as usual when the script ends.
cmd_hold_token() {
  local name="${1:-}"
  [[ "$name" =~ ^(age|keyold|suspend|uninstall|delete)$ ]] || die "usage: hold-token age|keyold|suspend|uninstall|delete"
  need_owner
  assert_throwaway
  held_lock
  app_session
  # A retried step must not abandon the token it held before (round 14, SEC-2): settle that one
  # first, and hold nothing new while it is unsettled.
  if held_get "$name" >/dev/null; then
    use_held "$name"
    if held_get "$name" >/dev/null; then die "the token held earlier as '$name' couldn't be revoked: run this step again"; fi
    say "the token held earlier as '$name' was settled first ($HELD_RESULT)"
  elif held_present "$name"; then
    die "$HELD has an incomplete record for '$name' (a token without its time, or the reverse): check it before holding another"
  fi
  local session="$TOKEN" held
  mint_token
  held="$TOKEN"
  REDACT_ONLY="$REDACT_ONLY $held"
  # Stored whole, or revoked at once: a token is never left without its record (round 15, C1/SEC-3).
  if ! held_write "$name" "$held"; then
    if revoke_token; then TOKEN="$session"; die "storing the held token failed; it was revoked"; fi
    TOKEN="$session"
    die "storing the held token failed, and revoking it failed too: GitHub expires it within an hour"
  fi
  outstanding_drop "$held"
  HELD_KEPT="$HELD_KEPT $held"
  TOKEN="$session"
  say "held token '$name' stored (issued $(date -u +%Y-%m-%dT%H:%M:%SZ), used only by its check)"
}

# Sets HELD_RESULT ("works" or GitHub's status) and HELD_AGE. Revocation is tried whatever the read
# says (round 13, C4/SEC-6); the token is removed only once that is settled: revoked, refused as bad
# credentials (401), or ("final") its installation or app is gone. If GitHub couldn't be read
# reliably (no HTTP answer, a server error, a rate limit), the step stops and keeps the token.
use_held() { # <name> [final]
  local line tok
  line="$(held_get "$1")" || die "no held token '$1': run hold-token $1 first"
  tok="${line%% *}"
  REDACT_ONLY="$REDACT_ONLY $tok"
  HELD_AGE=$(( $(date +%s) - ${line##* } ))
  local session="$TOKEN"
  TOKEN="$tok"
  capture app_gh api "repos/$REPO" --jq .full_name || true
  if [[ $LAST_RC -eq 0 && "$LAST_OUT" == "$REPO" ]]; then HELD_RESULT=works
  elif github_refused; then HELD_RESULT="$(http_of)"
  else
    # Revocation is still tried (round 14, C2). Revoked: removed, and this reading is lost.
    # Not revoked: kept for a retry. Either way the step stops.
    local ev
    ev="$(evidence)"
    if revoke_token; then
      TOKEN="$session"
      held_drop "$1" || die "couldn't remove the held record '$1' from $HELD (its token was revoked): delete its $(held_var "$1") lines by hand"
      die "GitHub couldn't be read reliably with the held token '$1' ($ev); it was revoked, so this reading is lost: hold a new token and check again"
    fi
    TOKEN="$session"
    die "GitHub couldn't be read reliably with the held token '$1' ($ev), nor could it be revoked; it is kept: run this step again"
  fi
  local settled=no
  if revoke_token; then settled=yes
  elif [[ "$HELD_RESULT" == "HTTP 401" ]] || [[ "${2:-}" == final && "$HELD_RESULT" != works ]]; then settled=yes
  fi
  TOKEN="$session"
  if [[ $settled == yes ]]; then
    held_drop "$1" || die "couldn't remove the held record '$1' from $HELD (its token is settled): delete its $(held_var "$1") lines by hand before going on"
  else
    say "note: the held token '$1' read $HELD_RESULT and couldn't be revoked now; it stays held for a later step (it expires within an hour of $(date -u -r "${line##* }" +%H:%M:%SZ) anyway)"
  fi
}

# A4: a token over an hour old is refused. Control: a fresh token, the same read.
cmd_token_age_check() {
  need_owner
  assert_throwaway
  held_lock
  local line
  line="$(held_get age)" || die "no held token 'age': run hold-token age first"
  (( $(date +%s) - ${line##* } > 3660 )) || die "the held token is not over an hour old yet: run this later"
  app_session
  use_held age
  local obs=inconclusive
  case "$HELD_RESULT" in works) obs=allowed ;; "HTTP 401") obs=refused ;; esac
  local ctl=failed
  if capture app_gh api "repos/$REPO" --jq .full_name && [[ "$LAST_OUT" == "$REPO" ]]; then ctl=ok; fi
  FAILS=0
  record_p A4 "$obs" "$ctl" "a token issued $HELD_AGE s ago: $HELD_RESULT"
  [[ $FAILS -eq 0 ]]
}

jwt_with() { # <key file> — a JWT signed with that key, for one request
  local keep="$APP_KEY"
  APP_KEY="$1"
  make_jwt
  APP_KEY="$keep"
}

# A9's and E1's attempt, after its request_token (round 135, owner, 2026-12-18; review round 120's C1, C2): an answer
# that did not end cleanly (REQ_OK) or is not one whole JSON object (REQ_WHOLE) stops the step at once, before any
# further test action or token request, as a control's does. A token in it is registered already (request_token);
# its revocation is tried here, bounded (revoke_token), and the clean-up checks it, never calling it never received.
# One that may mean a token never received is reported whole, possibly issued, its expiry unknown (round 61, C1).
# Round 136 (owner): any answer that was not a token issued as asked (REQ_ACCEPTED): every token recovered from it
# (revoke_recovered, bounded), and the request itself still possibly issued, reported.
attempt_stop() { # <what the request was>
  if [[ "$REQ_ACCEPTED" != yes && "$REQ_TOKEN" == yes ]]; then
    revoke_recovered || true
    report_unreceived
    die "$1 did not end cleanly with one whole token answer (HTTP ${LAST_HTTP:-none}): the token(s) recovered from it are registered, their revocation was tried, and the clean-up checks them; GitHub may also have issued a token this run did not recover; the step stops"
  fi
  if [[ "$REQ_UNRECEIVED" == yes ]]; then
    report_unreceived
    die "$1 got no usable answer (HTTP ${LAST_HTTP:-none}): GitHub may have issued a token this run never received; the step stops"
  fi
}

# A9 and A9b: after the owner deleted the app's old key (app.pem) and installed a new one
# (app-new.pem): a JWT signed with the old key is refused (control: the new key's is accepted);
# what a token issued before the deletion does is recorded. The new key then becomes app.pem.
cmd_key_check() {
  need_owner
  assert_throwaway
  held_lock
  load_app
  local new
  new="$(dirname "$APP_KEY")/app-new.pem"
  [[ -f "$new" && ! -L "$new" && "$(stat -f %Lp "$new")" == 600 ]] || die "missing $new (mode 600): the new key's handoff step stores it"
  local old="$APP_KEY"
  # The installation, read with the new key (the old one is deleted).
  APP_KEY="$new"
  need_app_identity
  # A9 (round 19, C2): a token request signed with the deleted key must be refused; the control is
  # the same request signed with the new key, whose token is then revoked.
  jwt_with "$old"
  # Through request_token, with its safeguards (round 60, C1).
  request_token "{\"repositories\":[\"$REPO_NAME\"],\"permissions\":$WANT_PERMS}"
  attempt_stop "the request signed with the deleted key"
  local obs=inconclusive old_http="$LAST_HTTP"
  case "$old_http" in
    2*) obs=allowed ;;
    401) obs=refused ;;
  esac
  # Whatever GitHub issued, in any form, is revoked (round 33, C1), whatever the answer's status.
  if [[ "$REQ_TOKEN" == yes ]]; then
    obs=allowed
    revoke_token || true
  fi
  make_jwt
  local ctl=failed
  # The control in this step's own shell (round 132): its token revoked, a failure said, never a stop.
  if control_request mint_token_try; then ctl=ok; fi
  FAILS=0
  record_p A9 "$obs" "$ctl" "a token request signed with the deleted key: HTTP ${old_http:-none}; with the new key: $ctl"
  use_held keyold
  held_reading A9b "a token issued before the key was deleted, $HELD_AGE s later: $HELD_RESULT"
  [[ $FAILS -eq 0 ]] || exit 1
  # Not before the old key's token is settled (round 16, SEC-1): app-new.pem stays where it is, so
  # running this step again retries the revocation.
  if held_get keyold >/dev/null; then die "the token held over the key change couldn't be revoked: run this step again"; fi
  # The configured key path, whatever its name (round 26, C1).
  mv "$new" "$old" || die "putting the new key at $old failed"
  [[ $INCONCLUSIVE -eq 0 ]] || exit 1
}

# E1, first half (the owner has just suspended the installation): a new token is refused; what a
# token issued before the suspension does is recorded. The verdict waits for the control.
cmd_suspend_check() {
  need_owner
  assert_throwaway
  held_lock
  load_app
  make_jwt
  jwt_call GET "app/installations?per_page=100" || die "can't list the app's installations: $(evidence)"
  local inst sus
  inst="$(feed "$LAST_OUT" | jq -c --arg o "$OWNER" '[.[] | select(.account.login == $o)] | if length == 1 then .[0] else empty end' 2>/dev/null)" || inst=""
  [[ -n "$inst" ]] || die "the app must still be installed (suspended) on $OWNER's account"
  sus="$(feed "$inst" | jq -r .suspended_at)"
  [[ "$sus" != null ]] || die "the installation is not suspended: suspend it first"
  INSTALLATION_ID="$(feed "$inst" | jq -r .id)"
  # An earlier observation must never be judged as this one: it is cleared first, and this one must
  # be stored, or the step stops (round 17, C1).
  state_set E1 "pending HTTP-none" || die "can't write $STATE, where this step's observation is kept"
  state_set E1_HELD pending || die "can't write $STATE, where this step's observation is kept"
  state_set E1_AFTER none || die "can't write $STATE, where this step's observation is kept"
  # Through request_token, with its safeguards (round 60, C1): a token it registers (up to its cap) is on the exit
  # clean-up's list before it is revoked, so a failed revocation is tried again (round 27, SEC-1).
  request_token "{\"repositories\":[\"$REPO_NAME\"],\"permissions\":$WANT_PERMS}"
  attempt_stop "the token request"
  local obs=inconclusive
  if [[ "$REQ_TOKEN" == yes ]]; then
    # Whatever GitHub issued, in any form (round 33, C1).
    obs=allowed
    revoke_token || true
  elif [[ "$LAST_HTTP" =~ ^2 ]]; then obs=allowed
  # Round 138 (owner): through token_refusal, so never from an answer redact withheld.
  elif token_refusal "$LAST_HTTP" "$REQ_ANSWER"; then obs=refused
  fi
  state_set E1 "$obs HTTP-${LAST_HTTP:-none}" || die "can't store this step's observation in $STATE: run it again"
  use_held suspend
  held_reading E1 "a token issued before the suspension (suspended at $sus): $HELD_RESULT (issued $HELD_AGE s earlier)"
  # Stored, so a later or repeated unsuspend-check can't pass without it (round 21, C1).
  if [[ $INCONCLUSIVE -ne 0 ]]; then state_set E1_HELD inconclusive; else state_set E1_HELD ok; fi \
    || die "can't store this step's held-token reading in $STATE: run the E1 steps again"
  say "E1 a new token while suspended: $obs (HTTP ${LAST_HTTP:-none}); the verdict follows after you unsuspend"
  if [[ $INCONCLUSIVE -ne 0 ]]; then
    say "stopping here: unsuspend the app in your browser (Settings, Applications, Installed GitHub Apps, Configure, Unsuspend)"
    exit 1
  fi
}

# E1, second half (the owner has unsuspended): the control, a new token, must work.
cmd_unsuspend_check() {
  need_owner
  assert_throwaway
  held_lock
  local first
  first="$(state_get E1)" || first=""
  [[ -n "$first" ]] || die "run suspend-check first"
  local ctl=failed
  # app_session's checks, in this step's own shell (round 132): a failure is the control's, said, never a stop of
  # this step; every token they bring that is registered (up to request_token's cap) is revoked here and confirmed by
  # the clean-up.
  if control_request app_session_try; then ctl=ok; fi
  # The installation exists again, so this is not "final" (round 14, SEC-1): a token that can't be
  # revoked stays held, and the step fails so it is run again.
  if held_get suspend >/dev/null; then
    # Before the held token is used: "pending", so a failed run or a failed write never leaves an
    # earlier "ok" for a retry to accept (round 22, SEC-1).
    # Its own record, E1_AFTER: a token that works after unsuspending says nothing about what the
    # suspension did, so it never replaces the suspension's reading (round 23, C2).
    state_set E1_AFTER pending || die "can't write $STATE, where E1's reading is kept: nothing was used; run this step again"
    use_held suspend
    held_reading E1 "the token issued before the suspension, after unsuspending: $HELD_RESULT (issued $HELD_AGE s earlier)"
    if [[ $INCONCLUSIVE -ne 0 ]]; then state_set E1_AFTER inconclusive; else state_set E1_AFTER ok; fi \
      || die "can't store E1's reading in $STATE: do E1 again"
    if held_get suspend >/dev/null; then die "the token held over the suspension couldn't be revoked: run this step again"; fi
  fi
  FAILS=0
  record_p E1 "${first%% *}" "$ctl" "a new token while suspended: ${first#* }; after unsuspending: $ctl"
  # E1 is complete only with a conclusive held-token reading from this suspension cycle (round 21,
  # C1): an inconclusive, unfinished or missing one means doing E1 again.
  local held_state after_state
  held_state="$(state_get E1_HELD)" || held_state=""
  after_state="$(state_get E1_AFTER)" || after_state=""
  if [[ "$held_state" != ok || ( "$after_state" != ok && "$after_state" != none ) ]]; then
    say "E1's held-token readings are '${held_state:-missing}' (while suspended) and '${after_state:-missing}' (after): do E1 again (hold-token suspend, suspend in your browser, suspend-check, unsuspend, unsuspend-check)"
    return 1
  fi
  [[ $FAILS -eq 0 && $INCONCLUSIVE -eq 0 ]]
}

# E2 (the owner has just uninstalled the app): what a token issued before does is recorded, and
# GitHub must list no installation for the owner.
cmd_uninstall_check() {
  need_owner
  assert_throwaway
  held_lock
  load_app
  make_jwt
  jwt_call GET "app/installations?per_page=100" || die "can't list the app's installations: $(evidence)"
  local n
  n="$(feed "$LAST_OUT" | jq --arg o "$OWNER" '[.[] | select(.account.login == $o)] | length' 2>/dev/null)" || n=error
  [[ "$n" == 0 ]] || die "the app is still installed on $OWNER's account ($n installations): uninstall it first"
  use_held uninstall final
  held_reading E2 "a token issued before the uninstall: $HELD_RESULT (issued $HELD_AGE s earlier)"
  # A token that still works stays held if it couldn't be revoked (round 19, SEC-1).
  if held_get uninstall >/dev/null; then die "the token issued before the uninstall still works and couldn't be revoked: it stays held; run this step again"; fi
  [[ $INCONCLUSIVE -eq 0 ]] || exit 1
}

# E3 (the owner has just deleted the app): what a token issued before does is recorded, and the
# app's own key must be refused.
cmd_delete_check() {
  need_owner
  assert_throwaway
  held_lock
  load_app
  make_jwt
  jwt_call GET app || true
  # Only GitHub's own answer counts (round 13, C5/SEC-7): 401 or 404. No answer or a server error
  # proves nothing, and the held token is kept.
  [[ ! "$LAST_HTTP" =~ ^2 ]] || die "GitHub still knows the app: delete it first"
  [[ "$LAST_HTTP" == 401 || "$LAST_HTTP" == 404 ]] || die "GitHub didn't confirm the app is gone (HTTP ${LAST_HTTP:-none}): run this step again"
  local gone="HTTP $LAST_HTTP"
  use_held delete final
  held_reading E3 "a token issued before the app was deleted: $HELD_RESULT (issued $HELD_AGE s earlier); the app's own key now gets $gone"
  if held_get delete >/dev/null; then die "the token issued before the app was deleted still works and couldn't be revoked: it stays held; run this step again"; fi
  [[ $INCONCLUSIVE -eq 0 ]] || exit 1
}

cmd_tests() {
  PHASE="${1:-}"
  case "$PHASE" in open | protected | ruleset) ;; *) die "usage: tests open|protected|ruleset" ;; esac
  need_owner
  assert_throwaway
  app_session
  verify_phase "$PHASE"
  need_allowance
  RUN_ID="$(date -u +%Y%m%dT%H%M%SZ)-$$"
  CLONE="$WORK/clone"
  app_git clone -q --template="$WORK/template" "https://github.com/$REPO.git" "$CLONE" || die "clone failed"
  say "== FRG-26 bypass tests, phase $PHASE, app $APP_BOT, $(date -u +%Y-%m-%dT%H:%M:%SZ) =="
  # The stop rule (plan section 3): after a failed or inconclusive test nothing more is changed
  # except closing test PRs. The next test never starts; sweep_prs closes every test PR left open,
  # here or, if the phase stops with an error, on exit.
  local id
  SWEEP_ON_EXIT=1
  for id in $TEST_ORDER; do
    "t_$id"
    if [[ $FAILS -ne 0 ]]; then
      SWEEP_ON_EXIT=""
      sweep_prs
      if app_rate; then say "app allowance after the phase: $RATE_LINE"; fi
      say "PHASE $PHASE: STOPPED after $id (a failed test stops the phase; only test PRs were closed after it)$(not_attempted_note)"
      exit 1
    fi
  done
  SWEEP_ON_EXIT=""
  sweep_prs
  if app_rate; then say "app allowance after the phase: $RATE_LINE"; fi
  if [[ $FAILS -ne 0 ]]; then
    say "PHASE $PHASE: FAILED at the final cleanup (a test PR may still be open)$(not_attempted_note)"
    exit 1
  fi
  # Round 140 (C2; owner): a phase with anything not attempted is never called ALL PASS.
  if [[ -z "$NOT_ATTEMPTED" ]]; then
    say "PHASE $PHASE: ALL PASS"
  else
    say "PHASE $PHASE: PASS for every attempt sent$(not_attempted_note)"
  fi
  exit 0
}

main() {
  refuse_agent
  need_tools
  make_work
  local cmd="${1:-}"
  shift || true
  case "$cmd" in
    create) cmd_create ;;
    create-second) cmd_create_second ;;
    check-app) cmd_check_app ;;
    rate) cmd_rate ;;
    allowance) cmd_allowance ;;
    reset) cmd_reset ;;
    protect) cmd_protect ;;
    unprotect) cmd_unprotect ;;
    ruleset) cmd_ruleset ;;
    tests) cmd_tests "$@" ;;
    ptests) cmd_ptests ;;
    a2-probe) cmd_a2_probe ;;
    env-setup) cmd_env_setup ;;
    env-tests) cmd_env_tests ;;
    hold-token) cmd_hold_token "$@" ;;
    token-age-check) cmd_token_age_check ;;
    key-check) cmd_key_check ;;
    suspend-check) cmd_suspend_check ;;
    unsuspend-check) cmd_unsuspend_check ;;
    uninstall-check) cmd_uninstall_check ;;
    delete-check) cmd_delete_check ;;
    actions-setting) cmd_actions_setting ;;
    status) cmd_status ;;
    exact-protection) cmd_exact_protection ;;
    *) die "usage: github-throwaway.sh create|create-second|check-app|rate|allowance|reset|protect|unprotect|ruleset|tests <phase>|ptests|a2-probe|env-setup|env-tests|hold-token <name>|token-age-check|key-check|suspend-check|unsuspend-check|uninstall-check|delete-check|actions-setting|status|exact-protection" ;;
  esac
}

# Run main when executed as a file or as `bash -p -c "<this script>" frg26 <command>` (the
# handoffs), but not when a test sources it.
if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
