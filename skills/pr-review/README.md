# PR review: what the gate labels mean

`/sge:pr-review` moves three labels on a pull request, and only through `pr-labels.sh`. This page
is for anyone deciding whether a PR is free to merge.

## Lifecycle

| Step | Label on the PR | What it means | Merge? |
|---|---|---|---|
| Dispatched | none yet, for a few seconds | The review has started and is checking that it should run at all | Wait |
| Claimed | `pr-reviewing` | A review is in progress. The claim comment names the reviewer | **No** |
| Passed | `pr-reviewed` | The review approved the current head | Yes, once CI is green |
| Findings | `changes-requested` | The review found something that must be fixed first | No |
| Released | none from this review (an earlier `changes-requested` stays) | The review stopped without a verdict (a time limit, a missing tool) | No: it needs a review |
| Merged | whatever it carried | Nothing more happens | - |

A PR is ready to merge only when **all** of these hold:

- `pr-reviewed` is on and `pr-reviewing` is off;
- `changes-requested` is off;
- CI is green on the current head;
- the review is APPROVED on the current head, not an earlier commit.

No label is not the same as free to merge. A review claims the PR as its first write, within
seconds of being dispatched (sge#3846), but for those seconds the PR carries no label. If you have
just asked for a review, wait for `pr-reviewing` to appear and then for it to go.

A hold label (`hold`, `do-not-merge`, `needs-human`, `blocked`) stops the merge whatever the review
says. Under `hold` a clean review may still show `pr-reviewed`; a person removes the hold.

## What the review writes on the PR

**The claim comment**, posted with `pr-reviewing` and removed when the review ends:

> Review in progress by `<reviewer>`. Do not merge while `pr-reviewing` is on. Ready to merge only
> when `pr-reviewed` is on, `changes-requested` is off, CI is green and the review is APPROVED on
> the current head.

The fenced `sge-claim-metadata` block above that text is for other agents: owner, time and how long
the claim lasts.

**The verdict**, whose last line before the `sge-verdict` block states the label outcome
(`rl_label_outcome_line` in `review-lib.sh` prints it):

| Outcome | Line |
|---|---|
| Passed | **Label outcome:** `pr-reviewed` set. |
| Findings | **Label outcome:** `changes-requested` set; `pr-reviewed` is off. |
| Stopped early | **Label outcome:** released with no verdict; this review set no gate label (an earlier `changes-requested` stays). |
| Passed under `hold` | **Label outcome:** review passed, held for a person; nothing merges while `hold` is on. |
| Advisory review | **Label outcome:** no label change (advisory review). |
| Shadow review | **Label outcome:** `agent-reviewed` set, never `pr-reviewed` (shadow review). |
| Controller-deferred review | **Label outcome:** no label change by this review; the review controller decides. |

Under the deferred gate (`SGE_REVIEW_DEFER_GATE=1`, [`references/deferred-gate.md`](references/deferred-gate.md))
the review moves no label and the controller owns the claim, so the last row applies to every verdict.

The verdict is posted just before the label changes. If the label step then refuses, the review
posts one more comment with the corrected line.

Rules and commands: [`references/gate-and-termination.md`](references/gate-and-termination.md).
