### Controller-deferred gate (independent authority)

When the daemon injects `SGE_REVIEW_DEFER_GATE=1`, perform a fresh **full** review:
no same-head reassertion, delta, Phase-5 pass-through, inline fixes or mechanical
approval. Record the exact reviewed base SHA as `base_commit:`. Post the complete
structured verdict via `rl_post_verdict` with event **COMMENT**, preserving
`mode: full` (this is neither shadow nor advisory). Do not formally approve or
add `pr-reviewed`. After posting and verifying PASS, call `pr-labels.sh pass`
with `--expect-head` and **without** `--auto-merge`: it runs all existing guards,
records a pinned validation receipt, and defers the label transition. Stop after
that successful validation; the controller checks current head/base, reviewer
identity and technical gates before its formal approval and normal admission.
FAIL still follows the existing failure gate. Do not request provider reviews.


The daemon also sends `--advisory` and `SGE_REVIEW_ADVISORY=1` as a compatibility
backstop: an older installed skill cannot publish a gate label or formal
approval. Only this deferred protocol recognises the injected defer flag,
selects full/no-fix mode, posts COMMENT and runs the validation-only pass path.
The existing advisory guard is relaxed solely for that no-label deferred path;
normal advisory and shadow dispatches keep their existing restrictions.
