# Translation, trigger and revision fixes

## Participants

Andrei Makarov (@amkisko)

## Decisions

Retain the observed redo suffix on adjacent moves under RFC-0008. Apply destination keys consistently to translation and revision lookups. Test generated PostgreSQL migrations through installation, writes and removal.

## Effects

Translated searches intersect existing relation filters. Translation events read the mapped locale. Invalid default copies abort source creation. The current column mapping determines uniqueness validation after repeated model setup.

Revision navigation shares suffixes across moves. Redo checks the selected target before saving. A subsequent edit checks the entire retained branch. The previous quadratic transfer estimate for repeated undo in the branch pressure note applies to the earlier implementation.

New trigger migrations use the generated destination names. Revision triggers run after an update and write the old row. Review existing installations separately. This draft supersedes earlier package and test counts for the working tree.

## Next

Keep application locking for live edits. Review generated SQL and deploy a replacement migration where appropriate. No historical data was changed.

## Source

- docs/issues/20261219103324_translation-trigger-and-navigation.md
- rfcs/0008-revision-branch-edits.md
- CHANGELOG.md section 2.2.0
