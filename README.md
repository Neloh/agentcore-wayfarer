# Wayfarer: a multi-agent travel concierge on Amazon Bedrock AgentCore

Wayfarer is a sample travel and resort booking concierge. A supervisor agent and five
specialists (profile, search, itinerary, payments, care) run on Amazon Bedrock AgentCore
Runtime with Strands Agents. It remembers each user's preferences in AgentCore Memory,
stays inside a written scope, never books without the user's explicit confirmation, and is
operated like a distributed system: idempotent API, bounded retries, versioned releases
and rollback.

Article: [Building a multi-agent travel concierge on Amazon Bedrock AgentCore](https://dev.to/neloh/building-a-multi-agent-travel-concierge-on-amazon-bedrock-agentcore-memory-guardrails-29d8) (source in `docs/article/`).

This is sample code for learning, not an official AWS solution. Flights, resorts and
payments are simulated. Nothing is booked or charged.

It grew out of [agentcore-enterprise-poc](https://github.com/Neloh/agentcore-enterprise-poc)
(a single A2A agent with MCP tools, guardrails, CI/CD and rollback). This repository keeps that
history and builds on it.

## What is in here

| Path | What it is |
|---|---|
| `docs/` | Scope charter, 15 architecture decision records, sequence diagrams, draw.io diagrams, real-model findings, log review |
| `services/wayfarer/` | Supervisor and specialist agents, safety harness, AgentCore Memory store, knowledge graph, runtime entrypoint |
| `services/adapter/` | API Gateway Lambda adapter: Cognito identity, request-level idempotency on DynamoDB, retries |
| `ui/` | Local dev UI (loopback only) and the hosted UI (S3 + CloudFront, Cognito sign-in with PKCE) |
| `infra/` | CloudFormation: guardrail, runtime prerequisites, API, hosting, BYO EFS for proprietary knowledge |
| `evals/` | Guardrail cases (ApplyGuardrail) and real-model behaviour cases |
| `deploy/` | Release tooling (versions, endpoints, rollback) and GitOps manifests for a local kind + ArgoCD demo |
| `knowledge/` | Sample proprietary knowledge: graph nodes and edges with source files |
| `tests/` | 175 offline tests (stub model, emulated DynamoDB) |

`services/agent/` and `services/mcp_tools/` are the v1 agent and tool server, kept for reference.

## Try it locally (no AWS needed)

```bash
python3.12 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt
.venv/bin/python -m pytest -q tests
.venv/bin/python ui/dev_server.py      # http://127.0.0.1:8765, scripted stub model
```

## What was verified, and what was not

Read `docs/real-model-findings.md` and `docs/log-review-and-teardown.md` first. In short:
- Verified in a lab account (us-east-1): AgentCore Memory isolation and deletion, the guardrail
  (42 cases), the deployed runtime against Claude Haiku 4.5, a hosted prod/dev test through
  API Gateway and Cognito, idempotent replay and key-reuse rejection.
- The offline tests use a scripted model. They prove the harness, not model behaviour.
- Not built yet: Cedar policies through AgentCore Gateway, the Slack handoff, sandbox payment
  adapters, the VPC/EFS knowledge mount in AWS, AgentCore Evaluations.
