<!-- pray:0 ignore-comments -->

# Agent context

Do not edit managed blocks in `AGENTS.md` or provisioned files under `.agents/`.
To change shared guidance, update `Prayfile` and run `pray install`.

<!-- pray:ae5d334a -->
## Shared instructions
<!-- pray:ae5d334a -->

<!-- pray:9068e4a2 -->
- Trace the affected path through callers, implementation, tests and contract documentation before changing code.
- Identify the cause before proposing a fix. Preserve the failing scenario. Do not weaken tests, fixtures or coverage requirements to hide a failure.
- Before a fix or refactor, prove the failure or current contract with a test. Prefer extending a representative test when coverage is missing. Add a new case if needed. Rerun the same test after the change, then run focused and broader checks. Require before-and-after evidence for behavior changes.
- Test executable logic and user-visible behavior. Tests should contribute to coverage. Avoid duplicate tests and implementation details. Check file or page content and ordering only when the output itself is the contract.
- Keep implementation details out of UI text. Use clear, positive names and only common abbreviations.
- Prefer files of about 150 lines or fewer when cohesive. Split only to clarify responsibilities or simplify reading and review.
- Use comments for non-obvious intent, constraints, invariants, concurrency or external contracts.
- In pull requests, explain the problem, impact, approach, context, test coverage and checks. For non-trivial changes, include reproduction steps or a changelog entry with intent.
- Follow `docs-conventions` for timestamped records. Report completed actions only from observed evidence. List exact validation commands and results.
- Ignore style differences unless they affect correctness, operation, maintenance or auditability under realistic load.
- Prefer sibling files and executable checks over shared defaults. Preserve mixed conventions until a path boundary explains them.
- Fix the cause of a race. A retry can conceal it. Do not change production design solely for test access.
- If process state and local caches are cleared, name what to rebuild and from which durable source.
- Run side effects from a cursor over committed state, outside the write. Compute at write time when a read cannot paginate.
- On a storage or network hot path, name the expensive operation and compare costs against the budget before and after.
- When a published number, identifier or contract field changes, update dependents or mark them stale. For identifier shape changes, check path helpers that take a string ID as well as a record.
<!-- pray:9068e4a2 -->

<!-- pray:781b7711 -->
## Credentials and Secrets

- Prefer a secret store or OS credential helper over embedding live secrets in config files, scripts, or documentation. Named managers (for example 1Password, Bitwarden, KeePassXC) are fine; the requirement is isolation, not a specific vendor.
- Config and project files may hold references (vault paths, item ids, redacted fingerprints). They must not hold live tokens, API keys, passwords, or client secrets. The same prohibition applies to skill files, prompt templates, and MCP environment settings.
- Do not pass secrets on command lines or in other process-visible arguments. Prefer secret-store lookup, short-lived credentials, or stdin/file descriptors that do not persist in shell history.
- Do not commit secrets, paste them into issues or pull requests, or write them to logs. Rotate anything that may have been exposed.
- if a live secret, credential, or confidential trace appears in this session, treat it as a security event: tell the person, do not quote the value, and do not send it to another third party; the inference provider already saw what reached this session

## Tracking and identification

- A redacted fingerprint above is a hash of a secret for config references. A device fingerprint is fields that combine to identify a person or device across sessions or observers.
- Identifiers, IP addresses, device marks, and combined attributes are personal data. They can unmask a person, a location, or a session secret. Emit them only when the feature they asked for this session needs them and they were shown that this product would.
- Silent analytics ids, leftover marks after logout, and canvas or hardware probes are security events. They can locate a person, stitch sessions, or leak a credential-shaped token.

## Ownership and destinations

- Lookups go through an ownership set; request parameters pick which row; fail closed when access cannot be proven.
- Treat user-supplied URLs as untrusted; rate-limit authentication and abuse-prone endpoints.
- An invalid or expired credential gets a protocol-level failure status. A hop's own credential is never the caller's. Modes that relax access controls must remain disabled when their configuration is missing or invalid.
- Crawl preferences in `robots.txt` and Content-Signal style directives declare intent to cooperative clients. They are not authentication, ownership proof, or a technical block. They do not replace rate limits or fail-closed access checks.

