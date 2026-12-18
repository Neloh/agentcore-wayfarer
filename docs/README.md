# Wayfarer (v2): design documentation

Wayfarer is a travel and resort booking concierge built on Amazon Bedrock AgentCore.
It is the second iteration of this repo. v1 (branch `main`) showed how to host, secure,
ship and roll back one agent. v2 turns that into an end-to-end problem: a multi-agent
concierge that remembers its users, stays inside a defined scope, and is operated like
a distributed system.

Status: design phase. Nothing in v2 has been deployed. Items marked "To verify" are
assumptions that must be confirmed in a lab account before they appear in any article.

## Fixed inputs

| Input | Value |
|---|---|
| Repo / branch | `Neloh/agentcore-wayfarer`, branch `main` (started as branch `v2` of `Neloh/agentcore-enterprise-poc`) |
| Region | us-east-1 |
| Cluster for GitOps | local kind cluster running ArgoCD |
| Knowledge graph | in-memory graph, no managed graph database |
| First third-party MCP integration | Slack |
| Supplier data | mocked flights and resorts. No real bookings, no real charges |
| Chat | web chat UI, plus a shell/tmux view of the agent swarm |

## Contents

- [Scope charter](scope-charter.md): what the agent may and may not do
- [Architecture decision records](adr/): one file per decision
- [Diagrams](diagrams/): draw.io sources
- [Sequence diagrams](sequences/): Mermaid, rendered by GitHub
- [Real-model findings](real-model-findings.md) and [log review and teardown](log-review-and-teardown.md)

## Build order

Progress: offline build, guardrail, AgentCore deployment, real-model evals and a hosted prod/dev test done. Runtime and hosting deleted after the test; see log-review-and-teardown.md.

0. Design docs (this folder)
1. Supervisor and specialist agents, offline against the stub model
2. API Gateway adapter and idempotency layer
3. Memory, EFS workspace, in-memory knowledge graph
4. Cedar policies, guardrails, payment adapters
5. OpenTelemetry, Jaeger, Prometheus, Grafana, ArgoCD release manifests
6. Slack MCP integration
7. Evaluations and pipeline gate
8. Lab deployment, testing, article

## ADR index

| # | Decision |
|---|---|
| 0001 | Modular monolith first, with MCP and A2A seams |
| 0002 | API Gateway plus a thin adapter for routing |
| 0003 | Idempotency design |
| 0004 | Telemetry: OpenTelemetry, Jaeger, Prometheus, CloudWatch |
| 0005 | ArgoCD on kind, with a runtime release manifest |
| 0006 | Third-party tools through AgentCore Gateway, Slack first |
| 0007 | Payments by tokenized hand-off, no card data in the agent |
| 0008 | Memory model and per-user isolation |
| 0009 | Knowledge: EFS files and an in-memory graph |
| 0010 | Scope enforcement in layers |
| 0011 | Swarm with one supervisor, and the shell view |
| 0012 | Mocked suppliers and failure injection |
| 0013 | Secrets and credentials handling |
| 0014 | HTTP protocol for the wayfarer runtime, not A2A for now |
| 0015 | Bedrock Guardrail configuration, and what it does not cover |
