// Offline; tests/pr-prune.test.sh runs it: node --test tests/pr-prune.selftest.mjs
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { absorb, checksOf, classify, differences, fingerprint, liveAbove, mergeOrder, readTask, refusal, splitList, stepOf, stopOf } from '../claude-plugin/skills/pr-prune/pr-prune.mjs';

const pr = (over = {}) => ({
  ref: 'app#1',
  headRefName: 'chore/x',
  headRefOid: 'aaa',
  baseRefName: 'develop',
  isDraft: false,
  mergeable: 'MERGEABLE',
  createdAt: '2026-01-01',
  checks: { state: 'green', failing: [] },
  task: null,
  ...over,
});
const red = { state: 'red', failing: [{ name: 'Gates' }] };
const none = { state: 'none', failing: [] };
const task = (step, state) => ({ archived: false, step, state });
const cls = (over) => classify(pr(over)).class;

test('a list is read with or without brackets', () => {
  for (const words of [['[a,b]'], ['a,b'], ['a', 'b'], ['{a,', 'b}']]) assert.deepEqual(splitList(words), ['a', 'b']);
});

test('frontmatter: scalars, block lists and inline lists', () => {
  const t = readTask("---\nid: t1\ntitle: 'x: y'\nrepos:\n- sdk\n- app\ndepends_on: [a, b]\n---\nbody\nid: no\n");
  assert.deepEqual(t, { id: 't1', title: 'x: y', repos: ['sdk', 'app'], depends_on: ['a', 'b'] });
});

test('the step comes from the listing, else from where the task stopped', () => {
  assert.equal(stepOf({ stage: 'paused' }, { stage: 'dod' }), 'dod');
  assert.equal(stepOf({ stage: 'blocked', blocked_from: 'dod' }, { stage: 'blocked' }), 'dod');
  assert.equal(stepOf({ stage: 'paused', resume: 'extra-handover' }, { stage: 'blocked' }), 'extra-handover');
  assert.equal(stepOf({ stage: 'paused' }, undefined), 'unknown');
});

test('no check at all is none, and the latest run of a name wins', () => {
  assert.equal(checksOf([]).state, 'none');
  assert.equal(checksOf([{ name: 'a', conclusion: '', status: 'IN_PROGRESS' }]).state, 'pending');
  const runs = [
    { name: 'a', startedAt: '2', conclusion: 'SUCCESS' },
    { name: 'a', startedAt: '1', conclusion: 'FAILURE' },
  ];
  assert.equal(checksOf(runs).state, 'green');
  const requeued = [{ name: 'a', startedAt: '2026', conclusion: 'SUCCESS' }, { name: 'a', startedAt: '0001-01-01T00:00:00Z', conclusion: '', status: 'QUEUED' }];
  assert.equal(checksOf(requeued).state, 'pending');
  const twins = [{ name: 'a', workflowName: 'x', startedAt: '1', conclusion: 'FAILURE' }, { name: 'a', workflowName: 'y', startedAt: '2', conclusion: 'SUCCESS' }];
  assert.equal(checksOf(twins).state, 'red');
});

test('only a green, mergeable pull request with no live task merges', () => {
  assert.equal(cls(), 'merge');
  assert.equal(cls({ task: { archived: true } }), 'merge');
  assert.equal(cls({ checks: red }), 'repair');
  assert.equal(cls({ checks: none }), 'ask');
  assert.equal(cls({ checks: { state: 'pending', failing: [] } }), 'wait');
  assert.equal(cls({ mergeable: 'UNKNOWN' }), 'wait');
  assert.equal(cls({ mergeable: 'CONFLICTING', checks: none }), 'repair');
  assert.equal(cls({ headRefName: 'task/lost' }), 'ask');
  assert.equal(cls({ isDraft: true }), 'hold');
});

test('a live task: dod and a working lane hold, a stopped one is repaired or resumed', () => {
  assert.deepEqual(classify(pr({ task: task('dod', 'paused') })), { class: 'hold', why: 'dod' });
  assert.equal(cls({ task: task('merge', 'running') }), 'hold');
  assert.equal(cls({ task: task('ci', 'queued') }), 'hold');
  assert.equal(cls({ task: task('ci', 'a state this script has never seen') }), 'hold');
  assert.equal(cls({ task: task('merge', 'blocked'), mergeable: 'CONFLICTING' }), 'repair');
  assert.equal(cls({ task: task('ci', 'blocked') }), 'resume');
});

test('dependencies: an unlisted repository holds, an open parent or extra goes first', () => {
  assert.equal(cls({ externalSiblings: ['sdk#2'] }), 'hold');
  assert.equal(cls({ stackedOn: 'app#0', mergeable: 'CONFLICTING' }), 'after');
  assert.equal(cls({ after: ['sdk#2'] }), 'after');
  assert.equal(cls({ baseRefName: 'task/a', baseMerged: true }), 'repair');
  assert.equal(cls({ baseRefName: 'feat/integration' }), 'merge');
  const order = mergeOrder([
    pr({ ref: 'app#1', createdAt: '1', after: ['sdk#9'] }),
    pr({ ref: 'app#2', createdAt: '2' }),
    pr({ ref: 'sdk#9', createdAt: '3' }),
  ]);
  assert.deepEqual(order.map((p) => p.ref), ['sdk#9', 'app#1', 'app#2']);
});

test('merge refuses a moved head, a red check and any class but merge', () => {
  const at = (over) => ({ ...pr(over), ...classify(pr(over)) });
  assert.equal(refusal(at(), 'aaa'), null);
  assert.match(refusal(at(), 'bbb'), /not at bbb/);
  assert.match(refusal(at({ checks: red }), 'aaa', 'sí'), /repair/);
  assert.match(refusal(at({ task: task('ci', 'blocked') }), 'aaa', 'sí'), /resume/);
});

