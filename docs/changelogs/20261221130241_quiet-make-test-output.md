# Quiet make test output

## Participants

Andrei Makarov (@amkisko)

## Decisions

Hide release-report and gem-build chatter from the default RSpec progress stream. Summarize a successful `make mutate` run by killed and survived counts. Leave the raw Polyrun JSON on the direct mutation command.

## Effects

A focused release-metrics spec run no longer reprints the same archive report, temporary record paths or expected refusal text between examples. `make mutate` reports 20 killed and 0 survived without embedding each child property envelope.