Related: `engineering-audit` security mode asks whether a parameter establishes access and whether a worker skipped policy.
<!-- pray:781b7711 -->

<!-- pray:bfe6ff38 -->
- `docs/` holds maintained explanations and working records; use stable descriptive filenames for guides; placement does not imply polish or currency;
- keep inference input (AGENTS.md, `.agents/`) separate from `docs/`; conventions that matter fail a command;
- `usr/` is the workshop for working tools and operational material;
- `usr/scripts/` holds maintainer scripts invoked from a checkout, Makefile, CI, or a runner on a named path; not paste-into-live-console support or migrate work;
- `usr/reports/` holds read-only analysis and investigation console scripts; no mutations;
- `usr/support/` holds product and customer support console scripts that mutate or write; a person pastes or runs them after review; programmable agents do not run them against a live process;
- `usr/migrate/` holds schema and data migration scripts for manual running before new code is on the process; later schema migrate is schema-only and idempotent;
- six `docs/` timestamp trees, no README index, filename `YYYYMMDDHHMMSS_<kebab-case-title>.md`: `plans` (uncertain future: design-only notes before work is committed), `issues` (certain current: live work in play; contract, findings, open next; the open queue stays here), `reviews` (one review episode: session or CI scope, coverage, recommendations, outcome), `changelogs` (factual past: what shipped), `meetings` (one sitting: who was there and what they agreed), `dependencies` (upstream defects from real work; not proactive graph audits);
- plans, issues, reviews, changelogs, and meetings make five things findable with `##` headings or equivalent: Participants (humans), Decisions (what was agreed), Effects (done, failed, recovered, rolled back), Next (todo, planned, open questions), Source (links upstream and downstream); plans stay design-only until an issue opens;
- always name the current human operator under Participants; that person is present for every note; solo sessions still get one Participants line; do not omit Participants;
- take the operator name from the session display name or that person's confirmation; do not invent a name from git configuration, commit history, filesystem paths, OS accounts, or login names;
- list other humans who decided or reported in that episode when known; do not list agents, tools, binaries, or every person who touched related code;
- omit other empty sections (not Participants); git history is the edit log; add an explicit note only when a later pass changes meaning (scope cut, rollback, decision reversed);
- Problem / Fix and similar ticket outlines do not replace the five headings; map that content into Decisions and Effects; keep Participants, Next, and Source as their own headings;
- mention software, tools, agents, or binaries in a note only when that detail is needed for execution or later analysis; put it under Decisions, Effects, or Source, not under Participants;
- never put local absolute paths or private material in `docs/` or under `usr/`: no home-directory or machine-specific filesystem paths, secrets, credentials, tokens, API keys, or personal private data; prefer repository-relative paths;
- one home per fact; link, do not duplicate; goal and acceptance live apart from operating rules; when a decision changes shape, supersede it in place; name what the product does not do next to what it does;
<!-- pray:bfe6ff38 -->

<!-- pray:edcc5f67 -->
## Dependency issues

When work surfaces a clearly visible bug or defect in a dependency (wrong behavior, broken API contract, regression between versions, or a fix already merged upstream but not released), say so in the task output and suggest a concrete fix path: upgrade, pin, patch, vendor, workaround, or upstream report.

Store evidence under `docs/dependencies/#{YYYYMMDDHHMMSS}_<kebab-case-title>.md`; no README index in that tree. Each file should make these findable (use `##` headings or equivalent; omit empty sections other than Participants): Participants (current human operator, always; plus other humans when known), Dependency (name, version constraint, lockfile entry if any), Symptom (what breaks and where), Evidence (repro steps, logs, stack traces, links to issues or commits), Suggested fix (upgrade, pin, patch, workaround, or upstream report), Next (todo, planned, open questions), Source (links upstream: issue, PR, release note, commit, and downstream materializations in this repo). Copy the blank skeleton from `usr/templates/note/dependency.md` when that tree is provisioned. Git history is the edit log.

Do not open drive-by dependency hunts; record only issues encountered while doing the requested work and only when the defect is evident from behavior or published upstream facts, not speculation.

