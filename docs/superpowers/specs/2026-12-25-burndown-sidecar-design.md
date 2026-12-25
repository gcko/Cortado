# Burndown sidecar: design

Status: approved by the owner on 2026-12-25.

## Intent

The `burndown` skill does not learn from its own runs. When a run goes badly, the owner corrects the
session, and the correction stays in that session. The sidecar watches each run, notes what goes
well, what does not and what could be better, and ends with issues that would improve the skill.

## Goals

- Catch problems while the evidence is fresh, with timestamps and sources.
- Judge the skill, not the product code the run is building.
- End with a short analysis and issues the owner can file as they stand.

## Non-goals

- Steering the run, reviewing its code, or editing the skill.
- Filing anything the owner did not choose.
- Blocking or delaying a burndown. A run whose sidecar failed still finishes, and says so.

## Approaches

| Approach | Trade-off |
|---|---|
| **A background agent that checks in periodically (chosen)** | Fresh eyes on problems as they happen; costs some tokens per check |
| A script that logs metrics, analysed once at the end | Cheaper, but records what happened and not why |
| The coordinator reviews itself | Simplest, but it is busiest when things go wrong and grades its own work |

## Design

- **When.** Starts after plan approval on every run except `--plan`. Checks about every 15 minutes,
  after each landing, and once more at closeout or an early stop.
- **Reads.** The session transcript, run ledger, delegate logs, pull requests, CI and CPU load,
  compared with the approved plan and the skill's own rules.
- **Writes.** Only its own notes and report, in the session scratchpad.
- **Ends with.** What went well, what went badly, what could be better, and ranked issue drafts,
  checked against existing issues and stripped of private details, because the repository is public.
- **Filing.** The owner picks. Chosen issues go to the "Later" milestone, outside the run's scope, so
  they never keep the scope open.

The instructions live in `.claude/skills/burndown/references/sidecar.md`, with hooks in `SKILL.md`
and the planning, delivery, reconciliation, cleanup and delegation references.

## Verification

Replay a slice of a past burndown with known owner corrections, with and without the reference, and
compare what each finds.

## Load control (added the same day)

The owner asked for Compass's load control in place of the first draft's written rules (two jobs, CPU
under 85%). `scripts/load.py` and `capped.sh` adapt it: three slots, admission on free memory, swap
and a high load ceiling, pause and resume under critical memory, one full suite at a time, and a time
cap that ends the whole process tree. Left out: Compass's run state, dispatcher and checkpoints,
which serve its own workflow. Two choices are Cortado's own: a suite gets 80% of the cores alone and
40% beside other jobs, and subagents, which are not processes, take a slot with `hold`.
