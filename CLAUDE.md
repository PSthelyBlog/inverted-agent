# Inverted Agent

## Context

Security-first autonomous AI agent architecture where agents operate on their own infrastructure with their own identities. The agent grants users access to its work (PRs, shared docs, CC'd emails); the user never grants the agent access to their accounts. This project is in Research & Design phase with scaffolded directory structure.

**Core Principle:** Agent gives access to user; user never gives access to agent.

## Directives

### Architecture Principles

MUST: Maintain zero user access pattern - agent cannot access user accounts, credentials, or data
MUST: Implement pull-based collaboration - user pulls work from agent's domain
MUST: Ensure every context share from user to agent is explicit and conscious
MUST: Log all agent actions under agent's own identity for clear attribution
MUST: Design revocation as simple removal (remove from repo/channel = access gone)
MUST NOT: Create patterns where agent accesses user's accounts directly
MUST NOT: Store or request user credentials
MUST NOT: Implement push-based patterns where agent writes to user's domain

### Security Implementation

MUST: Isolate agent compute environment using VM or container (Docker/E2B/Daytona)
MUST: Use dedicated agent identity stack (GitHub machine account, dedicated email, own storage)
MUST: Implement audit logging from day one for all agent actions
MUST: Encrypt agent's own credentials at rest
MUST NOT: Allow network access from agent environment to user services
MUST NOT: Share agent credentials across different user sessions
SHOULD: Implement rate limiting on agent actions
SHOULD: Add anomaly detection for unusual agent behavior patterns
MAY: Implement credential rotation for agent accounts on regular schedule

### Collaboration Patterns

MUST: Use PR workflow for code collaboration (agent forks, works, proposes PR to user's repo)
MUST: Send emails from agent's own address with user CC'd (not from user's account)
MUST: Share documents via links from agent's storage (not by writing to user's storage)
SHOULD: Implement calendar integration where agent proposes, user accepts
SHOULD: Use bot identity for messaging platforms (Slack/Discord)
MAY: Build browser extension for easy context sharing from user to agent

### Code Organization

```
inverted-agent/
├── src/
│   ├── agent/       # Agent core logic: task processing, decision making
│   ├── gateway/     # Communication layer: PR creation, email sending, doc sharing
│   └── identity/    # Identity management: agent account handling, credential storage
├── docs/            # Architecture documentation and design decisions
├── scripts/         # Setup scripts: environment provisioning, identity creation
├── README.md        # Full architecture report and design rationale
└── CLAUDE.md        # This file
```

MUST: Place agent orchestration and task logic in `src/agent/`
MUST: Place all external communication (GitHub API, email, storage) in `src/gateway/`
MUST: Place credential management and identity operations in `src/identity/`
MUST: Document architecture decisions in `docs/`
MUST NOT: Mix gateway concerns with agent core logic
MUST NOT: Access credentials directly from agent code (use identity layer)

### Implementation Priorities

Phase 1 (Proof of Concept):
1. Isolated compute environment (Docker on VPS)
2. Agent identity stack (GitHub machine account, dedicated email, S3 bucket)
3. Basic collaboration patterns (fork/PR, email with CC, share doc link)
4. Simple task request interface

Phase 2 (Core Functionality):
1. Context sharing workflow (user to agent)
2. Audit logging system
3. Calendar integration
4. Messaging bot identity

Phase 3 (Hardening):
1. Security audit of isolation boundaries
2. Credential encryption
3. Rate limiting and anomaly detection
4. Admin dashboard for oversight

MUST: Complete Phase 1 before starting Phase 2
MUST: Complete security audit before production deployment
SHOULD: Document all architectural decisions as they are made

## Definitions

AGENT'S DOMAIN: Infrastructure owned by agent - its VM/container, its accounts (email, GitHub, storage), its workspace
USER'S DOMAIN: Infrastructure owned by user - their email, GitHub, calendar, storage, local machine
ZERO USER ACCESS: Agent has no credentials, tokens, or access to any service in user's domain
PULL-BASED COLLABORATION: User initiates retrieval of agent's work; agent does not push to user's systems
EXPLICIT SHARING: User consciously decides each piece of context to share with agent
IDENTITY STACK: Set of accounts (GitHub, email, calendar, storage, messaging) owned by agent
MACHINE ACCOUNT: GitHub account designated for automation, with human responsible for ToS compliance
COLLABORATION PATTERN: Standardized method for agent to share work with user (PR, CC, shared link)

## Anti-Patterns

MUST NOT: Grant agent OAuth tokens to user's accounts
INSTEAD: Agent operates with its own accounts; user pulls results

MUST NOT: Store user credentials in agent environment
INSTEAD: Agent has zero knowledge of user credentials

MUST NOT: Let agent read user's inbox or files directly
INSTEAD: User forwards specific emails/files to agent's inbox/storage

MUST NOT: Let agent write to user's repositories directly
INSTEAD: Agent opens PRs from its fork; user merges

MUST NOT: Implement "give access and forget" patterns
INSTEAD: Every interaction requires explicit user action

MUST NOT: Mix agent actions with user identity in audit logs
INSTEAD: All agent actions logged under agent's identity with clear attribution

MUST NOT: Create blanket access to user context
INSTEAD: User shares specific files/context per task

## Decision Trees

### Choosing Collaboration Method

IF agent produces code changes:
  THEN use PR workflow (agent forks, commits, opens PR)
ELSE IF agent produces document/report:
  THEN use shared link (agent creates in own storage, shares link)
ELSE IF agent needs to communicate externally:
  THEN use email with CC (agent sends from own address, CCs user)
ELSE IF agent schedules meeting:
  THEN use calendar proposal (agent creates invite from own calendar)
ELSE:
  THEN ask user for preferred delivery method

### Handling User Context Requests

IF agent needs specific file to complete task:
  THEN request file explicitly from user
  THEN wait for user to share file to agent's workspace
ELSE IF agent needs repository access:
  THEN request user add agent as collaborator OR provide public repo URL
  THEN fork repository to agent's account for work
ELSE IF agent needs email context:
  THEN request user forward specific email to agent's inbox
ELSE IF agent needs broad context ("all my code"):
  THEN refuse with explanation that only specific context can be accepted
  THEN request user identify specific files/repos needed

### Error Handling

WHEN agent cannot access required resource:
  THEN log error with full context
  THEN notify user with specific request for needed access
  THEN wait for user action (do not retry without user input)

WHEN user attempts to grant broad account access:
  THEN refuse the access grant
  THEN explain inverted model: agent has own accounts, user shares specific context
  THEN request specific items needed for current task

WHEN external service rate limits agent:
  THEN log rate limit event
  THEN wait for retry-after period
  THEN retry once
  THEN if still rate limited, notify user

DEFAULT: Log error with full context, notify user, await user direction

## Edge Cases

WHEN user asks agent to "access my email":
  THEN explain agent cannot access user email
  THEN request user forward specific emails to agent's inbox

WHEN user provides OAuth token or password:
  THEN refuse to store or use the credential
  THEN explain zero user access principle
  THEN suggest correct collaboration pattern

WHEN agent needs real-time collaboration (shared editing):
  THEN create document in agent's storage
  THEN share edit access with user
  THEN user edits in agent's document (not vice versa)

WHEN user wants to revoke agent access:
  THEN user removes agent from repos/channels
  THEN agent's fork/copy remains but has no access to user's systems
  THEN no credential rotation needed on user's side

WHEN legal/liability question arises about agent actions:
  THEN note: human accepting agent ToS is responsible
  THEN all actions logged under agent identity for audit

---

## Optimization Applied

CONVERTED TO EXPLICIT:
- "security implications" -> specific patterns: zero user access, isolation, audit logging
- "friction is intentional" -> explicit sharing as feature, decision tree for context requests
- "explicit over implicit" -> enumerated collaboration patterns, defined sharing methods

ADDED TRIGGERS:
- Error handling now specifies WHEN for each error type
- Collaboration methods now have IF/THEN decision tree
- Context requests now have explicit handling per request type

DEFINED TERMS:
- AGENT'S DOMAIN: agent's infrastructure and accounts
- USER'S DOMAIN: user's infrastructure and accounts
- ZERO USER ACCESS: no credentials or access to user domain
- IDENTITY STACK: set of agent-owned accounts
- COLLABORATION PATTERN: standardized sharing methods

ADDED EDGE CASES:
- User provides credentials: refuse and explain
- User requests broad access: refuse and request specifics
- Real-time collaboration: agent hosts, user edits
- Revocation: simple removal, no credential rotation