For proactive selection, alteration, and audit rules, use `dependency-policy` and the dependency-audit skill.
<!-- pray:edcc5f67 -->

<!-- pray:3ac5d6ce -->
## Dependency policy

Before adding a third-party package, check the standard library, framework and installed dependencies. Add a package only for an unmet requirement with tests that demonstrate the behavior.

When a change removes the last use of a direct dependency, check runtime, build, test, configuration and platform-specific uses. If none remain, remove its manifest entry and refresh applicable lockfiles in the same change.

A manifest declares dependencies. A lockfile records the resolved graph. A registry distributes packages. Hot paths include security, authentication, cryptography, IO and request handling.

Run `dependency-audit` for direct dependency changes, graph audits, releases with hot-path package changes and plausible signs of a vulnerability or exploitation. Record evidence and assessment in the issue or dependency record. For full audits or requests to upgrade, remove, replace or absorb packages, follow the skill for dispositions, records and hardening.

On resolved lockfile graph or runtime-pin upgrades (automated or human), map upstream changelog or release notes to this tree's usage, then gather before/after resource samples for install or graph storage, resident memory, CPU or a stated proxy, and shipped bundle or image size when the product ships bytes. Use isolated checkouts and the same consumer-owned measure commands on both revisions. Report the comparison; write to a change request only when authorized. Cheaper or smaller without comparable samples is inference. Absolute ship-path ceilings stay in `delivery-budgets`. When measured load shows a dependency no longer meets named requirements, reassess replace, remove, or narrow first-party work through dependency-audit before custom code.

Related: `dependency-issues` records upstream defects found during real work; `minimal-implementation` covers YAGNI before adding deps and before custom replacement; `engineering-audit` covers code and pipeline review; `delivery-budgets` owns continuous size and build-timing gates; `pressure-benchmarking` owns load ladders and ceiling ratchet episodes, not one-change upgrade deltas.
<!-- pray:3ac5d6ce -->

<!-- pray:ad13bd27 -->
- test coverage must follow @spec/README.md guidelines;
- use ruby and Rails features according to the codebase versions;
- prefer host APIs, toolchains, and the tree's ordinary process model; keep its declared runtime; add virtualization, containerization, or emulation only for a named requirement the ordinary host execution cannot meet;
- follow ruby and Rails coding conventions, principles, and best practices;
- schema DDL in `db/migrate`; row backfills in `db/data_migrations`; keep `up` and `change` as schema DDL;
- page large backfills with an id cursor or `offset`/`limit`; pass `total_records` and `processed_count`; `enqueue` the next page; when `enqueue` is absent (console `new.perform`), drain remaining pages in the same `perform`;
- log progress as `processed_count/total_records` or `print "."`;
- unpublished in-repo gem: gemspec next to the library, Gemfile `path:` link, version 0.x, metadata `allowed_push_host` empty so gem push fails;
- development and test isolation: declare the path gem in `group :development, :test` so production never requires it;
- generate the public path from the slug column when present, otherwise the primary key; lookup uuid-shaped text as primary key, then slug, then integer primary key only when the schema holds integers; do not put display names in HTTP paths;
- do not override `Model.find` or enable global FriendlyId finders; a `belongs_to` finder must exist on the relation;
- `path(record)` uses `to_param`; path of a raw id string does not;
- person-facing date and datetime fields are text (or a widget bound to the product form), not native `date` or `datetime-local`, when the product locale is not the browser locale;
- ActiveRecord `TimeZoneConverter` converts strings through `in_time_zone` before DateTime cast; a parse prepend on Date or DateTime does not see those strings unless the converter is also prepended; ISO JSON and params stay on the default caster;
- association pickers reuse the existing admin list API with a bounded page; they do not pluck the full table into the form;
- local app host for development, system and request specs, `default_url_options`, OAuth callbacks, Capybara app host, and curl against the running app: `https://<app>.rails.fi` or `http://rails.fi` (`rails.fi` and wildcard `*.rails.fi` resolve to `127.0.0.1`); prefer project `HOST` / `RAILS_HOST`;
- do not use `example.com`, `example.org`, or `example.net` in fixtures, stubs, mocks, allowlists, documentation hosts, or fake email; those names resolve on the public Internet;
- fictional remote host, external-service mock, or fake email that must not hit the local app: `<title>.<hash>` (product label plus short hex, for example `demo.7c3e9a1b` / `user@demo.7c3e9a1b`); keep house fake mail on `@rails.fi` when the address is local-app shaped;
- keep `config.hosts`, Capybara, and mailer host on `*.rails.fi`; remove leftover `example.com` names from local allowlists;

