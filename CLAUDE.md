# Claude Code Instructions for Inverted Agent

## Project Overview

This project implements an **inverted agent architecture** where AI agents operate on their own dedicated systems with their own identities. The key principle:

> The agent gives access to the user when asked, but the user never gives any access to its services to the agent.

This is the opposite of traditional agent architectures (like Moltbot) where users grant agents access to their accounts.

## Core Concept

```
TRADITIONAL (unsafe):     User ──grants access──► Agent
INVERTED (this project):  Agent ──grants access──► User
```

The agent:
- Has its own VM/container
- Has its own GitHub account, email, calendar, storage
- Works autonomously in its own domain
- Shares results with user via PRs, shared docs, CC'd emails
- Never accesses user's accounts directly

## Project Structure

```
inverted-agent/
├── README.md           # Full architecture report
├── CLAUDE.md           # This file
├── LICENSE             # MIT
├── docs/               # Additional documentation
├── src/
│   ├── agent/          # Agent core logic
│   ├── gateway/        # Communication layer
│   └── identity/       # Identity management
└── scripts/            # Setup and utility scripts
```

## Key Design Decisions

1. **Zero user access**: Agent literally cannot access user's accounts
2. **Pull, not push**: User pulls work from agent's domain
3. **Explicit sharing**: Every piece of context user shares is conscious
4. **Clear attribution**: All agent actions logged under agent's identity
5. **Simple revocation**: Remove agent from repo/channel = access gone

## Implementation Priorities

1. Isolated compute environment (Docker/E2B/Daytona)
2. Agent identity stack (GitHub machine account, dedicated email)
3. Collaboration patterns (PR workflow, email CC, doc sharing)
4. Audit logging from day one

## When Working on This Project

- Always consider the security implications of any access pattern
- The friction of indirect access is intentional - it's a feature
- Prefer explicit over implicit (user consciously shares, agent explicitly delivers)
- Reference README.md for full architecture details
