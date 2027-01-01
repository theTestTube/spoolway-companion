#!/usr/bin/env node
// The mechanical half of the pr-prune skill.
//
//   pr-prune.mjs audit --repos <repo>[,<repo>...] [--spoolway-instances <name>[,<name>...]] [--json]
//   pr-prune.mjs watch --repos ... [--spoolway-instances ...] [--minutes 240]
//   pr-prune.mjs merge <repo>#<number> <head sha> [--spoolway-instances ...] [--owner-word "<words>"]
//
// `audit` changes nothing but its own record: every open pull request of the repositories, joined to
// the spoolway task that owns its branch, in merge order; then the stopped tasks and the pins behind.
// It keeps what it saw in ./.scratch/pr-prune/last.json. `watch` audits until something differs from
// that record in a way worth waking for, prints the differences and exits 0; it exits 75 when the
// minutes run out. `merge` audits the repository again and merges one pull
// request, pinned to the sha, when its class is `merge`. `--owner-word` lets it pass the
// holds `dod` and `chain` and no other; the checks have to be green all the same.
//
// An instance is named by the directory of its checkout. Without the flag every instance is read.
// Dependencies: node, gh, git, spoolway. The classes are defined in SKILL.md.
import { execFileSync } from 'node:child_process';
import { existsSync, mkdirSync, readFileSync, readdirSync, realpathSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { pathToFileURL } from 'node:url';

class Refusal extends Error {
  code = 1;
}

const COMPANION = 'theTestTube/spoolway-companion';
const TRUNKS = ['develop', 'main', 'master'];
const RECORD = join('.scratch', 'pr-prune', 'last.json');
const pause = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);

const run = (cmd, args) =>
  execFileSync(cmd, args, {
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
    timeout: 60_000,
    maxBuffer: 64 * 1024 * 1024,
  });
const gh = (...args) => JSON.parse(run('gh', args));

// --- Pure half ------------------------------------------------------------------------------------

export const splitList = (words) => words.join(' ').split(/[\s,[\]{}]+/).filter(Boolean);

