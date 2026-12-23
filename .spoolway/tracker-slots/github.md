# GitHub issues through gh

The default tracker slot: it maps every operation of the tracker slot contract (`docs/tracker-slot.md`
of the companion) to the `gh` command the lane prompts always used, so a lane with no `TRACKER_SLOT`
behaves as it did before the slot existed. It needs no MCP server and no `TRACKER_MCP_PREFIX`. Pull
requests are not an operation of the contract and stay with `gh pr`.

How an entry reads its inputs. A `<ref>` is the item's URL, passed to `gh` as it is; a ref written
`<container>#<number>` is passed as `<number>` with `--repo <container>`. `<container>` and
`<number>` of a ref are the `owner/repo` and the last segment of its URL. `<other-container>` and
`<other-number>` are the same for `<other>`.

## Declarations

The four `verified` values are the reference behaviour of GitHub, the one the contract and the step
scripts already rely on, with the shapes captured in `tests/fixtures/gh` of the companion; none of
them was measured again for this file.

- contract: 1
- server: gh, the GitHub CLI; no MCP server
- body-fidelity: exact
- marker-survival: verified
- citation-discovery: verified
- author-association: verified
- state-mapping: verified
- create-idempotence: none

## parse-ref

- status: supported
- call:

  ```text
  $ . scripts/spoolway/lib.sh && issue_url '<text>' && issue_repo '<text>'
  ```

- answer: valid when `issue_url` succeeds; `url` is the text, `container` is what `issue_repo` prints, `owner` its part before the `/` and `number` the last segment of the URL
- notes: a text written `<container>#<number>` is valid and its `url` is `https://github.com/<container>/issues/<number>`; a pull request URL, a bare number and any other text are not references

## resolve-container

- status: supported
- call:

  ```text
  $ cd '<dir>' && gh repo view --json nameWithOwner --jq .nameWithOwner
  ```

- answer: `container` is the line printed and `owner` its part before the `/`
- notes: the caller reads its own key (`RUN_REPORT_REPO`, `FINDINGS_REPO`, `MATERIALIZING_REPO`) first

## whoami

- status: supported
- call:

  ```text
  $ gh api user --jq .login
  ```

- answer: `login` is the line printed

## item-exists

- status: supported
- call:

  ```text
  $ gh issue view <ref> --json number --jq .number
  ```

- answer: `exists` is true when the command succeeds
- notes: a not-found answer is `false`; any other failure (no network, no credential) is a failure of the operation, never `false`

## read-state

- status: supported
- call:

  ```text
  $ gh issue view <ref> --json state,stateReason
  ```

- answer: `state` and `stateReason` as printed; an empty `stateReason` is `null`

## read-labels

- status: supported
- call:

  ```text
  $ gh issue view <ref> --json labels
  ```

- answer: `labels`, each with its `name`

## read-thread

- status: supported
- call:

  ```text
  $ gh issue view <ref> --json url,number,title,state,stateReason,labels,body,createdAt,updatedAt,author,comments
  ```

- answer: the object as printed; `comments` are oldest first, each with `url`, `author.login`, `authorAssociation`, `body` and `createdAt`; an empty `stateReason` is `null`
- notes: `gh issue view` has no association for the item's author; none of the lane prompts reads it, and a caller that needs it runs `gh api repos/<container>/issues/<number> --jq .author_association`. A prompt that exports the item to a file may write the export `gh` makes, `gh issue view <ref> --comments > <file>`, which is the export the prompts wrote before the slot

## list-comments

- status: supported
- call:

  ```text
  $ gh api repos/<container>/issues/<number>/comments --paginate --slurp | jq '[.[][] | {url: .html_url, author: {login: .user.login}, authorAssociation: .author_association, body: .body, createdAt: .created_at}]'
  ```

- answer: a JSON array of comments, oldest first, across every page, each with `url`, `author.login`, `authorAssociation`, `body` and `createdAt`
- notes: a caller that needs only who commented keeps the field it needs, for example `| jq -r '.[].authorAssociation'`, so that no comment body reaches the lane

## read-body

- status: supported
- call:

  ```text
  $ scripts/spoolway/issue-body.sh read <ref> <container> <file>
  ```

- answer: the body is in `<file>`, byte for byte, and nothing is printed
- notes: never `gh issue view --json body --jq .body`, which adds a newline per read

## write-body

- status: supported
- call:

  ```text
  $ scripts/spoolway/issue-body.sh write <ref> <container> <before> <after>
  ```

- answer: exit 0 means the body still read as `<before>`, was replaced with `<after>` and reads back as `<after>`
- notes: this entry is the gated write, so the lane needs no gate of its own; the script's exit 1 says why on stderr

## body-matches

- status: supported
- call:

  ```text
  $ . scripts/spoolway/lane-env.sh && scripts/spoolway/issue-body.sh read <ref> <container> "$SPOOLWAY_SCRATCH/body.now.md" && cmp "$SPOOLWAY_SCRATCH/body.now.md" <file>
  ```