Related: `docs-conventions` names `usr/scripts` for maintainer scripts run from a checkout or CI, `usr/reports` for read-only investigation scripts, `usr/support` for support console scripts that mutate, and `usr/migrate` for schema and data migration scripts for manual running.
<!-- pray:ad13bd27 -->

<!-- pray:bf7304a6 -->
## Minimal implementation

Confirm the need and check existing code, standard libraries, frameworks and installed dependencies first. Choose the smallest readable change that meets correctness, security and measured resource and performance requirements. Follow `efficiency-priorities`.

- Match the directory's language and structure. Avoid parallel patterns and unrequested layers.
- Give each invariant one authoritative implementation with the code that controls the underlying data and decisions.
- If callers need extra flags, fabricated values or bypasses, check which distinction the domain model omits.
- After validation, use parsed domain values for decisions. Retain the raw representation where its exact form is part of the contract.
- Introduce an abstraction for a concrete variation among current uses or to isolate a changing external contract. Name what varies.
- Require a current use and a defined contract for public additions. Remove unused methods, adapters and forwarding layers once supported callers and rollback requirements permit.
- For an unproven approach, run a small feasibility check before implementation. Record the measurement or failure. Document deliberate limits and the conditions for revisiting them.
- Preserve requested behavior, input validation, error handling against data loss, accessibility and calibration against hardware and production drift where needed.
- Follow the project's test requirements and `working-rules` regardless of line count. Reuse coverage that proves the contract. Add missing cases before implementation.
- Follow `dependency-policy` for external packages. When a dependency misses a requirement, use `dependency-audit` to assess replacement, removal or a narrower use before custom code.

## First-party packages

- Keep code in the sole product that uses it.
- For a second caller in the repository or code without a product runtime, use an unpublished path dependency with its own manifest, tests and 0.x version. Block registry publication.
- For a second repository or registry consumer, extract and publish the package and follow `dependency-policy`.
<!-- pray:bf7304a6 -->

<!-- pray:120c3507 -->
## Finite state machines

- model lifecycles with explicit finite state machines when status, allowed transitions, and side effects matter; prefer named states and guarded transitions over scattered conditionals and implicit enums alone; when who and when matter, model the event as a record, not a boolean flag;
- finite state machines can compactly represent ordered sets or maps of strings supporting fast prefix, suffix, and fuzzy search; consider tries and automata when matching catalogs, codes, routes, or searchable vocabularies at scale;
- when digital reported state and physical process state can diverge, name both machines and the observation that couples them; occupancy listing is not the lock; a reported identity is not the person or sample at the station;
- a later artifact does not prove an earlier gate; a cache generation is not the durable commit; a lease is not ownership of the object; bound generated plans and refine after each completed step.

Related: `engineering-audit` boundary mode asks when those states disagree without an alarm; `io-simulation` injects the faults that cause the split.
<!-- pray:120c3507 -->

<!-- pray:26f3566a -->
## Branch naming

Use kebab-case after the prefix.

Prefixes:

- `feature/<title>` - new capability
- `patch/<title>` - bugfix or chore
- `trunk/<title>` - release candidate or integration work before `main`
- `plan/<title>` - exploration or ideation

Examples:

- `feature/user-access-control`
- `patch/fix-translation`
- `trunk/2026w15`
- `trunk/2026-august-pack`
- `plan/auth-redesign-notes`
- `plan/2026-q2-roadmap`

Related: `planned-release` names commitment, collection period, period label, and prepare/deliver events; its skill owns defaults, binding, and process signals. The `trunk/<title>` prefix names a candidate branch. The stable line is a separate role.
<!-- pray:26f3566a -->

<!-- pray:f528eeca -->
## Preferred stack and tools

