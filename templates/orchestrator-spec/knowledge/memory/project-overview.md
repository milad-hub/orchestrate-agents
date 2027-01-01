---
id: project-overview
category: memory
title: What the orchestration bundle is and what it is for
applies: *
precedence: 30
---

# Project overview

This bundle installs a manager/researcher/worker/validator/judge multi-agent
orchestration system into a coding CLI. It is markdown, JSON and TOML — there is no
runtime to start and no package to install.

## What it does

A task arrives through `/orchestrate` or by launching the manager agent directly. The
manager classifies the task, discovers what the current session actually has available,
plans, delegates to lower-level agents, reviews every result against repository
evidence, and returns one consolidated answer. The settings decide how many agents run
at once, whether an independent judge reviews the work, and how many correction cycles
follow a rejection. Shipped: one agent, no judge, no cycles.

## What it is not

- Not a framework the user writes code against.
- Not a service. Nothing runs between sessions.
- Not a model provider client. Nothing here calls an API.

## Why it is built this way

Where the harness can constrain a delegate, it does: on Claude Code through tool
allowlists and worktree isolation, because a prompt is a request and a permission is a
guarantee. Codex offers neither per delegate, so there the limits are prompts plus the
manager's review. Everything a user can configure exists in more than one file, and
`verify-install.py` is what proves those copies still agree.

## Where things live

`orchestrator-spec/` is the platform-neutral source of truth. Everything under
`agents/` and `skills/` is generated from it for a specific CLI. Changing behavior means
changing the spec first and regenerating, never editing a generated file directly.
