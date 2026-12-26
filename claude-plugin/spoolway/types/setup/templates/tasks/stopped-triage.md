---
id: stopped-triage
title: 'chore(triage): report every stopped task'
group: stopped-triage
group_description: Daily read-only triage of stopped tasks
pipeline: stopped-triage
tracking: off
---
<!--
The daily triage of stopped tasks. This file is a whole routine task: copy it, without this
comment, to `.spoolway/routines/<routine>/stopped-triage.md`, and point a job at `<routine>`
(README, "The daily stopped-task triage"). The job's `base` cuts it; a task queued by hand takes a
`base:` line. It needs no ticket, and `tracking: off` keeps the issue hook out of it. Add no gate.
-->

## Context

- A stopped task is otherwise noticed only when a person opens the board.
- The report is a local file, because it quotes lane logs.

## Intend

One report in `.scratch/spoolway/stopped/` of the main checkout: each stopped task, its cause, its
evidence, and whether Claude or a person acts next.

## Non-goals

Out of scope. Doing any of these is a review failure, not a bonus.

- resuming or repairing a task, or running a remedy
- writing on the tracker

## Acceptance criteria

- `latest.json` and `latest.md` are those of this run.

## Left for a person

A lane never attempts these.

- [ ] Reading the report and acting on it