- native-first means: name the nearest semantic authority for the job (CPU and OS ABI, browser host, language runtime, database engine, GPU pipeline, build or cluster orchestrator, game or media engine, and similar), then prefer a language that normally executes there
- a portable sandbox, managed VM guest, or engine guest is not OS-native when the job is that host's contract
- match the language of the directory you are changing; follow the matching language pack when the project composes one
- when starting a new tree or an independent package with no owning language yet, choose by nearest authority and proximity band; ask only when two candidates sit in the same band and the choice changes the outcome; record language, authority, band, and why not a closer option
- house shortcuts when proximity and team practice agree: ruby for web application and API work; elixir for concurrent and distributed systems on the BEAM; rust for system programming and performance-critical native code; javascript, html, css for the browser document and style surface
- make controls accessible and show what each action does and whether it succeeded; label icon-only controls; hide decorative duplicates from the accessibility tree
- when the change presents a screen, document, or other person-facing surface, name that surface in the work product (reply, pull request, live-work note) and record a visual assessment: hierarchy, copy, interactive states, empty/loading/error, a narrow surface, and whether a person can finish the task; record what was assessed and what remains for a human; skip and say so when there is no such surface
- pictures, previews, tickets, and chat threads are source locators for that signal; the assessment is the running product plus the written need
- product-contract and architecture work stay distinct from this visual-surface assessment
- person-facing dates and times follow the product locale form; native HTML date and datetime-local follow the browser locale and are not that form; machine APIs, data attributes, filenames, and CSV machine columns stay ISO unless the product already published another contract
- a catalog picker for growing association lists is a combobox that queries the product's live list API as the person types; each request takes a bounded page; further rows load on type or on scroll; a datalist or a select of every row is not that control
- catalog assignment starts empty when a default first row would apply a change
- a command that writes a record must look like a command

Related: the `preferred-stack` skill owns proximity bands and the selection procedure; `minimal-implementation` keeps scope small and repeats the tree-language match; language packs (`ruby-conventions`, `rust-conventions`, `elixir-conventions`, `kotlin-conventions`, `swift-conventions`) own how to write after the choice; `keep-the-work` covers staying on the failed place after a refusal.
<!-- pray:f528eeca -->

<!-- pray:d3b0d939 -->
## IO simulation

When a product depends on external device or service IO, provide a simulator that implements the same protocol. Connect the production adapter to the simulator. Use vendor test controls instead when they cover the required inputs and faults. A request-response library without an external process to simulate needs no control panel.

- Let the operator adjust position, time, amount, device state and faults while using the product.
- Describe the simulated process, transmitted values and displayed state separately. For example, a device can report an earlier position after the simulated position changes.
- Support fault injection for unavailable or slow responses, valid but incorrect values, stale data, changed protocol semantics, partitions, clock offsets, resets, stalled updates, drift, duplicate commands, commands received after timeout, replay on reconnect, conflicting authorities and outdated displays.

Use `finite-state-machines` for state transitions, `engineering-audit` for boundary checks and `preferred-stack` for accessible controls. Follow `minimal-implementation` for calibration on real hardware.
<!-- pray:d3b0d939 -->

<!-- pray:ca94e22d -->
## Writing and changelog prose checks

