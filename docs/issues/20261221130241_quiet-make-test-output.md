# Quiet make test output

## Participants

Andrei Makarov (@amkisko)

## Decisions

Keep release-metric reports on the release command. Keep the full Polyrun mutation JSON on the direct `polyrun mutate` command. `make test` and `make mutate` keep the pass/fail signal and the mutation counts.

Release metric specs still assert printed limits and growth text. Those examples capture the stream. Other examples in that file discard command output unless `SPEC_VERBOSE=1`.

## Effects

Before the change, `bin/rspec spec/release_metrics_spec.rb --format progress --no-color` printed 393 stdout lines and 12 stderr lines, including repeated gem-size reports, temporary `Recorded` paths, gem-build banners and expected refusal messages. After the change the same command printed the progress summary only: 27 examples, 0 failures.

`make mutate` previously printed the full mutation JSON, including each child property report. It now prints `history mutate: 20 killed, 0 survived` after a successful run and still fails the command when a mutation survives or the run is incomplete.

`make test` then passed lint, both property runs, mutation detection and parallel RSpec. The progress stream no longer mixed release reports or expected refusal messages into the example dots.

## Next

Property runs still print one JSON envelope each. Parallel RSpec still prints shard progress lines from Polyrun.

