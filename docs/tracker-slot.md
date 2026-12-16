# Tracker slot

The pipelines read and change issues through a fixed set of neutral operations. This page defines
them: what each takes, what it answers, what its failure means and which shipped scripts and prompts
use it. It then defines the two seams through which a tracker other than GitHub serves them, and
lists what no tracker is yet known to give, so that an implementation says so instead of assuming.

This page is the contract. It describes what an implementation of a slot must do and what a caller
may rely on; it does not say which shipped script or prompt already goes through a seam.

Related pages: [extension-points.md](extension-points.md) (the fourth form of an extension point and
the `companion.env` keys), [issue-tracking.md](issue-tracking.md) (the GitHub hook and workflow,
a separate extension point) and [multi-repo.md](multi-repo.md).

## Scope

- **In the contract**: reading and changing issues, their labels, comments, links and state, and
  finding them. The pipelines name the tracker "the tracker" and never an operation of one.
- **Outside it**: pull requests, CI and every other function of the code host. `tracker_pr_state`
  and `tracker_merge_outcome` of `tracker.sh`, `closing_pr` and the merge of `merge.sh`, `ci.sh`,
  `handover.sh` and the `github.sh` hook stay as they are. A consumer whose issues live elsewhere
  than its pull requests keeps its pull requests on the code host.
- **Selection** is by `companion.env` keys, one pair for the lanes and one for the shell steps. With
  none of them set, the issue tracker is GitHub through `gh`, exactly as without this page.

## Terms

- **Item**: an issue or work item the tracker holds. A pull request is never an item.
- **Container**: what a tracker keeps items in. On GitHub a repository, named `owner/repo`; on Azure
  DevOps a project of an organisation. A provider decides the spelling of its containers; a caller
  never builds one, it takes it from `parse-ref`, `resolve-container` or its own configuration, and
  compares two of them case-insensitively.
- **Owner**: what groups containers under one access and one organisation: a GitHub owner, an Azure
  DevOps organisation. Feeding-back keeps a mirror in the owner of the digest.
- **Reference**: how an item is named. Its canonical form is the item's URL as `parse-ref` answers
  it. Every operation that takes a `<ref>` accepts the canonical URL, and also the short form
  `<container>#<number>`. A bare number names no item: resolve the container first.
- **Label**: a tag on an item. A tracker with a catalogue of labels refuses one it lacks, and no
  operation ever creates a label; a tracker whose labels are free-form tags just applies it. A
  tracker may answer a label in another letter case than the one a script knows it by (Azure DevOps
  keeps the case first used for a tag), so a caller compares labels case-insensitively wherever a
  label decides something (`wayfinder:map`, `ready-for-human`, `run-report`, `relayed`, the urgent
  labels, the queue-state labels), and removes a label in the spelling the item carries.
- **Reason**: why an item was closed, `completed` or `not-planned`.
- **Marker**: a hidden line `<!-- spoolway-... -->` a script writes in a comment or a body so that a
  rerun can tell it already acted.
- **Provider**: the command that serves the operations to the shell steps.
- **Slot file**: the Markdown file that serves them to the lanes.

## The operations

Each operation has one id, stable across releases: lowercase words joined by hyphens. The ids are
the vocabulary of both seams. All are mandatory except `link-item-to-code`. `capabilities` is not an
operation of the pipelines: it is how a provider declares what it does not do.