- Use plain prose in docs timestamp trees, prayer sources, and deliverable templates: headings, lists, backticks, YAML frontmatter, and code fences. Use ASCII structure and diagrams. Omit tables and styling.
- Write checkable instructions: name actor, action, target, and applicable conditions, limits, failure behavior, and completion evidence.
- Use must for requirements, must not for prohibitions, may for permissions. Name exceptions; keep recommendations distinct.
- Name the blocked operation, failed outcome, missing prerequisite, resource cost, or required interaction. Attribute reports of people's experience.
- Use computing or system-domain terms and preserve identifiers. Define terms needed to execute or check instructions. Omit unrelated definitions and analogies.
- Delete filler, marketing claims, invented objections, empty contrasts, and repetition. Retain action, scope, conditions, limits, rationale, and evidence.
- Do not invent thresholds, mechanisms, or results. Name missing decisions or evidence; preserve necessary negation and uncertainty.
- Audit prose in passes: run format checks, inspect meaning in context, then verify authorized edits against sources and nearby instructions. Stop when no material issue remains or record what blocks review. Treat scores and automated matches as review cues.
- Attribute decisions and experiences to people. Describe computers, software and simulations by inputs, operations, outputs and observable states. Do not assign them anatomy, biological functions, feelings or intent.
- Apply this check to prose, UI text, code, APIs, CLI verbs and RFC titles. Use protocol terms such as check-in, last-seen, probe, monitor and expected tick. Preserve exact identifiers. HTTP `/health` remains the process probe until a later RFC.
- Keep paragraph flow, give each sentence one point, and remove repeated claims.
- Use `claims-audit` for material external claims, quotations, dates, or research summaries.
- Write signed tracker comments as the account holder addressing the named person. Keep chat in chat. Use a greeting, short body, close, and tracker identity name; first person for their work.
- Cite only publicly checkable sources. Keep confidential traces, unique working locators, and unverifiable session evidence in chat. Do not post source material without the person's consent.
- Use one primary commit, pull request, or release link. Comment only when asked; do not close, assign, or reopen unless asked.

Related: `security` owns secrets in issues and session notices for confidential material.
<!-- pray:ca94e22d -->

<!-- pray:d893ab3d -->
## Claims and testimony

Treat checkable facts, quotations, dates, quantities, and causal statements as claims. Treat author memory and clearly framed interpretation as testimony.

- Inventing scenes, sources, numbers, or quotations is out of scope.
- A link or citation in the text is not verification. The cited passage must support the claim's scope, date, population, and causal strength.
- If a material external claim cannot be checked in this run, mark it unverifiable rather than rounding it to certainty.
- Keep statement, domain, and quantifiers on a formal claim. Freeze quantities from the producing artifact. A later file does not prove an earlier check.
- Run the claims-audit skill when asked to verify, fact-check, or research checkable claims, or when prose under edit states material external facts, quotations, dates, or research summaries.

`writing-prose` covers voice and quality constructs. `engineering-audit` covers product and pipeline behavior. `derivation-audit` covers symbolic derivations. Use `contract-audit` to compare a written software contract with its formalization or implementation.
<!-- pray:d893ab3d -->

<!-- pray:b1ea9b07 -->
## RFC process

Significant user-facing contract changes start as an RFC. Skip a bugfix, typo, or refactor that leaves those contracts in place.

Claim `rfcs/ids/NNNN` before writing `rfcs/NNNN-slug.md`. Copy `rfcs/0000-template.md`. Omit unused header fields and empty sections. Implementation PRs cite `RFC-NNNN`. See `rfcs/README.md` for numbering bands, isolation and extra product tests. Follow the rfc-process skill. Product RFCs specify a design. Version numbers belong in changelogs. Keep existing RFC numbers. Use instrument and protocol terms for titles, registrar names and identifiers. Follow `writing-prose` for computers and simulations.
<!-- pray:b1ea9b07 -->

<!-- pray:08c294fb -->
## Likely rejected changes

- features whose complexity outweighs user value
- giant refactors
- non-trivial changes without tests
- style-only rewrites without behavior change
- AI-generated-looking code the author does not understand
- compatibility aliases, shims, and legacy input shapes that remain accepted even though the change should remove them
<!-- pray:08c294fb -->

<!-- pray:2543c1cc -->
## Checks before publish (engineering)

- verify the change is wanted; discuss first for unconfirmed larger features
- describe what problem is solved and why it matters
- include tests
- add screenshots or screen recordings for UI changes
- keep one pull request to one concern
- understand any AI-assisted code you submit
- review generated changes before requesting revisions; write review replies from the author's own understanding
<!-- pray:2543c1cc -->

<!-- pray:48e8a6b3 -->
## Collaboration workflow

- Record decisions and open work, including guidance improvements, in `docs/issues`. Omit chat transcripts and routine updates. Keep design exploration in `docs/plans` until an issue opens. No branch is needed for exploration.
- Follow `docs-conventions`. Keep temporary coordination in the task thread or an ignored local note. Use `worktree-handoff` when transferring work between checkouts and `infer-conventions` when encoding repository conventions.
<!-- pray:48e8a6b3 -->