- answer: `matches` is true when the command exits 0
- notes: `body-fidelity` is `exact`, so the comparison is byte for byte

## comment

- status: supported
- call:

  ```text
  $ gh issue comment <ref> --body-file <body-file>
  ```

- answer: `url` is the line printed

## edit-labels

- status: supported
- call:

  ```text
  $ gh issue edit <ref> --add-label <label> --remove-label <label>
  ```

- answer: nothing is printed
- notes: pass `--add-label` and `--remove-label` as often as needed and leave out the one that does not apply; a label the repository lacks makes `gh` fail, and the slot never creates one

## close-item

- status: supported
- call:

  ```text
  $ gh issue close <ref> --reason <reason> --comment "$(cat <comment-file>)"
  ```

- answer: nothing is printed
- notes: `gh` writes the reason `not-planned` as `"not planned"`; leave out `--comment` when there is no comment file; the comment is posted before the close, and a refused close says so on stderr

## count-children

- status: supported
- call:

  ```text
  $ gh api "repos/<container>/issues/<number>/sub_issues?per_page=100" --jq length
  ```

- answer: the number printed
- notes: counts at most 100 children, which is enough to tell zero from more

## create-item

- status: supported
- call:

  ```text
  $ gh issue create --repo <container> --title <title> --body-file <body-file> --label <label>
  ```

- answer: `url` is the line printed, `number` its last segment, and `created` is true
- notes: pass `--label` as often as needed and leave it out when there is none; a label the repository lacks makes `gh` fail. `<marker>` is not used, so `create-idempotence` is `none`: the caller searches before it creates

## link-items

- status: supported
- call:

  ```text
  $ gh api repos/<container>/issues/<number> --jq '{id: .id}'
  $ gh api -X POST repos/<other-container>/issues/<other-number>/sub_issues -F sub_issue_id=<answer.id>
  $ gh api repos/<other-container>/issues/<other-number> --jq '{id: .id}'
  $ gh api -X POST repos/<container>/issues/<number>/dependencies/blocked_by -F issue_id=<answer.id>
  ```

- answer: nothing is printed
- notes: both relations take the numeric `id` of an issue, which is not its number. For `<kind>` `child-of` run the first two steps, for `blocked-by` the last two. `<answer.id>` is the id printed by the step before it. Both work across repositories. Unverified: whether linking a pair already linked answers success

## search-items

- status: supported
- call:

  ```text
  $ gh issue list --repo <container> --state <state> --search "<text> in:<in> sort:created-desc" --label <label> --limit <limit> --json number,url,title,state,stateReason,labels,createdAt,updatedAt
  ```

- answer: the array as printed, newest created first
- notes: `--in title` and `--in body` are `in:title` and `in:body`; for `--in any` leave out `in:<in>`, which makes GitHub search the title, the body and the comments, a wider answer than the contract asks and one it allows; `--created-since <since>` adds `created:>=<since>` to the search text; `--with-body` adds `body` to the fields of `--json`; pass `--label` once for each label and leave it out when there is none; the default of `<state>` is `open` and of `<limit>` is 30. A caller that reads metadata only keeps the fields it needs from the answer, for example `| jq '[.[] | {number, url, labels, state, createdAt, updatedAt}]'`, so that no title reaches the lane

## list-items

- status: supported
- call:

  ```text
  $ gh issue list --repo <container> --state <state> --label <label> --limit <limit> --json number,url,title,state,stateReason,labels,createdAt,updatedAt
  $ gh api "repos/<container>/issues/<number>/sub_issues?per_page=100" --paginate --slurp | jq '[.[][] | {number, url: .html_url, title, state: (.state | ascii_upcase), stateReason: (.state_reason | if . then ascii_upcase else null end), labels: [.labels[] | {name}], createdAt: .created_at, updatedAt: .updated_at}]'
  ```

- answer: the array as printed, newest created first
- notes: for a `<container>` run the first step; for `--child-of <ref>` run the second, with the container and number of that ref, and apply `<state>`, `<label>`, `<since>` and `<limit>` to its answer yourself, since it takes none. `--created-since <since>` adds `--search "created:>=<since>"` to the first step; `--with-body` adds `body` to its `--json` fields; pass `--label` once for each label and leave it out when there is none; the default of `<state>` is `open` and of `<limit>` is 30. A caller that reads metadata only keeps the fields it needs from the answer, for example `| jq '[.[] | {number, url, labels, state, createdAt, updatedAt}]'`, so that no title reaches the lane

## list-citations

- status: supported
- call:

  ```text
  $ gh api repos/<container>/issues/<number>/timeline --paginate --jq '.[] | select(.event == "cross-referenced") | .source.issue | select(. != null and .pull_request == null) | {url: .html_url, number: .number}'
  ```

- answer: one `{url, number}` object per line; the list is those objects
- notes: leave out the item's own URL. These are the cross references GitHub records; a caller reads each candidate to see whether it cites the item

## link-item-to-code

- status: unsupported
- notes: on GitHub a mention in the pull request body does it, and the `github.sh` hook leaves its marker on the pull request; no operation runs