/** The keys the audit needs from a task document's frontmatter; lists are block or inline lists. */
export function readTask(text) {
  const head = /^---\n([\s\S]*?)\n---/.exec(text)?.[1] ?? '';
  const task = {};
  let key = null;
  for (const line of head.split('\n')) {
    const item = /^\s*- (.*)$/.exec(line);
    const pair = /^([a-z_]+):\s*(.*)$/.exec(line);
    if (pair) {
      key = pair[1];
      const value = pair[2].replace(/^(['"])(.*)\1$/, '$2');
      task[key] = value.startsWith('[') ? splitList([value]) : value;
    } else if (item && key && (task[key] === '' || Array.isArray(task[key]))) {
      task[key] = [...(task[key] || []), item[1]];
    }
  }
  return task;
}

/** The last stop in a task's Status Log and how many times in a row it stopped for the same reason. */
export function stopOf(text) {
  const stops = [];
  let exited = null;
  for (const line of (text.split(/^## Status Log$/m)[1] ?? '').split('\n')) {
    const exit = /^- \S+ \S+ `([^`]+)` exited (\d+)/.exec(line);
    if (exit) exited = `${exit[1]} exited ${exit[2]}`;
    const stop = /^- (\S+ \S+) → `(?:blocked|paused|hook_failed)`(?:: (.*))?$/.exec(line);
    if (!stop) continue;
    // A pane id changes on every lap; the reason does not.
    const reason = (stop[2] ?? exited ?? 'no reason given').replace(/ — its pane is `[^`]*`/, '');
    stops.push({ at: stop[1], reason });
    exited = null;
  }
  const last = stops.at(-1);
  if (!last) return null;
  let times = 0;
  while (stops.at(-1 - times)?.reason === last.reason) times++;
  return { ...last, times };
}

/** The nearest live tasks above this one in its chain, through any that are done. */
export function liveAbove(id, tasks, seen = new Set([id])) {
  return tasks
    .filter((t) => t.dependsOn.includes(id) && !seen.has(t.id))
    .flatMap((t) => (seen.add(t.id), t.archived ? liveAbove(t.id, tasks, seen) : [t]));
}

/** What `watch` compares: one line per thing whose change is worth waking for. */
export function fingerprint({ bases, prs, stopped, pins }) {
  const seen = {};
  for (const [base, c] of Object.entries(bases)) if (c.state !== 'pending') seen[`base ${base}`] = c.state;
  for (const p of prs) {
    // A lane moving from step to step is progress, not news.
    seen[p.ref] = p.why.startsWith('lane active') ? 'hold (lane active)' : `${p.class} (${p.why})`;
  }
  // A stopped task behind no pull request of the list is for the next audit to show, not to wake for.
  const ours = new Set(prs.flatMap((p) => [p.task?.id, ...(p.task?.dependents ?? []).map((t) => t.id)]));
  for (const t of stopped) if (ours.has(t.id)) seen[`task ${t.id}`] = `${t.step} ${t.state}: ${t.stop?.reason ?? ''} ×${t.stop?.times ?? 0}`;
  for (const p of pins) seen[`pin ${p.repo}`] = `${p.from} → ${p.to}`;
  return seen;
}

/** What asks nothing of this run: a lane that takes a pull request up, a new green base, a stopped task put back to work. */
export function absorb(before, after) {
  const quiet = Object.entries(after).filter(
    ([k, v]) =>
      v === 'hold (lane active)' ||
      (!(k in before) && k.startsWith('base ') && v === 'green'),
  );
  const kept = Object.entries(before).filter(([k]) => k in after || !k.startsWith('task '));
  return Object.fromEntries([...kept, ...quiet]);
}

export function differences(before, after) {
  const keys = new Set([...Object.keys(before), ...Object.keys(after)]);
  return [...keys].filter((k) => before[k] !== after[k] && !(k.startsWith('base ') && !(k in after)))
    .map((k) => `${k}: ${before[k] ?? 'absent'} → ${after[k] ?? 'gone'}`);
}

/** `none` is its own answer: a conflicting pull request runs no check at all. */
export function checksOf(rollup) {
  const latest = new Map();
  for (const c of rollup ?? []) {
    const name = c.name ?? c.context;
    // Two workflows may each have a job of this name.
    const key = `${c.workflowName ?? ''}/${name}`;
    // A queued check has no start, which `gh` prints as year 1: it is the newest, not the oldest.
    const started = c.startedAt ?? c.createdAt ?? '';
    const at = started.startsWith('0001-') ? '9999' : started;
    if (!latest.has(key) || latest.get(key).at <= at) {
      latest.set(key, { name, at, result: c.conclusion || c.state || c.status, url: c.detailsUrl ?? c.targetUrl });
    }
  }
  const all = [...latest.values()];
  const failing = all.filter((c) =>
    ['FAILURE', 'ERROR', 'CANCELLED', 'TIMED_OUT', 'ACTION_REQUIRED', 'STARTUP_FAILURE', 'STALE'].includes(c.result),
  );
  const green = all.filter((c) => ['SUCCESS', 'SKIPPED', 'NEUTRAL'].includes(c.result));
  let state = 'pending';
  if (all.length === 0) state = 'none';
  else if (failing.length) state = 'red';
  else if (green.length === all.length) state = 'green';
  return { state, failing: failing.map(({ name, url }) => ({ name, url })) };
}

const STOPPED = ['blocked', 'paused', 'hook_failed'];

/** The step a task stands on: `blocked` and `paused` are stages too, and the step is then elsewhere. */
export function stepOf(document, listed) {
  const step = (s) => (s && s !== 'blocked' && s !== 'paused' ? s : null);
  return step(listed?.stage) ?? step(document.stage) ?? step(document.resume) ?? step(document.blocked_from) ?? 'unknown';
}

/** One pull request to `{ class, why }`. Anything not recognised is held or asked, never merged. */
export function classify(pr) {
  const { task } = pr;
  const conflict = pr.mergeable === 'CONFLICTING';
  const live = task && !task.archived;
  if (pr.isDraft) return { class: 'hold', why: 'draft' };
  if (pr.externalSiblings?.length) {
    return { class: 'hold', why: `outside --repos: ${pr.externalSiblings.join(', ')}` };
  }
  if (live) {
    if (task.step === 'dod') return { class: 'hold', why: 'dod' };
    if (!STOPPED.includes(task.state)) return { class: 'hold', why: `lane active: ${task.step} ${task.state}` };
  }
  if (task?.archived && task.dependents?.length) return { class: 'hold', why: `chain: ${task.dependents.map((t) => `${t.id} ${STOPPED.includes(t.state) ? `${t.step} ${t.state}` : 'moving'}`).join(', ')}` };
  // The stopped top of a chain is what its done parents wait for: it does not wait for them.
  if (pr.stackedOn && !(live && pr.topOfChain)) return { class: 'after', why: pr.stackedOn };
  if (pr.baseMerged) return { class: 'repair', why: `retarget: its base ${pr.baseRefName} has merged` };
  if (conflict) return { class: 'repair', why: 'conflict' };
  if (pr.checks.state === 'red') {
    return { class: 'repair', why: `red: ${pr.checks.failing.map((c) => c.name).join(', ')}` };
  }
  if (pr.mergeable !== 'MERGEABLE' || pr.checks.state === 'pending') return { class: 'wait', why: 'GitHub not finished' };
  if (live) return { class: 'resume', why: `${task.step} ${task.state}` };
  if (!task && pr.headRefName.startsWith('task/')) return { class: 'ask', why: 'task branch, no task in the instances read' };
  if (pr.checks.state === 'none') return { class: 'ask', why: 'no check ran' };
  if (pr.after?.length) return { class: 'after', why: pr.after.join(', ') };
  return { class: 'merge', why: task ? 'task done' : 'no task' };
}

/** Why this pull request may not be merged at this sha, or null when it may. */
export function refusal(pr, sha, ownerWord) {
  if (pr.headRefOid !== sha) return `it is at ${pr.headRefOid}, not at ${sha}`;
  const passes = ownerWord && pr.class === 'hold' && /^(dod$|chain: )/.test(pr.why);
  const verdict = passes ? classify({ ...pr, task: { ...pr.task, archived: true, dependents: [] } }) : pr;
  return verdict.class === 'merge' ? null : `it is \`${verdict.class}\` (${verdict.why})`;
}

/** Parents before children, extra repositories before the task's own, then by age. */
export function mergeOrder(prs) {
  const byRef = new Map(prs.map((p) => [p.ref, p]));
  const out = [];
  const seen = new Set();
  const visit = (p) => {
    if (!p || seen.has(p.ref)) return;
    seen.add(p.ref);
    for (const ref of [p.stackedOn, ...(p.after ?? [])]) visit(byRef.get(ref));
    out.push(p);
  };
  [...prs].sort((a, b) => a.createdAt.localeCompare(b.createdAt)).forEach(visit);
  return out;
}

// --- Reading --------------------------------------------------------------------------------------

function instances(names) {
  const home = join(homedir(), '.spoolway');
  const found = [];
  for (const dir of existsSync(home) ? readdirSync(home) : []) {
    const file = join(home, dir, 'project.toml');
    if (!existsSync(file)) continue;
    const root = /^root = "(.*)"/m.exec(readFileSync(file, 'utf8'))?.[1];
    if (root && existsSync(root)) found.push({ name: basename(root), dir: join(home, dir), root });
  }
  const unknown = names.filter((n) => !found.some((i) => i.name === n));
  if (unknown.length) {
    throw new Refusal(`no spoolway instance ${unknown.join(', ')}; there are ${found.map((i) => i.name).join(', ')}`);
  }
  return names.length ? found.filter((i) => names.includes(i.name)) : found;
}

function tasksByBranch(instance) {
  const queue = JSON.parse(
    run('timeout', ['30', 'spoolway', '-C', instance.root, '--json', 'queue', 'list']),
  ).tasks;
  const states = new Map(queue.map((t) => [t.id, t]));
  const tasks = new Map();
  // The queue is read last, so a live task wins over an archived one on the same branch.
  for (const place of ['archive', 'queue']) {
    const dir = join(instance.dir, place);
    for (const file of existsSync(dir) ? readdirSync(dir).filter((f) => f.endsWith('.md')) : []) {
      const text = readFileSync(join(dir, file), 'utf8');
      const t = readTask(text);
      if (!t.branch) continue;
      tasks.set(t.branch, {
        id: t.id,
        instance: instance.name,
        root: instance.root,
        archived: place === 'archive',
        step: place === 'archive' ? 'done' : stepOf(t, states.get(t.id)),
        state: place === 'archive' ? 'done' : (states.get(t.id)?.state ?? 'unknown'),
        repos: [].concat(t.repos || []),
        dependsOn: [].concat(t.depends_on || []),
        requires: [].concat(t.requires || []),
        ticket: t.ticket || null,
        worktree: t.worktree_path || null,
        stop: place === 'queue' ? stopOf(text) : null,
        document: join(dir, file),
      });
    }
  }
  // A done task under a live one in its chain: the pipeline merges both from the top.
  const all = [...tasks.values()];
  for (const t of all) t.dependents = liveAbove(t.id, all).map(({ id, step, state }) => ({ id, step, state }));
  return tasks;
}

function checkouts(repo, workspace) {
  const main = join(workspace, repo);
  if (!existsSync(main)) return new Map();
  const map = new Map();
  let path = null;
  for (const line of run('git', ['-C', main, 'worktree', 'list', '--porcelain']).split('\n')) {
    if (line.startsWith('worktree ')) path = line.slice(9);
    if (line.startsWith('branch refs/heads/') && existsSync(path)) map.set(line.slice(18), path);
  }
  return map;
}

function worktreeState(path, head) {
  if (!path) return null;
  const local = run('git', ['-C', path, 'rev-parse', 'HEAD']).trim();
  const dirty = run('git', ['-C', path, 'status', '--porcelain']).split('\n').filter(Boolean).length;
  return { path, dirty, atHead: local === head };
}

const PR_FIELDS =
  'number,title,url,body,headRefName,headRefOid,baseRefName,isDraft,mergeable,createdAt,statusCheckRollup,files';

function openPullRequests(slug) {
  const list = () => gh('pr', 'list', '-R', slug, '--state', 'open', '--limit', '100', '--json', PR_FIELDS);
  let prs = list();
  // GitHub computes mergeability on demand: the first read starts it.
  for (let i = 0; i < 4 && prs.some((p) => p.mergeable === 'UNKNOWN'); i++) {
    pause(4000);
    prs = list();
  }
  return prs;
}

/** `gh pr list` stops at 100 files. */
function filesOf(slug, { number, files }) {
  if (files.length < 100) return files.map((f) => f.path);
  return run('gh', ['api', '--paginate', `repos/${slug}/pulls/${number}/files?per_page=100`, '--jq', '.[].filename']).split('\n').filter(Boolean);
}

/** The consumers whose lock holds other types than the companion's default branch. */
function pinsBehind(slugs) {
  const companion = `repos/${COMPANION}`;
  const typesAt = (ref) => gh('api', `${companion}/contents/claude-plugin/spoolway?ref=${ref}`).find((e) => e.name === 'types')?.sha;
  let tip;
  const pins = [];
  for (const slug of slugs) {
    const lock = unless404(() => run('gh', ['api', `repos/${slug}/contents/.spoolway/plugin.lock`, '-H', 'Accept: application/vnd.github.raw']));
    const from = /^revision ([0-9a-f]{40})$/m.exec(lock ?? '')?.[1];
    if (!from) continue;
    if (!tip) {
      const { sha } = gh('api', `${companion}/commits/HEAD`);
      tip = { sha, types: typesAt(sha) };
    }
    // A revision a history rewrite removed answers 404, and is behind too.
    if (unless404(() => typesAt(from)) !== tip.types) pins.push({ repo: slug.split('/')[1], from: from.slice(0, 12), to: tip.sha.slice(0, 12) });
  }
  return pins;
}

function unless404(read) {
  try {
    return read();
  } catch (error) {
    if (/HTTP 404/.test(error.stderr)) return null;
    throw error;
  }
}

function audit(repoNames, instanceNames, { pins = true } = {}) {
  if (!repoNames.length) throw new Refusal('--repos needs at least one repository');
  const common = run('git', ['rev-parse', '--path-format=absolute', '--git-common-dir']).trim();
  const workspace = dirname(dirname(common));
  const owner = /[:/]([^/:]+)\/[^/]+$/.exec(run('git', ['remote', 'get-url', 'origin']).trim())[1];
  const slugOf = (name) => (name.includes('/') ? name : `${owner}/${name}`);
  const listed = new Set(repoNames.map(slugOf));

  const used = instances(instanceNames);
  const tasks = new Map();
  for (const i of used) {
    for (const [branch, t] of tasksByBranch(i)) {
      const other = tasks.get(branch);
      if (!other || (other.archived && !t.archived)) tasks.set(branch, t);
    }
  }

  const prs = [];
  const bases = {};
  for (const slug of listed) {
    const repo = slug.split('/')[1];
    const trees = checkouts(repo, workspace);
    for (const p of openPullRequests(slug)) {
      const task = tasks.get(p.headRefName) ?? null;
      prs.push({
        ref: `${repo}#${p.number}`,
        slug,
        ...p,
        body: undefined,
        statusCheckRollup: undefined,
        files: filesOf(slug, p),
        links: [...new Set((p.body ?? '').match(/https:\/\/github\.com\/[^\s/]+\/[^\s/]+\/(pull|issues)\/\d+/g) ?? [])],
        checks: checksOf(p.statusCheckRollup),
        task,
        worktree: worktreeState(trees.get(p.headRefName), p.headRefOid),
      });
      const base = `${repo}:${p.baseRefName}`;
      if (!(base in bases)) {
        const runs = gh('api', `repos/${slug}/commits/${encodeURIComponent(p.baseRefName)}/check-runs?per_page=100`);
        bases[base] = checksOf(
          runs.check_runs.map((c) => ({
            name: c.name,
            startedAt: c.started_at,
            conclusion: c.conclusion?.toUpperCase(),
            status: c.status,
            detailsUrl: c.details_url,
          })),
        );
      }
    }
  }

  for (const p of prs) {
    const parent = prs.find((q) => q.slug === p.slug && q.headRefName === p.baseRefName);
    p.stackedOn = parent?.ref ?? null;
    // An integration branch is a base like a trunk; a branch whose own pull request merged is a dead end.
    p.baseMerged = !parent && !TRUNKS.includes(p.baseRefName)
      && gh('pr', 'list', '-R', p.slug, '--head', p.baseRefName, '--state', 'merged', '--json', 'number').length > 0;
    p.topOfChain = Boolean(p.task && parent?.task?.archived && parent.task.dependents.some((t) => t.id === p.task.id));
    p.after = [];
    p.externalSiblings = [];
    p.siblings = [];
    if (p.task) {
      const home = p.task.instance;
      for (const name of new Set([home, ...p.task.repos])) {
        const slug = slugOf(name);
        if (slug === p.slug) continue;
        const list = gh('pr', 'list', '-R', slug, '--head', p.headRefName, '--state', 'all', '--json', 'number,state');
        for (const s of list) {
          const ref = `${name}#${s.number}`;
          p.siblings.push(`${ref} ${s.state}`);
          // The extras merge before the pull request of the task's own repository.
          if (s.state !== 'OPEN' || p.slug !== slugOf(home)) continue;
          (listed.has(slug) ? p.after : p.externalSiblings).push(ref);
        }
      }
    }
    p.overlaps = prs
      .filter((q) => q !== p && q.slug === p.slug && q.files.some((f) => p.files.includes(f)))
      .map((q) => ({ ref: q.ref, files: q.files.filter((f) => p.files.includes(f)) }));
    Object.assign(p, classify(p));
  }
  const stopped = [...tasks.values()].filter((t) => !t.archived && STOPPED.includes(t.state));
  return { instances: used.map((i) => i.name), bases, prs: mergeOrder(prs), stopped, pins: pins ? pinsBehind(listed) : [] };
}

// --- Commands -------------------------------------------------------------------------------------

function record(result) {
  mkdirSync(dirname(RECORD), { recursive: true });
  writeFileSync(RECORD, JSON.stringify(fingerprint(result), null, 1));
}

function watch(repoNames, instanceNames, minutes) {
  if (!(minutes > 0)) throw new Refusal('--minutes takes a positive number');
  if (!existsSync(RECORD)) record(audit(repoNames, instanceNames));
  let before = JSON.parse(readFileSync(RECORD, 'utf8'));
  const end = Date.now() + minutes * 60_000;
  for (let failed = 0; ; ) {
    try {
      const now = fingerprint(audit(repoNames, instanceNames));
      before = absorb(before, now);
      const news = differences(before, now);
      failed = 0;
      if (news.length) return news.join('\n');
    } catch (error) {
      if (error instanceof Refusal || ++failed === 5) throw error;
    }
    if (Date.now() >= end) throw Object.assign(new Refusal(`nothing changed in ${minutes} minutes`), { code: 75 });
    pause(90_000);
  }
}

function table({ instances: names, bases, prs, stopped, pins }) {
  const lines = [`instances read: ${names.join(', ')}`];
  for (const [base, c] of Object.entries(bases)) {
    lines.push(`base ${base}: ${c.state}${c.failing.length ? ` (${c.failing.map((f) => f.name).join(', ')})` : ''}`);
  }
  lines.push('', '| PR | class | why | checks | task | worktree | overlaps |', '|---|---|---|---|---|---|---|');
  for (const p of prs) {
    const t = p.task && `${p.task.id} · ${p.task.step} ${p.task.state}`;
    const w = p.worktree && `${p.worktree.path}${p.worktree.dirty ? ` dirty:${p.worktree.dirty}` : ''}${p.worktree.atHead ? '' : ' not at the PR head'}`;
    lines.push(
      `| ${[p.ref, p.class, p.why, p.mergeable === 'CONFLICTING' ? 'conflict' : p.checks.state, t || '-', w || '-', p.overlaps.map((o) => o.ref).join(' ') || '-'].join(' | ')} |`,
    );
  }
  if (stopped.length) lines.push('', '| stopped task | at | times | last reason |', '|---|---|---|---|');
  for (const t of stopped) {
    lines.push(`| ${t.instance}/${t.id} | ${t.step} ${t.state} | ${t.stop?.times ?? '-'} | ${(t.stop?.reason ?? '-').slice(0, 200).replaceAll('|', '/')} |`);
  }
  if (pins.length) lines.push('');
  for (const p of pins) lines.push(`pin behind: ${p.repo} ${p.from} → ${p.to}`);
  return lines.join('\n');
}

function merge(ref, sha, instanceNames, ownerWord) {
  const [, repo, number] = /^([^#]+)#(\d+)$/.exec(ref ?? '') ?? [];
  if (!repo || !/^[0-9a-f]{40}$/.test(sha ?? '')) throw new Refusal('usage: merge <repo>#<number> <40-character head sha>');
  // The same audit, so a sibling in another repository shows as `outside --repos` and refuses here.
  const p = audit([repo], instanceNames, { pins: false }).prs.find((q) => q.number === Number(number));
  if (!p) throw new Refusal(`${ref} is not open`);
  const no = refusal(p, sha, ownerWord);
  if (no) throw new Refusal(`${ref} was not merged: ${no}`);

  const url = `repos/${p.slug}/pulls/${number}/merge-async`;
  let answer = gh('api', '--method', 'PUT', url, '-f', 'merge_method=merge', '-f', `sha=${sha}`);
  const uuid = answer.details?.uuid ?? answer.uuid;
  for (let i = 0; i < 60; i++) {
    const now = gh('pr', 'view', number, '-R', p.slug, '--json', 'state,mergeCommit');
    if (now.state === 'MERGED') return `${ref} MERGED ${now.mergeCommit.oid}`;
    if (answer.status === 'failed') break;
    pause(5000);
    if (uuid) {
      try {
        answer = gh('api', `${url}/${uuid}`);
      } catch {
        // An expired uuid answers 404; the pull request's own state decides.
      }
    }
  }
  throw new Refusal(`${ref} is not merged: ${JSON.stringify(answer)}`);
}

function main(argv) {
  const [command, ...rest] = argv;
  const flags = { '': [] };
  let at = '';
  for (const word of rest) {
    if (word.startsWith('--')) flags[(at = word)] = [];
    else flags[at].push(word);
  }
  const known = ['', '--repos', '--spoolway-instances', '--json', '--owner-word', '--minutes'];
  const bad = Object.keys(flags).filter((f) => !known.includes(f));
  if (bad.length) throw new Refusal(`unknown option ${bad.join(', ')}`);
  const names = splitList(flags['--spoolway-instances'] ?? []);
  if (command === 'audit') {
    const result = audit(splitList(flags['--repos'] ?? []), names);
    record(result);
    return flags['--json'] ? JSON.stringify(result, null, 1) : table(result);
  }
  if (command === 'watch') return watch(splitList(flags['--repos'] ?? []), names, Number(flags['--minutes']?.[0] ?? 240));
  if (command === 'merge') return merge(flags[''][0], flags[''][1], names, flags['--owner-word']?.join(' '));
  throw new Refusal('usage: pr-prune.mjs audit|watch --repos <repo>... | merge <repo>#<number> <sha>');
}

// Node resolves links in the module's own URL and not in argv.
if (process.argv[1] && import.meta.url === pathToFileURL(realpathSync(process.argv[1])).href) {
  try {
    console.log(main(process.argv.slice(2)));
  } catch (error) {
    console.error(`pr-prune: ${error.stderr || error.message}`);
    process.exit(error.code === 75 ? 75 : 1);
  }
}
