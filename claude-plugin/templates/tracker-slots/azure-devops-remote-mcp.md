# Azure DevOps issues through the remote MCP server

A tracker slot for the issue tracker of Azure DevOps, served by the
[remote Azure DevOps MCP server](https://learn.microsoft.com/en-us/azure/devops/mcp-server/remote-mcp-server?view=azure-devops)
that Microsoft hosts. It maps the operations of the tracker slot contract (`docs/tracker-slot.md` of
the companion) to that server's tools. It is a template: a consumer copies it once to
`.spoolway/tracker-slots/azure-devops-remote-mcp.md`, edits it and owns it from then on, sets
`TRACKER_SLOT` to that path and `TRACKER_MCP_PREFIX` to the prefix of the tool names of the server as
it installed it. Nothing updates the copy: `setup bump` prints the diff when this template changes.
Pull requests and CI are not an operation of the contract and stay where they are.

**What this slot is for.**

- Azure DevOps Services only, not Azure DevOps Server. The remote server is a service Microsoft
  hosts for Azure DevOps Services organisations; it does not serve an Azure DevOps Server
  collection, and this slot cannot be used against one.
- Authentication is Microsoft Entra ID. The organisation must be backed by an Entra tenant, and the
  client has to be able to sign in with Entra ID; the page says what a client such as Claude Code
  needs to register. The server's access is bounded by delegated OAuth scopes and, under them, by
  the signed-in person's own permissions: the work item read scope serves the reads below and the
  write scope the writes.
- The parameters are undocumented. The page documents the tools and, for the consolidated ones, their
  `action` values, and the headers that filter the tools; it documents no other parameter. Every
  argument name in a call below other than `action` is unverified. Each comes from, or is inferred
  from, the source and docs of the [local server](https://github.com/microsoft/azure-devops-mcp), a reference without
  guarantee: its tools are not the remote ones (its work item query has a `wiql` action where the
  remote has a separate tool, and it has tools the remote page does not list). A call whose
  arguments the server refuses fails, and the lane blocks naming the `server:` line.
- The slot follows the page as it read on 2026-12-16, including what a first guess at the tools
  would miss: the page lists more `action` values than the obvious reads and writes (`my`,
  `list_revisions`, `get_type`, `update_batch`, `add_child`, `unlink`, and the query actions `get`,
  `search` and `list`), and it puts WIQL in its own tool for Insiders only. The page itself says its
  list may lag the server.

**How a call reads its inputs.** The server is configured with the organisation in its address, so
no call names it, and a reference whose organisation is another one is not served: the lane blocks
naming the operation. A `<container>` is `<organisation>/<project>`, its owner is the organisation,
and an item's canonical URL is `https://dev.azure.com/<organisation>/<project>/_workitems/edit/<number>`.
In a `project` argument, in a WIQL string and wherever a call says `<container>`, only the project
(the text after the first `/`) is meant, as the project name the server takes; every call passes it,
because a call that omits it may make the server ask a question a lane cannot answer. `<number>` is
the work item's id.

**Toolsets.** The calls need the `core` tools, always on, and the `wit` toolset; `list-items` needs
the Insiders header too, and a server started read-only has no write tool, so every entry that
writes blocks there. A tool a call names that the server does not offer blocks the lane naming the
operation and the `server:` line.

**What a tool call cannot do.** Its whole result reaches the lane. The GitHub slot narrows a metadata
read with `jq` so that no title or comment body enters the lane; a tool call has no such step, so a
prompt rule that depends on it ("the title is never read") cannot hold through this slot as a
barrier: it is an instruction to ignore text the lane has already read. The nearest projection is
`get_batch` with `fields` that leave out the title and the body (the local server has that argument;
unverified here), after a query that returns ids only; it is what `list-items` below does. A search
(`search-items`) answers titles, a comment read answers every comment body, and neither can be
narrowed. A consumer whose prompt rule must hold as a barrier serves those reads by a provider
through the shell seam, or accepts that it is a prompt rule.

**Bodies.** `read-body`, `write-body` and `body-matches` are shell commands that move files, never
a tool call, as the contract says: a lane that copied a body through its own context could not be
byte-exact. They go through `issue-body.sh`, which asks the provider `TRACKER_PROVIDER` names; the
provider is the consumer's, outside the companion, and this slot ships none. A consumer with this
slot and no provider gets no body operation: each entry first checks that `TRACKER_PROVIDER` is not
empty and stops when it is, because without it `issue-body.sh` falls back to `gh` and asks GitHub
about an item that lives elsewhere. `body-fidelity` is `unverified` here, so a lane blocks before it
writes a body even with a provider, naming the declaration, and the provider's own `write-body` and
`body-matches` answer 69 until someone measures a round trip. The prompts of the Architecting
pipeline call `issue-body.sh` themselves whatever a slot says, so with no provider they reach `gh`.
`gh` refuses a canonical Azure DevOps URL as an issue (measured: `invalid issue format`), but a bare
number with a container would ask GitHub for a repository of that name: pass the canonical URL as the
reference, and set a provider before a lane edits a body.

## Declarations

None of these was measured: there is no Azure DevOps Services organisation to measure against where
this template is written, so every declaration is at its least verified value. A consumer that
measures one, following the open problems of the contract, raises it in its own copy.

- contract: 1
- server: the remote Azure DevOps MCP server, hosted by Microsoft, as its tool list read on 2026-12-16 (the page's own update date was 2026-11-24); no local server
- body-fidelity: unverified
- marker-survival: unverified
- citation-discovery: unverified
- author-association: unverified
- state-mapping: unverified
- create-idempotence: none

## parse-ref

- status: supported
- call:

  ```text
  $ printf '%s\n' '<text>' | sed -nE 's|^https://dev\.azure\.com/([^/ ]+)/([^/ ]+)/_workitems/edit/([0-9]+)/?$|\1 \2 \3|p; s|^([^/ #]+)/([^/ #]+)#([0-9]+)$|\1 \2 \3|p'
  ```

- answer: valid when the command prints a line of three words, the organisation, the project and the number; `url` is `https://dev.azure.com/<organisation>/<project>/_workitems/edit/<number>`, `container` is `<organisation>/<project>`, `owner` the organisation and `number` the number; nothing printed means not a reference
- notes: syntactic, no network and no tool. A text written `<container>#<number>` is valid. The project keeps the spelling it has in the text, percent-encoded when the URL encodes it; decode it to pass it as a `project` argument. Not references: a pull request URL, a bare number, a board or backlog URL, and the older `visualstudio.com` address of an organisation (a consumer that uses it adds its pattern here)

## resolve-container

- status: supported
- call:

  ```text
  $ git -C '<dir>' remote get-url origin | sed -nE 's|^https://([^@/]+@)?dev\.azure\.com/([^/]+)/([^/]+)/_git/.*|\2 \3|p; s|^[^@]+@ssh\.dev\.azure\.com:v3/([^/]+)/([^/]+)/.*|\1 \2|p'
  ${TRACKER_MCP_PREFIX}core_list_projects {"projectNameFilter": "<answer.project>"}
  ```

- answer: `container` is `<organisation>/<project>` from the line the first step prints, kept only when the project is in the second step's list; `owner` is the organisation
- notes: the caller reads its own key first. The first step prints nothing for a checkout whose `origin` is not an Azure Repos remote, and the operation then fails, so the caller says which key would have named the container; a project is never guessed from the list, which only confirms one. The filter matches partly, so compare the names whole and case-insensitively. A repository can live in a different project than its issues: the key says so then

## whoami

- status: unsupported
- notes: the page lists no tool that answers the identity the server acts as. `wit_work_item` with `my` answers work items relevant to the person, and `core_list_group_members` answers group members and is for Insiders only; neither answers who the writes are recorded under, and reading it from a comment the provider posts would be a side effect. Only a shell step (`feeding-back.sh`) asks for it, so a lane loses nothing; a provider that knows its identity serves it

## item-exists

- status: supported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get", "project": "<container>", "id": <number>, "fields": ["System.Id"]}
  ```

- answer: `exists` is true when the call returns the item
- notes: unverified how the server says an item is absent. Only an answer that plainly says the item does not exist is `false`; an authentication, permission, network or any other error is a failure of the operation, never `false`. Only a shell step asks for this operation

## read-state

- status: supported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get", "project": "<container>", "id": <number>, "fields": ["System.WorkItemType", "System.State"]}
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get_type", "project": "<container>", "workItemType": "<answer.type>"}
  ```

- answer: the state category of the item's `System.State`, as the second step lists the states of the type, gives `state` and `stateReason`: `Proposed` and `InProgress` are `OPEN` with `null`; `Resolved` is `OPEN` with `null`, the choice that never reports a closed item that a person may still be working on; `Completed` is `CLOSED` with `COMPLETED`; `Removed` is `CLOSED` with `NOT_PLANNED`
- notes: by category, never by the name of the state, which a process may rename or translate, and never by the `System.Reason` field. `<answer.type>` is the work item type the first step answers. Unverified: that `get_type` lists each state with its category. When it does not, or the state is in no category, or the category is none of the five, the read fails: a state is never guessed. A reopened item, which the contract tells by `REOPENED`, is not told apart: it reads `OPEN` with `null`, and `list_revisions` would be the way to look. Read the type's states once per type in a run

## read-labels

- status: supported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get", "project": "<container>", "id": <number>, "fields": ["System.Tags"]}
  ```

- answer: `labels`, each with its `name`: the tags, which the field holds as one string joined by `;`, split, trimmed and without empty parts; an item with no tags has an empty list
- notes: a tag is free-form and case-insensitive, so compare labels without case

## read-thread

- status: supported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get", "project": "<container>", "id": <number>, "fields": ["System.WorkItemType", "System.Title", "System.State", "System.Tags", "System.Description", "System.CreatedDate", "System.ChangedDate", "System.CreatedBy"]}
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get_type", "project": "<container>", "workItemType": "<answer.type>"}
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "list_comments", "project": "<container>", "workItemId": <number>}
  ```

- answer: the object of the contract. `url` and `number` are the item's; `title`, `labels` and the dates are the fields' (`createdAt` and `updatedAt` as ISO 8601 UTC with a trailing `Z`); `state` and `stateReason` are as `read-state`; `body` is the description as Markdown; `author.login` is the creator in the form the comments carry theirs; `authorAssociation` is `null`; `comments` are as `list-comments`
- notes: the page documents no result shape: the field names here are those of Azure DevOps work items, which the local server's reference returns as they are. The description may be HTML, and the lane then writes it as Markdown, keeping every heading, `- ` bullet, task-list box with its state and marker line (`<!-- spoolway-... -->`); that it survives is `marker-survival`, unverified. `authorAssociation` is `null` for the item and for every comment, because no documented call says whether an author may write in the project (`core_list_group_members` lists group members and is for Insiders only; it was not measured): a caller treats `null` as not the team, and `author-association` says so. For the author, use the same one of the display name and the unique name for the item and for the comments, so that they compare

## list-comments

- status: supported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "list_comments", "project": "<container>", "workItemId": <number>}
  ```

- answer: a JSON array, oldest first, each comment with `url`, `author.login`, `authorAssociation`, `body` and `createdAt`; `authorAssociation` is `null`
- notes: unverified: how the server pages a long thread (the local server takes a `top` and a `continuationToken`); the lane reads every page, and a page that fails is a failure of the operation, never a shorter list. `url` is the item's canonical URL, because the address a comment has of its own is not of the form the contract takes for one. A comment is HTML or Markdown as it was posted; the lane answers Markdown. A caller that looks for a marker takes `contains` over `body`; that it is kept is `marker-survival`, unverified

## read-body

- status: supported
- call:

  ```text
  $ . scripts/spoolway/lib.sh && [ -n "$(companion_env TRACKER_PROVIDER)" ]
  $ scripts/spoolway/issue-body.sh read <ref> <container> <file>
  ```

- answer: the body is in `<file>`, byte for byte, and nothing is printed
- notes: needs a provider, see Bodies above. The first step fails when `TRACKER_PROVIDER` is empty: the lane blocks naming `read-body` and `TRACKER_PROVIDER`, and does not run the second, which would ask `gh`. Pass the canonical URL as `<ref>`. Never read the description through a tool call and write it out

## write-body

- status: supported
- call:

  ```text
  $ . scripts/spoolway/lib.sh && [ -n "$(companion_env TRACKER_PROVIDER)" ]
  $ scripts/spoolway/issue-body.sh write <ref> <container> <before> <after>
  ```

- answer: exit 0 means the body still read as `<before>`, was replaced with `<after>` and reads back as `<after>`
- notes: with `body-fidelity` `unverified`, as declared here, the lane does not run this entry: it blocks before it writes, naming `body-fidelity`, and a provider that has not verified it refuses the write too. A consumer that measures a round trip and has a provider that declares `exact` or `normalised` raises the declaration in its copy. The first step fails when `TRACKER_PROVIDER` is empty, as in `read-body`

## body-matches

- status: supported
- call:

  ```text
  $ . scripts/spoolway/lib.sh && [ -n "$(companion_env TRACKER_PROVIDER)" ]
  $ bash -c "$(. scripts/spoolway/lib.sh; companion_env TRACKER_PROVIDER) \"\$@\"" tracker-provider body-matches <ref> <file>
  ```

- answer: `matches` is the boolean of the JSON the provider prints
- notes: it is the provider's own comparison, the way the seam calls it, because with an `unverified` `body-fidelity` a byte comparison of two reads would claim what nobody measured. `<file>` is an absolute path. With `unverified` the provider answers 69, naming the declaration, and the lane blocks. The first step fails when `TRACKER_PROVIDER` is empty, as in `read-body`

## comment

- status: supported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}wit_work_item_comment_write {"action": "add", "project": "<container>", "workItemId": <number>, "text": "<body-file>", "format": "Markdown"}
  ```

- answer: `url` is the item's canonical URL
- notes: `text` is the content of the file. Unverified: that the server takes `format` `Markdown` for a comment, and that a `<!-- spoolway-... -->` line in it comes back from `list-comments` verbatim (`marker-survival`). A lane that gets no answer does not assume nothing was posted: it reads the comments and looks for its marker, or says it cannot tell. Never use the `update` action: a comment is never edited

## edit-labels

- status: supported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get", "project": "<container>", "id": <number>, "fields": ["System.Tags"]}
  ${TRACKER_MCP_PREFIX}wit_work_item_write {"action": "update", "project": "<container>", "id": <number>, "updates": [{"op": "test", "path": "/rev", "value": <answer.rev>}, {"op": "replace", "path": "/fields/System.Tags", "value": "<answer.tags>"}]}
  ```

- answer: nothing is printed
- notes: the tags of an item are one string, so an edit reads, merges and replaces. `<answer.tags>` is the tags the first step read, with each `--add` label added and each `--remove` label removed, case-insensitively, joined by `; `, and `<answer.rev>` is the revision the first step read. The `test` on `/rev` is the local server's guard against a write that races another; unverified on the remote server, and when it fails the lane reads again once and then fails. A label already on the item and a label not on it make no change and succeed. Azure DevOps tags are free-form, so the server may create a tag; a person without the right to do so gets a refusal, which is a failure, and nothing is assumed applied

## close-item

- status: supported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get", "project": "<container>", "id": <number>, "fields": ["System.WorkItemType", "System.State"]}
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get_type", "project": "<container>", "workItemType": "<answer.type>"}
  ${TRACKER_MCP_PREFIX}wit_work_item_comment_write {"action": "add", "project": "<container>", "workItemId": <number>, "text": "<comment-file>", "format": "Markdown"}
  ${TRACKER_MCP_PREFIX}wit_work_item_write {"action": "update", "project": "<container>", "id": <number>, "updates": [{"op": "replace", "path": "/fields/System.State", "value": "<answer.state>"}]}
  ```

- answer: nothing is printed
- notes: the reason is a state category, as `read-state` maps them: `<reason>` `completed` closes into the state of category `Completed` of the type, `not-planned` into the one of category `Removed`; `<answer.state>` is that state's name, read from the second step. The reason is never written in `System.Reason`. When the type has no state of the category (a process may have none), the reason cannot be recorded and the lane blocks naming it, never closing under the other one; the same when the category has more than one state, since the lane does not choose. Leave out the third step when there is no comment file; it is posted before the close, and a refused close says in the handoff note whether the comment was posted. Unverified: that the transition from the item's state to the closing one is allowed, which a rule of the process may refuse. The caller runs the rest of the closing sequence (`edit-labels` and `read-state`)

## count-children

- status: supported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get", "project": "<container>", "id": <number>, "expand": "Relations"}
  ```

- answer: the number of relations of the item whose type is the forward hierarchy link, `System.LinkTypes.Hierarchy-Forward`, printed as a number
- notes: derived from the relations, unverified: the page does not say the tool returns them with that `expand`, nor in what shape. When the relations are not in the answer the lane blocks, and does not answer `0`. Only a shell step asks for this operation

## create-item

- status: supported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}wit_work_item_write {"action": "create", "project": "<container>", "workItemType": "SET-WORK-ITEM-TYPE", "fields": [{"name": "System.Title", "value": "<title>"}, {"name": "System.Description", "value": "<body-file>", "format": "Markdown"}, {"name": "System.Tags", "value": "<label>"}]}
  ```

- answer: `url` is the canonical URL of the id the call answers, `number` that id, and `created` is true
- notes: replace `SET-WORK-ITEM-TYPE` in your copy by the work item type your process opens issues as, which the contract has no input for and a process decides: a lane that finds the text still there blocks naming `create-item`. `value` of the description is the content of the file; `format` `Markdown` is the local server's argument, unverified here, and so is whether the description field stores it as Markdown. `System.Tags` is all the labels joined by `; `, and the field is left out when there are none. `<marker>` is not used, so `create-idempotence` is `none`: the caller searches before it creates, and the search index may not hold an item created a moment ago (unmeasured), which a second run would then duplicate

## link-items

- status: supported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get", "project": "<container>", "id": <number>, "expand": "Relations"}
  ${TRACKER_MCP_PREFIX}wit_work_item_link_write {"action": "link", "project": "<container>", "updates": [{"id": <number>, "linkToId": <other-number>, "type": "parent"}]}
  ${TRACKER_MCP_PREFIX}wit_work_item_link_write {"action": "link", "project": "<container>", "updates": [{"id": <number>, "linkToId": <other-number>, "type": "predecessor"}]}
  ```

- answer: nothing is printed
- notes: run the first step, then the second for `<kind>` `child-of` and the third for `blocked-by`. If the first step shows the relation already there, make no call and succeed, so that a lane that comes back to a half-done run links again. The two links are a mapping and not the tracker's own words: Azure DevOps has a parent and child relation, and no relation called blocked by, so `blocked-by` is its dependency relation, predecessor and successor, with `<other>` the predecessor of `<ref>`; a process or a tracker doc that wants another (a related link and a tag, say) changes the third step. Unverified: which side of the pair each `type` puts the item on. After the call the lane reads the relations of `<ref>` again and checks that `<other>` is its parent, or its predecessor; when the direction is the other, it removes the link with the `unlink` action and blocks naming `link-items`. `<other>` in another project of the organisation is served if the server resolves its id there (unverified); in another organisation it is not

## search-items

- status: supported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}search_workitem {"searchText": "<text>", "project": ["<container>"], "top": <limit>}
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get_batch", "project": "<container>", "ids": <answer.ids>, "fields": ["System.Title", "System.State", "System.WorkItemType", "System.Tags", "System.CreatedDate", "System.ChangedDate"]}
  ```

- answer: the items of the second step, in the contract's fields (`number` the id, `url` canonical, `state` and `stateReason` as `read-state`, `labels` as `read-labels`, `createdAt` and `updatedAt` the dates), newest created first; `<answer.ids>` is the ids of the hits
- notes: the lane applies what the tool lacks, on the second step's answer. `--state` by category (the tool's own state filter takes state names, which a process renames), `--label` on the tags, `--created-since <since>` on the creation date, `--in title` or `--in body` by adding the field and testing it, and the sort. As it drops hits, it reads further pages (the local server's `skip` argument, unverified) until it has `<limit>` items or the search has no more, so the list is not short because of its own filter; a page that cannot be read is a failure. Add `System.Description` to the fields for `--with-body`. The search answers by word and may hold more than the phrase, which the contract allows. The tool is a search over an index, unmeasured for how soon an item is in it. It answers titles, so a rule that says a title is never read cannot hold through it

## list-items

- status: supported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}wit_query_by_wiql {"wiql": "SELECT [System.Id] FROM WorkItems WHERE [System.TeamProject] = '<container>' ORDER BY [System.CreatedDate] DESC", "top": <limit>}
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get_batch", "project": "<container>", "ids": <answer.ids>, "fields": ["System.State", "System.WorkItemType", "System.Tags", "System.CreatedDate", "System.ChangedDate"]}
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get", "project": "<container>", "id": <number>, "expand": "Relations"}
  ```

- answer: as `search-items`, from the second step, newest created first; `number` the id, `url` canonical, `state` and `stateReason` as `read-state`, `labels` as `read-labels`, and a `title` only when the lane adds the field
- notes: for a `<container>` run the first two steps; for `--child-of <ref>` run the third, with the container and number of that ref, take the ids of the relations of its forward hierarchy type as `<answer.ids>`, and run the second with them. The WIQL tool is available only to Insiders (the header `X-MCP-Insiders` of the page), and its argument names are unverified: without it the tool is not there and the lane blocks naming `list-items` and the `server:` line. Add to the `WHERE` of the first step `AND [System.Tags] CONTAINS '<label>'` for each `--label` and `AND [System.CreatedDate] >= '<since>'` for `--created-since`; for `--state`, whether WIQL can filter by state category is unverified, so read the states of the types (as `read-state`) and keep the items by category yourself. Leave out the title: the second step asks for no `System.Title`, and the first answers ids only, so a caller that reads metadata only gets it with no title; add `System.Title` to the fields when a caller needs it and `System.Description` for `--with-body`. The default of `<state>` is `open` and of `<limit>` is 30. When the first step answers fewer items than the query holds, and the tool says so, the lane fails and does not answer the short list

## list-citations

- status: supported
- call:

  ```text
  ${TRACKER_MCP_PREFIX}wit_work_item {"action": "get", "project": "<container>", "id": <number>, "expand": "Relations"}
  ${TRACKER_MCP_PREFIX}search_workitem {"searchText": "<ref>", "top": 100}
  ```

- answer: a list of `{url, number}`: the work items on the other end of the relations of the first step, and the hits of the second whose text names the item's URL, without the item itself
- notes: this is how the lane can look, not a record of every reference: the page documents nothing like the cross reference timeline of GitHub. Whether a mention in a body or in a comment becomes a relation, and whether the search indexes comments, are not known, so the answer may be partial and `citation-discovery` is `unverified`: a caller then closes nothing on it. Read further pages while the search has them; a page that cannot be read is a failure

## link-item-to-code

- status: unsupported
- notes: the page lists `link_to_pull_request` and `add_artifact_link` of `wit_work_item_link_write`, for Azure Repos pull requests, branches and commits, and they take project and repository ids that no operation of this slot finds; and the pipelines keep pull requests on GitHub, which those actions do not serve. Code on GitHub is tied from the pull request side, by the item's number written in its body, if the consumer connected Azure Boards to GitHub (unmeasured). No operation runs; a consumer whose code is on Azure Repos writes this entry in its copy after measuring a call

## What this template leaves open

Everything below is the contract's open problems, declared at their least verified value above.
Measure them against a real organisation before relying on them: a round trip of a body (1),
a marker in a comment (2), a citation in a body and in a comment (3), the value of an author's
association (4), the categories of the states and a close under each reason (5), and a create run
twice (6). Until then a caller names the declaration it worked under, as the contract says.