| Id | What it does |
|---|---|
| [`parse-ref`](#parse-ref) | read and validate a reference to an item, whatever the tracker |
| [`resolve-container`](#resolve-container) | the container of the run: the one the checkout, or the provider's configuration, names |
| [`whoami`](#whoami) | the identity the tracker writes as |
| [`item-exists`](#item-exists) | whether an item exists |
| [`read-state`](#read-state) | open or closed, and why |
| [`read-labels`](#read-labels) | the labels of an item |
| [`read-thread`](#read-thread) | the item's body and comments, each with its author's trust level |
| [`list-comments`](#list-comments) | every comment of an item, with author and timestamps, to find a marker |
| [`read-body`](#read-body-write-body-body-matches) | the body, byte for byte into a file |
| [`write-body`](#read-body-write-body-body-matches) | replace the body with a file's content |
| [`body-matches`](#read-body-write-body-body-matches) | whether the body equals a file, byte for byte or normalised |
| [`comment`](#comment) | publish a comment, and answer its URL |
| [`edit-labels`](#edit-labels) | add and remove labels |
| [`close-item`](#close-item) | close with a reason and a comment |
| [`count-children`](#count-children) | how many items are children of an item |
| [`create-item`](#create-item) | create an item with labels, and answer its URL |
| [`link-items`](#link-items) | make an item a child of another, or blocked by another |
| [`search-items`](#search-items) | find items by text in the title or body |
| [`list-items`](#list-items) | list items by label and state, with timestamps and reason |
| [`list-citations`](#list-citations) | the items that may cite an item |
| [`link-item-to-code`](#link-item-to-code) | tie an item to a pull request, branch or commit (optional) |
| [`capabilities`](#capabilities) | what the provider does not do, and what it has not verified |

Scripts below are in `scripts/spoolway/` and prompts are named by their directory under
`.spoolway/prompts/`. "The lane prompts that read an item live" are `architecting-artifact`,
`architecting-chart`, `architecting-recall`, `architecting-resolve`, `architecting-spec`,
`developing-dod`, `developing-implement`, `developing-review`, `developing-unblock`,
`feeding-back-architecture`, `feeding-back-intake`, `feeding-back-urgent-intake`,
`materializing-document`, `materializing-grill`, `materializing-recall`, `materializing-tickets` and
`materializing-triage`.

Every operation has the same two renderings. In a lane it is a call the slot file names. In a shell
step it is `<provider> <id> <args...>`, specified under each operation as **Shell**; the examples
show GitHub's values and URL shapes, and another provider answers its own.

### parse-ref

Reads and validates the text a task or a lane names an item by, and splits it. It is syntactic: it
needs no network and no credentials, so a caller may call it freely.

- **Inputs**: `<text>`, a canonical URL or `<container>#<number>`. A pull request URL, a bare
  number, a URL of another tracker and any other text are not references.
- **Output**: the canonical URL, the container, the owner and the number, or that it is not one.
- **Failure**: none for an invalid text: that is an answer. A failure is a provider that cannot run.
- **Used by**: `lib.sh` (`issue_url`, `issue_repo`), `merge.sh` (`ticket_read`, `requires_state`,
  `issue_number`), `materializing-bind.sh`, `materializing-drafts.sh`, `materializing-backing.sh`
  (the forms a candidate cites), `feeding-back.sh` (the digest, `issue_repo`), `tracker.sh` (the URL
  patterns of `tracker_origin_urls` and `tracker_citers`).
- **Shell**: `<provider> parse-ref <text>`

```json
{"valid": true, "url": "https://github.com/acme/widgets/issues/7", "container": "acme/widgets", "owner": "acme", "number": 7}
```

```json
{"valid": false}
```

### resolve-container

The container of this run, when no key names one. The callers read their own key first
(`RUN_REPORT_REPO`, `FINDINGS_REPO`, `MATERIALIZING_REPO`) and ask the provider only when it is
empty.

- **Inputs**: `<dir>`, the checkout of the run. A provider whose container does not depend on a
  checkout answers from its own configuration and ignores it.
- **Output**: the container and its owner.
- **Failure**: the container cannot be told. The caller then says which key would have named it.
- **Used by**: `lib.sh` (`run_report_repo`), `findings.sh`, `materializing-backing.sh`,
  `materializing-drafts.sh`, `merge.sh`.
- **Shell**: `<provider> resolve-container <dir>`

```json
{"container": "acme/widgets", "owner": "acme"}
```

### whoami

The identity the tracker records the provider's writes under.

- **Inputs**: none.
- **Output**: `login`, the same string a comment written by this identity carries as `author.login`
  in `read-thread` and `list-comments`: one line of text, in whatever form the tracker has (an
  address is one). Callers compare the two to find what they posted, and never build a filter from it.
- **Failure**: the identity cannot be told.
- **Used by**: `feeding-back.sh` (`me_login`).
- **Shell**: `<provider> whoami`

```json
{"login": "build-bot"}
```

### item-exists

Whether the tracker answers for an item.

- **Inputs**: `<ref>`.
- **Output**: `exists`.
- **Failure**: the tracker could not be asked. An answer of `false` is not a failure, and a caller
  never reads a failure as `false`: `materializing-backing.sh` fails its step on one instead of
  dropping the candidate.
- **Used by**: `materializing-backing.sh`. `materializing-bind.sh` reads the state instead, which
  answers existence too.
- **Shell**: `<provider> item-exists <ref>`

```json
{"exists": true}
```

### read-state

- **Inputs**: `<ref>`.
- **Output**: `state`, `OPEN` or `CLOSED`, and `stateReason`: `COMPLETED` or `NOT_PLANNED` for a
  closed item, `REOPENED` for an open item that was closed and opened again, otherwise `null`. How a
  tracker's own states map is open problem 5.
- **Failure**: the item cannot be read, or its state maps to neither value. A provider never guesses
  one.
- **Used by**: `merge.sh` (`requires_state`, the wait for the closing workflow), `feeding-back.sh`
  (a merge target must be open; the processed digest), `materializing-bind.sh`, `tracker.sh`
  (`tracker_close_issue` reads the state back), and the `feeding-back-intake` prompt (which routed
  issues are now closed).
- **Shell**: `<provider> read-state <ref>`

```json
{"state": "CLOSED", "stateReason": "COMPLETED"}
```

### read-labels

- **Inputs**: `<ref>`.
- **Output**: `labels`, a list of objects with a `name`.
- **Failure**: the item cannot be read.
- **Used by**: `merge.sh` (`wayfinder:map` and `ready-for-human` keep a ticket open),
  `feeding-back.sh` (participant and run-report labels), `tracker.sh` (`tracker_close_issue`), and
  the `feeding-back-route` prompt (the most urgent report of a group).
- **Shell**: `<provider> read-labels <ref>`

```json
{"labels": [{"name": "run-report"}, {"name": "P1-high"}]}
```

### read-thread

The whole item as a lane reads it and as `tracker_origin_urls` parses it.

- **Inputs**: `<ref>`.
- **Output**: one object with these fields, and no obligation to carry others (a caller ignores
  what it does not know):
  - `url`, `number`, `title`, `state`, `stateReason` (as `read-state`), `labels` (as `read-labels`);
  - `body`, the text of the body. It need not be byte-exact: `read-body` is the byte-exact read;
  - `createdAt` and `updatedAt`, ISO 8601 in UTC with a trailing `Z`;
  - `author` (an object with `login`) and `authorAssociation`, those of the item's author;
  - `comments`, oldest first, every one of them, each with `url`, `author` (`login`),
    `authorAssociation`, `body` and `createdAt`. A comment with no address of its own carries the
    item's URL, and one that has its own is its item's canonical URL, then `#` and a fragment of
    letters, digits and `_.=-`: that is what a script takes for "a comment URL" when a lane cites one
    as a source (`feeding-back.sh`), whatever the tracker.
  - `authorAssociation` is `OWNER`, `MEMBER` or `COLLABORATOR` for an author the provider has
    verified to be part of the team that may write in the container, and `NONE` for one it has
    verified not to be. When it cannot tell it is `null`, which callers treat as not the team (open
    problem 4).
  - A body that the tracker stores in a form other than Markdown is answered as Markdown, keeping
    `- ` bullets, task-list boxes `- [ ]` and `- [x]`, headings and every hidden marker line, because
    the scripts parse those.
- **Failure**: the item cannot be read, or the answer would be partial: a provider never answers
  with some of the comments missing.
- **Used by**: `tracker.sh` (`tracker_origin_urls` and `tracker_citers` read it from every
  candidate), `merge.sh` (`ticket_read`, `close_run_reports`), `feeding-back.sh` (`cites`,
  `write_origins`), and the lane prompts that read an item live, which today say
  `gh issue view <n> --json state,labels,body,comments`. The two prompts that export the item to a
  file (`developing-implement`, `materializing-document`) write the thread as Markdown themselves.
- **Shell**: `<provider> read-thread <ref>`

```json
{
  "url": "https://github.com/acme/widgets/issues/7",
  "number": 7,
  "title": "Weekly digest 2026-W50",
  "state": "OPEN",
  "stateReason": null,
  "labels": [{"name": "run-report"}],
  "body": "Origin, from the weekly digest:\n- https://github.com/acme/widgets/issues/3\n",
  "createdAt": "2026-12-07T08:00:00Z",
  "updatedAt": "2026-12-09T10:30:00Z",
  "author": {"login": "build-bot"},
  "authorAssociation": "MEMBER",
  "comments": [
    {
      "url": "https://github.com/acme/widgets/issues/7#issuecomment-11",
      "author": {"login": "maria"},
      "authorAssociation": "COLLABORATOR",
      "body": "Seen again.\n<!-- spoolway-findings: run-12 -->",
      "createdAt": "2026-12-08T09:00:00Z"
    }
  ]
}
```

### list-comments

The comments of an item, for the callers that look for one: a marker, a comment by the posting
identity, a comment by the team.

- **Inputs**: `<ref>`.
- **Output**: a list of the same comment objects as `read-thread`, oldest first, across every page
  the tracker splits them into. The body of a comment holds, verbatim, every marker line the
  comment was posted with (open problem 2). Finding a marker is the caller's `contains` over `body`.
- **Failure**: a page cannot be read. The answer is whole or it is a failure, never the first page.
- **Used by**: `feeding-back.sh` (`post_once`, the acknowledgement's attendance test,
  `close_participant`), `findings.sh` (one comment per run), and the `feeding-back-intake` and
  `materializing-document` prompts (the team's comments, a decisions marker).
- **Shell**: `<provider> list-comments <ref>`

```json
[
  {
    "url": "https://github.com/acme/widgets/issues/7#issuecomment-11",
    "author": {"login": "build-bot"},
    "authorAssociation": "MEMBER",
    "body": "Findings of run run-12.\n<!-- spoolway-findings: run-12 -->",
    "createdAt": "2026-12-08T09:00:00Z"
  }
]
```

### read-body, write-body, body-matches

The byte-exact read of a body and its gated, read-back write. They are one operation of the design,
three ids, because the gate is built from them.

- **`read-body`**: writes the body into `<file>` exactly as the tracker returns it, with no newline
  added, and nothing to stdout. A decoding that adds a newline per read makes a body grow an empty
  line per edit; a provider never does that.
- **`write-body`**: replaces the whole body with the content of `<file>`. It does not verify.
- **`body-matches`**: whether the stored body equals `<file>`. With `body-fidelity` `exact`, equal
  byte for byte. With `normalised`, equal after the provider's own normalisation of both sides, which
  the provider states as rules in `notes`. The normalisation may ignore what the tracker's storage
  changes and nothing a caller parses or a person reads: it keeps every word, link, heading, `- `
  bullet, task-list box with its state (`- [ ]`, `- [x]`), `Origin` list line and marker line, and
  reports a difference in any of them.
- **Gate**: the caller composes the gated write from these. The write is run only when
  `body-matches` says the body still equals the file `<before>` the caller read; afterwards
  `body-matches` against `<after>` must say equal. That is what `tracker_write_body` does with `gh`
  today; with a provider the same codes (0 held, 1 unreadable, 2 differs from `<before>`, 3 edit
  refused, 4 read back differs) are the caller's, not the provider's.
- **Failure**: the body cannot be read, written or compared. With `body-fidelity` `unverified`,
  `write-body` and `body-matches` answer 69 and name the declaration on stderr (open problem 1).
- **Used by**: `tracker.sh` (`tracker_read_body`, `tracker_write_body`), `issue-body.sh`, `dod.sh`
  (`criteria`, `apply`), and through `issue-body.sh` the `architecting-chart`,
  `architecting-resolve` and `architecting-spec` prompts; the `architecting-artifact` prompt names
  `read-body` and `write-body` for its one Notes line. `feeding-back.sh` reads a participant body
  (`refuse_participant_text`) and needs no exactness.
- **Lanes**: a slot's entry for these three is a shell command that moves files, usually
  `issue-body.sh`; never a tool call that makes the lane copy a body through its own context, which
  cannot be byte-exact. The `architecting-chart`, `architecting-resolve` and `architecting-spec`
  prompts call `issue-body.sh` themselves whatever the slot says, and `issue-body.sh` delegates to
  the shell provider when `TRACKER_PROVIDER` is set. Where a lane checks that a body reads back as
  it wrote it, it does so with the `body-matches` entry of the slot: byte for byte under `exact`,
  and as the provider's `notes` state under `normalised`. With `unverified` it blocks before it
  writes, naming `body-fidelity`.
- **Shell**:
  `<provider> read-body <ref> <file>`,
  `<provider> write-body <ref> <body-file>`,
  `<provider> body-matches <ref> <file>`

```json
{"matches": false}
```

### comment

- **Inputs**: `<ref>` and `<body-file>`, the text of the comment. A comment is never edited.
- **Output**: `url`, the comment's address, or the item's when the tracker gives none.
- **Failure**: the tracker refused it. A caller does not assume the comment was not posted when it
  gets no answer: it looks for its marker.
- **Used by**: `feeding-back.sh` (`post_once`, `apply`, `reply`, `write_origins`), `findings.sh`,
  `dod.sh` (`apply`), `merge.sh` (`close_run_reports`), and the `architecting-chart`,
  `architecting-resolve`, `materializing-document` and `materializing-triage` prompts.
- **Shell**: `<provider> comment <ref> <body-file>`

```json
{"url": "https://github.com/acme/widgets/issues/7#issuecomment-12"}
```

### edit-labels

- **Inputs**: `<ref>`, and `--add <label>` and `--remove <label>`, each given any number of times,
  at least one in all. A caller that needs to know which label failed passes one per call.
- **Output**: nothing.
- **Failure**: refused, a label the tracker lacks included; the provider creates none. Adding a label
  an item has, or removing one it lacks, succeeds. On failure a caller assumes nothing was applied
  and reads the labels back.
- **Used by**: `tracker.sh` (`tracker_close_issue` removes the queue-state labels),
  `feeding-back.sh` (`ready-for-human`, the participant labels), and the `materializing-tickets`
  (`ready-for-agent` and the category) and `materializing-triage` prompts.
- **Shell**: `<provider> edit-labels <ref> [--add <label>]... [--remove <label>]...`

### close-item

- **Inputs**: `<ref>`, `<reason>` (`completed` or `not-planned`) and optionally `<comment-file>`,
  posted on the item before it is closed.
- **Output**: nothing.
- **Failure**: refused, and nothing was closed; the first line of stderr says whether the comment
  was posted before the close was refused. A reason the provider cannot record faithfully is 69 with
  the reason named, never a close under the other one (open problem 5).
- **Closing is a sequence**, and the caller runs it: `close-item`, then `edit-labels --remove` for
  each queue-state label the item carries, then `read-state` to confirm `CLOSED`. A provider
  implements the three; `tracker_close_issue` is the caller that sequences them.
- **Used by**: `tracker.sh` (`tracker_close_issue`, called by `merge.sh` and by `close_report` of
  `feeding-back.sh`), `feeding-back.sh` (`close_participant`, `rotate`), and the
  `architecting-chart` and `architecting-resolve` prompts (a resolved research ticket is closed).
- **Shell**: `<provider> close-item <ref> <reason> [<comment-file>]`

### count-children

How many items are children of an item.

- **Inputs**: `<ref>`.
- **Output**: a number, on a line of its own. A caller tests only for zero.
- **Failure**: it cannot be read. A tracker with no parent and child relation at all answers `0`
  only if no item there can have a child; otherwise it answers 69. A caller does not read a missing
  count as zero.
- **Used by**: `merge.sh` (`ticket_read`: an item with children is a spec and is never closed by a
  merge; unreadable or not a number blocks the merge).
- **Shell**: `<provider> count-children <ref>`

```text
3
```

### create-item

- **Inputs**: `<container>`, `<title>`, `<body-file>`, `--label <label>` any number of times, and
  optionally `--marker <text>`: a string the body contains, which makes the create idempotent. With
  it, an item of the container that already carries the marker is not created again (open problem 6).
- **Output**: `url` and `number` of the item, and `created`, a JSON boolean: `true` when it was
  created, `false` when the marker found an earlier one and nothing was written. An answer with no
  boolean `created` is a failure for the caller, which does not read it as `true`. The marker is a
  string that names what is created (one run report, one routed group of one run), never a text the
  other items of a run share; the module gives a body that does not hold it a last line `<!--
  <marker> -->` before it reaches the provider.
- **Failure**: refused, a label the tracker lacks included; the provider creates none. A caller that
  gets no answer does not assume the item was not created.
- **Used by**: `feeding-back.sh` (`apply` opens each routed item; `rotate` opens the next digest),
  `run-report.sh` (`file`), and the `materializing-tickets`, `architecting-chart` (the map),
  `architecting-spec` (the spec) and `architecting-resolve` prompts.
- **Shell**: `<provider> create-item <container> <title> <body-file> [--label <label>]... [--marker <text>]`

```json
{"url": "https://github.com/acme/widgets/issues/9", "number": 9, "created": true}
```

### link-items

- **Inputs**: `<kind>`, `<ref>` and `<other>`. `child-of` makes `<ref>` a child of `<other>`;
  `blocked-by` makes `<ref>` blocked by `<other>`. The two items may live in different containers; a
  provider that cannot link across them fails that call.
- **Output**: nothing.
- **Failure**: refused, or the tracker has no such relation. Linking a pair already linked
  succeeds, so a lane that comes back to a half-done run links again.
- **Used by**: the `materializing-tickets` prompt (each ticket a child of the spec, blocked by its
  blockers) and the `architecting-chart` and `architecting-resolve` prompts (the blocking edges, from
  the new item's side only). `materializing-tickets` keeps its "Blocked by" line in the body and a
  handoff note when a link is refused; that fallback holds for a 69 too.
- **Shell**: `<provider> link-items <kind> <ref> <other>`

### search-items

- **Inputs**: `<container>`, `<text>`, and the options below. `<text>` is a phrase. The answer holds
  every item whose title or body contains it, case-insensitively, within `--in`; it may hold more
  (a tracker that matches by word), and a caller filters it (`feeding-back.sh` keeps the titles that
  start with `weekly digest`). It never holds less than the tracker's own text search would.
  - `--in title|body|any` (default `any`)
  - `--state open|closed|all` (default `open`)
  - `--label <label>`, any number of times; an item must carry all of them
  - `--created-since <YYYY-MM-DD>`, items created on or after that day, UTC
  - `--limit <n>` (default 30; a caller that must see every item passes its own, 100 or 1000)
  - `--with-body`, to include each item's `body`
- **Output**: a list of items, newest created first, at most `--limit`. An item has `number`, `url`,
  `title`, `state`, `stateReason`, `labels`, `createdAt` and `updatedAt`, and `body` with
  `--with-body`. The list is whole up to the limit: when the tracker pages, a page that cannot be
  read is a failure, never a shorter list.
- **Failure**: the tracker cannot be searched.
- **Used by**: `findings.sh` and `feeding-back.sh` (`rotate`, `select`) to find the open digest,
  `run-report.sh` (an earlier report of the run: `--label run-report --state all --in body`), and
  the `feeding-back-route` (an open item that already says it) and `materializing-tickets` (a ticket
  already opened) prompts.
- **Shell**: `<provider> search-items <container> <text> [--in ...] [--state ...] [--label ...]... [--created-since ...] [--limit <n>] [--with-body]`

```json
[
  {
    "number": 7,
    "url": "https://github.com/acme/widgets/issues/7",
    "title": "Weekly digest 2026-W50",
    "state": "OPEN",
    "stateReason": null,
    "labels": [{"name": "digest"}],
    "createdAt": "2026-12-07T08:00:00Z",
    "updatedAt": "2026-12-09T10:30:00Z"
  }
]
```

### list-items

- **Inputs**: a `<container>`, or `--child-of <ref>` for the children of an item wherever they live,
  and the options of `search-items` except `<text>` and `--in`.
- **Output**: as `search-items`, newest created first, whole up to the limit. A closed item carries
  its `stateReason`; an open one that was reopened carries `REOPENED`.
- **Failure**: as `search-items`.
- **Used by**: `feeding-back.sh` (`open_reports`: the open `run-report` items; `carry_participants`:
  the open items with their labels, `createdAt` and `stateReason`), and the `feeding-back-intake`
  (open run reports, the participant items, those created since the digest),
  `materializing-tickets` (the children of the spec) and `developing-implement` (the tickets of a
  spec) prompts.
- **Shell**: `<provider> list-items (<container> | --child-of <ref>) [--state ...] [--label ...]... [--created-since ...] [--limit <n>] [--with-body]`

`list-items acme/widgets --state all --label bug --created-since 2026-12-01`:

```json
[
  {
    "number": 12,
    "url": "https://github.com/acme/widgets/issues/12",
    "title": "Crash on save",
    "state": "OPEN",
    "stateReason": "REOPENED",
    "labels": [{"name": "bug"}],
    "createdAt": "2026-12-04T15:20:00Z",
    "updatedAt": "2026-12-10T08:05:00Z"
  },
  {
    "number": 9,
    "url": "https://github.com/acme/widgets/issues/9",
    "title": "Typo in the guide",
    "state": "CLOSED",
    "stateReason": "NOT_PLANNED",
    "labels": [{"name": "bug"}],
    "createdAt": "2026-12-02T09:00:00Z",
    "updatedAt": "2026-12-03T12:00:00Z"
  }
]
```

### list-citations

The items that may cite an item in an `Origin` list. The caller reads each one with `read-thread` and
keeps those whose list does cite it, so the answer may hold more than it must and never less.

- **Inputs**: `<ref>`.
- **Output**: a list of `{url, number}`, pull requests left out and the item itself left out. It holds
  every item whose body or comment names the item's URL, or that the tracker records as referring to
  it (open problem 3).
- **Failure**: the references cannot be read, or the answer would be partial. A partial list is a
  failure: a caller that takes a missing citer for an absent one closes what is still cited.
- **Used by**: `tracker.sh` (`tracker_citers`, called by `merge.sh` and `feeding-back.sh`) and the
  `feeding-back-route` prompt (the mirrors of a public item).
- **Shell**: `<provider> list-citations <ref>`

```json
[{"url": "https://github.com/acme/other/issues/21", "number": 21}]
```

### link-item-to-code

Optional. Ties an item to a pull request, a branch or a commit, where the tracker records such a
link.

- **Inputs**: `<ref>`, `<kind>` (`pull-request`, `branch` or `commit`) and `<target>`: the pull
  request or commit URL, or the branch name.
- **Output**: nothing.
- **Failure**: refused. A provider that cannot link answers 69, and a caller goes on without it: this
  is the one operation a step may go without.
- **Used by**: no shipped script or prompt. On GitHub a closing keyword or a mention does it, and the
  `github.sh` hook leaves its marker on the pull request.
- **Shell**: `<provider> link-item-to-code <ref> <kind> <target>`

### capabilities

How a provider says what it does not do and what it has not verified.

- **Inputs**: none.
- **Output**: `contract`, the version of this page the provider implements (`1`); `unsupported`, the
  ids it answers 69 to; `declarations`, one value for each of the six below, all required, a missing
  one read as the least verified; `notes`, free text, where the provider says how it maps what the
  declarations leave open.
- **Failure**: none that is a 69: every provider answers this operation. A caller reads it once per
  process.
- **Shell**: `<provider> capabilities`

```json
{
  "contract": 1,
  "unsupported": [],
  "declarations": {
    "body-fidelity": "exact",
    "marker-survival": "verified",
    "citation-discovery": "unverified",
    "author-association": "verified",
    "state-mapping": "unverified",
    "create-idempotence": "search-first"
  },
  "notes": "Citations are found by a text search of the item's URL in bodies and comments."
}
```

| Declaration | Values |
|---|---|
| `body-fidelity` | `exact`, `normalised`, `unverified` |
| `marker-survival` | `verified`, `unverified` |
| `citation-discovery` | `verified`, `unverified` |
| `author-association` | `verified`, `unverified` |
| `state-mapping` | `verified`, `unverified` |
| `create-idempotence` | `keyed`, `search-first`, `none` |

`verified` means measured against the live tracker by the implementer, not read from its
documentation. `contract` rises when an id, an option or a field is removed or renamed; adding an
optional one does not raise it. The next two sections define the two seams; the open problems after
them say what each declaration holds, and the last section what a caller does with one.

## The shell seam

`TRACKER_PROVIDER` in `.spoolway/companion.env` names the provider, a command, like `PAGES_GATE`. The
tracker module calls

```text
<provider> <operation-id> <args...>
```

as `bash -c "$TRACKER_PROVIDER \"\$@\"" tracker-provider <operation-id> <args...>`, from the root of
the checkout, with the step's environment: the operation id is the provider's first argument. The
value may carry fixed arguments of its own (`bash scripts/spoolway/my-tracker.sh --profile main`) and
a relative path in it is relative to that root. Operation arguments reach the provider as separate
words and arrive intact. A file argument is an absolute path, since the command does not run in the
caller's directory.

**Where the module lives.** The seam (the provider call, the declarations and the reads every script
needs: `tracker_require`, `tracker_parse_ref`, `tracker_resolve_container`, `tracker_read_state`,
`tracker_item_exists`) is in `lib.sh`, so the scripts that source only `lib.sh` (the
`materializing-*` scripts, `issue_url`, `issue_repo`, `run_report_repo`) reach it. The rest of the
operations is in `tracker.sh`, which sources `lib.sh` when its caller has not; `merge.sh`,
`feeding-back.sh`, `findings.sh`, `run-report.sh`, `dod.sh` and `issue-body.sh` source it, and
`lib.sh` never sources `tracker.sh`. A subset names both files
([extension-points.md](extension-points.md)).

**Unset or empty**: the tracker is GitHub through `gh`, no provider runs, and every `gh` command line
is the one the module issues without this seam. `gh` is a requirement of the scripts only where it
is used: with a provider set, a script asks for `jq` and not for `gh`.

**Answers.** A read answers JSON on stdout, in the field names and values `gh --json` uses
(`state` `OPEN` or `CLOSED`, `stateReason` `COMPLETED` or `NOT_PLANNED`, `labels[].name`, `body`,
`comments[]` with `url`, `author.login`, `authorAssociation`, `body`, `createdAt`), so that the jq a
caller already has serves every provider. Stdout holds the answer and nothing else; whatever the
provider has to say goes to stderr, and a caller keeps the two apart. On a success that stderr is a
notice: the module passes it on to its own stderr and never takes it for a failure. Text is UTF-8. A list is a JSON
array, a count is a bare number, and an operation with nothing to answer writes nothing.

**Field names at the REST call sites.** Some callers read comments, an author's association and the
references of an item through `gh api`, whose answer uses other names: `html_url` for `url`,
`user.login` for `author.login`, `author_association` for `authorAssociation` (`post_once`,
`findings.sh`, `close_participant`, the attendance test, `cites`, `tracker_citers`). The contract
has one shape, the one of this page. A caller's jq at those sites is written against it, and with
no provider the module runs the `gh` command it runs today, unchanged, and translates that answer to
the contract's names before the caller sees it.

**Files.** A body or a comment is a file the caller writes and the provider reads, or the other way
round. It is never a word of the command line, so that no quoting or length limit reaches a body. A
title and a label are short and are words.

**Exit status.**

| Status | Means |
|---|---|
| `0` | the operation ran, and its answer, a negative one included, is on stdout |
| `69` | the provider does not support the operation, or the argument it was given (a reason it cannot record) |
| any other | the operation failed; its reason is the first line of stderr |

A failure that is not the tracker's refusal (a missing tool, a missing credential, no network) starts
that line with `ENVIRONMENT:`, as every step script does, so that the task blocks with a reason a
person can act on.

**A caller that gets 69** fails, naming the operation id and `TRACKER_PROVIDER`, in the step's own way
of failing. It never skips the operation and never goes on as if it had succeeded. The one
operation a step goes on without is `link-item-to-code`. A provider that cannot run at all (the
command is not found, or it is not executable) is a failure of every operation, and the caller says
`ENVIRONMENT: TRACKER_PROVIDER names a command that cannot run`.

**The provider is the consumer's**, outside the companion, like the script behind `PAGES_GATE`. The
companion ships the contract and the caller side.

## The lane seam

A lane (an `agent: claude` step) reaches the operations through a **slot file**: a Markdown file that
maps each operation id to the call that performs it, usually a tool of an MCP server.

**The slots the companion ships.** The default slot, the GitHub one, is written by the types. A slot
for another tracker is a template under `claude-plugin/templates/tracker-slots/`, which a consumer
copies once to `.spoolway/tracker-slots/<name>.md` and edits (see
[extension-points.md](extension-points.md#tracker-slot)); `azure-devops-remote-mcp.md` is the one
there for the remote Azure DevOps MCP server. A shipped slot passes the lint of
`tests/tracker-slot-lint.sh`, and one that cannot say it measured a declaration declares it at its
least verified value.

A lane of another agent (`agent: pi`) shares its prompt with the Claude lanes, so it reads the same
section of the prompt, and it may have no MCP tools. It then uses the default slot, which needs none,
when `TRACKER_SLOT` is empty, and blocks, naming the operation id and the tool call it cannot make,
when `TRACKER_SLOT` names a slot whose entry is a tool call. A `$ ` entry it can run. Unverified:
whether such an agent can reach an MCP server at all; until that is measured, a tracker other than
GitHub reaches it only through the scripts it runs, so through the shell seam.

- `TRACKER_SLOT` in `.spoolway/companion.env`: the path of the slot file, relative to the root of the
  checkout, or absolute.
- `TRACKER_MCP_PREFIX`: the prefix of the tool names of the installed MCP server, such as
  `mcp__plugin_<plugin>_<server>__`. The prefix depends on how the server is installed (plugin,
  server name), so a slot file never carries it: it writes `${TRACKER_MCP_PREFIX}` where the prefix
  goes and the lane substitutes the value.
- A lane reads both the way every key is read: the environment first when set and not empty, then
  the last `KEY=` line of the file `companion_env` reads (`. scripts/spoolway/lib.sh &&
  companion_env TRACKER_SLOT`).

**Unset or empty `TRACKER_SLOT`**: the tracker is GitHub through `gh`, the behaviour every lane has
without a slot. The companion ships that behaviour as the **default slot**, the slot file
`.spoolway/tracker-slots/github.md` (`claude-plugin/spoolway/types/setup/tracker-slots/github.md` in the companion), written
to every consumer by the types like any path no pipeline owns, so a lane with an empty key reads that
file. A consumer whose `.spoolway/types.subset` was written before it shipped does not have the file
until the setup skill reconciles the subset and the types are taken again. A lane that finds it
missing with the key empty is on an unconfigured GitHub consumer: it does not block and does not
fail. It performs the operation with `gh` as the prompt's own wording and options say (the
operation id, the options and the fields it names), and leaves one handoff note, starting
`for a person:`, that `.spoolway/tracker-slots/github.md` is missing from the types the repository
took and that the setup skill adds it. The never-fall-back rule below is for a key that names a slot.

**The slot complements the consumer's tracker doc, and neither replaces the other.** The prompts of
Architecting defer to `docs/agents/issue-tracker.md` ("Wayfinding operations") and
`materializing-triage` to `docs/agents/triage-labels.md`.

- The tracker doc wins on meaning: what an operation is for, which labels the tracker uses and what
  each label means, how a map, its tickets, its blocking edges and its frontier are laid out, and
  how a ticket is claimed. A label string comes from the doc, never from a slot file.
- The slot wins on the call: which tool or command performs an operation id, how its inputs are
  spelled and how its answer is read. Where the doc spells a call itself (a `gh` command, say) and
  `TRACKER_SLOT` is set, the slot's entry is the one a lane runs and the doc's meaning still governs.
- The two never conflict on a fact the other owns. A slot entry that cannot give what the doc asks
  for (a state the doc names, a relation the tracker lacks) is `unsupported` in the slot, and the
  lane blocks.

The prompts that use an operation carry one identical section, "The tracker slot", which says this in
short, and the slot file's own `Declarations` and entries do the rest.

**What a lane does when it cannot.** It blocks, naming the operation id, in a handoff note, and never
falls back to `gh`, which would act on the wrong tracker. It blocks when:

- `TRACKER_SLOT` names a file it cannot read, or `${TRACKER_MCP_PREFIX}` is in an entry it needs and
  the key is empty: an `ENVIRONMENT:` block;
- the section of the operation is missing, or its status is `unsupported`;
- a call fails, or a tool the slot names is not there. The note names the slot's `server:` line,
  because a slot written against another version of the server fails this way.

`link-item-to-code` alone may be missing from the file or `unsupported` in it.

**What a lane says.** A lane that relied on a declaration not at its verified value (see below) says
so in one handoff note, naming the declaration.

### Slot file format

A slot file is Markdown, read by a lane and checkable by a test:

````markdown
# <name of the slot>

Prose: what tracker and server this maps, in whatever words.

## Declarations

- contract: 1
- server: <the server and the version or branch the mapping was written against>
- body-fidelity: exact | normalised | unverified
- marker-survival: verified | unverified
- citation-discovery: verified | unverified
- author-association: verified | unverified
- state-mapping: verified | unverified
- create-idempotence: keyed | search-first | none

## <operation-id>

- status: supported | unsupported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}<tool> {"<argument>": <input>, ...}
  $ <a shell command, for a step that is not a tool>
  ```

- answer: how each field of the operation's output is read from the call's result
- notes: anything the lane must do that the call does not (optional)
````

- One level-two section for every operation id of this page except `link-item-to-code` and
  `capabilities`, each at most once, in any order, spelled as the id. `link-item-to-code` may be
  left out. `capabilities` has no section: `Declarations` is the slot's `capabilities`. The
  `Declarations` section is required. Other sections after them are ignored.
- Inputs are written `<name>` after the names under each operation: `<ref>`, `<container>`,
  `<number>`, `<title>`, `<text>`, `<in>`, `<label>`, `<reason>`, `<kind>`, `<other>`,
  `<other-container>`, `<other-number>`, `<target>`, `<marker>`, `<state>`, `<limit>`, `<since>`,
  `<dir>`, and for a file `<file>`, `<body-file>`, `<comment-file>`, `<before>`, `<after>`.
  `<container>` and `<number>` are those of `<ref>`, and `<other-container>` and `<other-number>`
  those of `<other>`. A comment or body input is the content of the file the lane wrote.
- A `call` block holds one step per line, in order. A line that starts `$ ` is a shell command for the
  Bash tool; any other line is a tool call. A later step may use a field of an earlier answer,
  written `<answer.field>`.
- An input the call cannot carry (a filter the tool lacks) is applied by the lane to what the call
  answers, and the `notes` line says so. It is never ignored.
- An operation with status `unsupported` has no `call`; its `notes` line says why.
- `body-fidelity` here has the meaning below. An entry for `read-body`, `write-body` or
  `body-matches` is a shell command (`$ `) that moves files.

## The six open problems

No tracker other than GitHub is known to give these. The contract does not assume any of them. For
each, an implementation (a provider or a slot file) does one of three things: measures it and
declares it `verified` (or `exact`, `normalised`), declares it `unverified`, or answers 69 for the
operation it would make unsafe. It never assumes the behaviour and never says nothing: a provider
declares through `capabilities`, a slot in `Declarations`.

### 1. Byte-exact body

A tracker may store a body as rich text, converting Markdown on write and back on read. Whether what
reads back is what was written, byte for byte, is not known until measured. The gated write and the
byte-for-byte read-back depend on it.

An implementation measures a round trip of a body holding CRLF and LF line endings, a final newline
and none, bullets, task-list boxes, a table, a fenced code block, non-ASCII text, a hidden marker
line and an empty line run, and declares:

- `exact`: every byte came back.
- `normalised`: what came back differs from what was written, but only in ways the provider can
  state as normalisation rules that keep everything `body-matches` must keep (every word, link,
  heading, bullet, task-list box with its state, `Origin` line and marker line). The provider
  implements `body-matches` with those rules and writes them in `notes`: what the storage turned
  (line endings, escaped raw HTML, a table it does not render) and how the comparison undoes it.
- `unverified`: anything else, or not measured: a round trip that loses or alters something the
  normalisation must keep. `write-body` and `body-matches` answer 69, naming `body-fidelity`;
  `read-body` still answers. No gated edit runs on a body nobody can verify.

A caller with `exact` verifies a write by comparing two reads; with `normalised`, by `body-matches`.
A caller that must check that an edit changed only part of a body (`dod.sh` ticks boxes) builds the
whole expected body itself and asks `body-matches`. It never compares bytes it knows are not exact.

### 2. Survival of the hidden markers

A comment is posted with a `<!-- spoolway-... -->` line so that a rerun can find it and not post it
again. A tracker that converts or sanitises comment text may drop the line, and then the rerun posts
a second time. The implementation posts a comment with a marker, reads it back through
`list-comments`, and declares `marker-survival` `verified` only if the marker is in the `body`
verbatim; if the tracker would drop it, the provider may encode it on write and decode it on read,
which the declaration then covers. `unverified` otherwise.

A caller with `unverified` takes "no comment carries the marker" to mean "cannot tell", relies on its
own record of what it posted (the files a step keeps in the task's scratch space), and names the
declaration in its output. A reply a person would see twice (the
closing reply of `feeding-back.sh`) is recorded before it is attempted, so a retry after a refused
close closes without it rather than posting it again.

The declaration covers the marker only. The text of a comment is not promised to read back equal, so
a caller never finds its earlier comment by comparing a whole body. `close_run_reports` of `merge.sh`
does so today (`any(.comments[]?; .body == $c)`, the "partly corrected" comment); with a provider
the comment carries the line `<!-- spoolway-partly-corrected: <ticket URL> -->` after its text and
the caller looks for that line (`tracker_comment_once`).

### 3. The citation timeline

GitHub records every cross reference an item receives
([timeline events](https://docs.github.com/en/rest/issues/timeline)), which is how `tracker_citers`
finds the items that cite a run report or a participant item. No tracker is known to give an equivalent. The
implementation of `list-citations` says how it finds the items, in `notes` (the tracker's own record
of references, a search for the item's URL in bodies and comments, or both), and declares
`citation-discovery` `verified` only after creating one item that cites another and finding it
through the operation, in a body and in a comment. When it cannot, it declares `unverified`, or
answers 69.

A caller with `unverified` or a 69 closes nothing on what `list-citations` answered, the closing
safety net and the closing of participant items included, and names the declaration. An absent citer
is not proof of none. In `feeding-back.sh` the counts comment carries that note, and `select` leaves
the report out and says why.

### 4. Author association

`tracker_origin_urls` reads an `Origin` list only when the team wrote it, and Feeding-back counts a
thread as attended when the team commented on it. The trust comes from `authorAssociation`
([GitHub's enumeration](https://docs.github.com/en/graphql/reference/enums#commentauthorassociation)):
`OWNER`, `MEMBER` or `COLLABORATOR` for the team that may write in the container, `NONE` for a
verified outsider. The implementation maps its own notion (who may write in the container) onto them,
says how in `notes`, and declares `author-association` `verified` after reading the value of an
author with write access and of one without. When it cannot tell, it declares `unverified` and
answers `null`: never a team value on a guess.

A caller treats `null` as not the team. It names the declaration, and a step that would act on a
team's text (tie a mirror, close a participant item) does not: with the declaration not `verified`,
`feeding-back.sh` writes no `Origin` list on a mirror, closes no participant issue, and says so in the
counts comment. An acknowledgement it posts on a thread it cannot place the team's comments on is
the one step it still takes, and the declaration is named.

### 5. State and reason

The tracker has its own states, and the callers use two: `OPEN` and `CLOSED`, with `COMPLETED` and
`NOT_PLANNED` for the reason, and `REOPENED` for an open item that came back. The implementation maps
by the tracker's state category (Azure DevOps documents
[workflow and state categories](https://learn.microsoft.com/en-us/azure/devops/boards/work-items/workflow-and-state-categories)),
never by the visible name of a state, which a process may rename,
says in `notes` which category gives which value, and declares `state-mapping` `verified` after
closing one item under each reason and reopening it, and reading all three. A state that maps to no
value is a failure of the read, never a guess. A close whose reason the tracker cannot record is a
69 for that reason.

A caller with `unverified` reads a missing reason as "closed without a reason", never as completed,
and names the declaration. A step that needs a reason to close fails. A reopened issue cannot be
told from one that was not either, so `feeding-back.sh` closes no participant issue then.

`tracker_close_issue` applies this as follows: with `unverified`, a close under `completed` goes
ahead, because the worst a provider can do with it is record the item closed without a reason, and
the `read-state` that ends the sequence still has to read `CLOSED`; a close under `not planned` is
refused with nothing closed, because the provider may record it as completed. Either way the note
names the declaration. Any other reason is refused whatever the declaration.

### 6. Idempotent create

`create-item` is run again after a failure the caller could not read the outcome of. The
implementation says how a second create is avoided, in `create-idempotence`: `keyed` (the tracker
refuses a second item for one key, and the provider derives the key from `--marker`), `search-first`
(it looks for an item carrying the marker, then creates: two runs at once may both create), or
`none` (it ignores `--marker`).

A caller with `search-first` or `none` keeps the search before it creates that its step makes today,
and names the declaration. The marker of a create is unique to what it creates, so that one search
for it cannot find another item of the run: a run report and the digest the same run opens share the
run id, and neither marker is that bare id.

## What a caller does with a declaration

A declaration not at its verified value is the caller's to report and the provider's to have stated.
Four rules hold for every caller:

- It never silently runs on an assumed behaviour: its output names the declaration it worked under.
- It takes no destructive step (a close, a label removal, a tie between items) on evidence that a
  declaration leaves unverified.
- A 69 is a failure naming the operation, except for `link-item-to-code`.
- With none of the keys set there is no provider, and the lanes read the default slot, whose
  declarations are GitHub's reference behaviour (all at their verified values, `create-idempotence`
  `none`): the callers use `gh`.