test('a done task under a live one waits for the top of its chain', () => {
  const chained = pr({ task: { archived: true, dependents: [{ id: 't2', step: 'ci', state: 'blocked' }] } });
  const held = { ...chained, ...classify(chained) };
  assert.deepEqual([held.class, held.why], ['hold', 'chain: t2 ci blocked']);
  const moving = classify(pr({ task: { archived: true, dependents: [{ id: 't2', step: 'ci', state: 'running' }] } }));
  assert.equal(moving.why, 'chain: t2 moving');
  assert.match(refusal(held, 'aaa'), /chain/);
  assert.equal(refusal(held, 'aaa', 'sí'), null);
});

test('the stopped top of a chain is repaired or resumed, not left waiting for the parents that wait for it', () => {
  const top = { baseRefName: 'task/parent', stackedOn: 'app#0', topOfChain: true, task: task('ci', 'blocked') };
  assert.equal(cls({ ...top, checks: red }), 'repair');
  assert.equal(cls(top), 'resume');
  assert.equal(cls({ ...top, topOfChain: false }), 'after');
});

test('the owner’s word passes a hold at dod and nothing else', () => {
  const at = (over) => ({ ...pr(over), ...classify(pr(over)) });
  const dod = task('dod', 'paused');
  assert.match(refusal(at({ task: dod }), 'aaa'), /dod/);
  assert.equal(refusal(at({ task: dod }), 'aaa', 'sí'), null);
  assert.match(refusal(at({ task: dod, checks: red }), 'aaa', 'sí'), /red/);
  assert.match(refusal(at({ isDraft: true }), 'aaa', 'sí'), /draft/);
  assert.match(refusal(at({ task: task('merge', 'running') }), 'aaa', 'sí'), /lane active/);
});

test('a stop counts the laps that ended the same way', () => {
  const log = (...lines) => `body\n## Status Log\n${lines.join('\n')}\n`;
  const same = ['- 2026-01-01 10:00 → `blocked`: bad url', '- 2026-01-01 10:01 → `merge`: unblocked by hand'];
  assert.deepEqual(stopOf(log(...same, ...same)), { at: '2026-01-01 10:00', reason: 'bad url', times: 2 });
  const exits = ['- d t `pin` exited 1 — see x.log', '- d t → `blocked`', '- d t `ci` exited 1 — see y.log', '- d t → `blocked`'];
  assert.deepEqual(stopOf(log(...exits)), { at: 'd t', reason: 'ci exited 1', times: 1 });
  const panes = ['- d t → `paused`: never reported — its pane is `w1:p1`', '- d t → `paused`: never reported — its pane is `w2:p9`'];
  assert.equal(stopOf(log(...panes)).times, 2);
  assert.equal(stopOf(log('- d t → `ci`')), null);
});

test('watch wakes for a merge, a stop or a pin, and sleeps through a lane at work', () => {
  const at = (over = {}) => fingerprint({
    bases: { 'app:main': { state: 'green' } },
    prs: [{ ref: 'app#1', class: 'hold', why: 'lane active: ci running' }],
    stopped: [],
    pins: [],
    ...over,
  });
  const lane = (why) => at({ prs: [{ ref: 'app#1', class: 'hold', why }] });
  assert.deepEqual(differences(at(), lane('lane active: pin running')), []);
  assert.deepEqual(differences(at(), at({ bases: { 'app:main': { state: 'pending' } } })), []);
  assert.equal(differences(at(), lane('dod')).length, 1);
  assert.deepEqual(differences(at(), at({ prs: [] })), ['app#1: hold (lane active) → gone']);
  const stopped = [{ id: 't', step: 'ci', state: 'blocked', stop: null }];
  assert.deepEqual(differences(at(), at({ stopped })), []);
  for (const chain of [{ id: 't' }, { id: 'below', dependents: [{ id: 't' }] }]) {
    const prs = [{ ref: 'app#1', class: 'hold', why: 'lane active: ci running', task: chain }];
    assert.equal(differences(at({ prs }), at({ prs, stopped })).length, 1);
  }
  assert.equal(differences(at(), at({ pins: [{ repo: 'app', from: 'a', to: 'b' }] })).length, 1);
});

test('a pull request a lane opens is absorbed, and its next stop wakes', () => {
  const opened = { 'app#1': 'hold (dod)', 'app#2': 'hold (lane active)', 'base app:task/x': 'green' };
  const before = absorb({ 'app#1': 'hold (dod)' }, opened);
  assert.deepEqual(differences(before, opened), []);
  assert.equal(differences(before, { ...opened, 'app#2': 'hold (dod)' }).length, 1);
  const answered = absorb({ 'app#1': 'hold (dod)' }, { 'app#1': 'hold (lane active)' });
  assert.deepEqual(differences(answered, {}), ['app#1: hold (lane active) → gone']);
  assert.deepEqual(absorb({}, { 'task u': 'y' }), {});
  assert.deepEqual(absorb({ 'task u': 'y', 'app#1': 'z' }, {}), { 'app#1': 'z' });
  assert.deepEqual(absorb({}, { 'app#3': 'merge (no task)', 'base app:main': 'red' }), {});
});

test('the live top of a chain is found through the done tasks between', () => {
  const t = (id, archived, ...dependsOn) => ({ id, archived, dependsOn });
  const ids = (...tasks) => liveAbove('a', tasks).map((x) => x.id);
  assert.deepEqual(ids(t('a', true), t('b', true, 'a'), t('c', false, 'b'), t('d', false, 'c')), ['c']);
  assert.deepEqual(ids(t('a', true), t('b', true, 'a')), []);
  assert.deepEqual(ids(t('a', true, 'b'), t('b', true, 'a')), []);
});
