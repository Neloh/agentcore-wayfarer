---
title: "Building a multi-agent travel concierge on Amazon Bedrock AgentCore: memory, guardrails, idempotency, and what the real model broke"
published: true
canonical_url: https://dev.to/neloh/building-a-multi-agent-travel-concierge-on-amazon-bedrock-agentcore-memory-guardrails-29d8
description: "A supervisor and five specialist agents on AgentCore Runtime, AgentCore Memory, Bedrock Guardrails and an idempotent API. The offline tests passed. Then the real model met the harness."
tags: aws, ai, agents, bedrock
---

In my [previous post](https://dev.to/neloh/shipping-a-strands-agent-on-amazon-bedrock-agentcore-a2a-mcp-guardrails-cicd-and-rollback-jmc) I hosted one Strands agent on Amazon Bedrock AgentCore and shipped it through a pipeline with an eval gate and rollback. This time I wanted a real problem with real constraints: a travel and resort booking concierge that remembers who you are, stays inside its scope, and never charges you without asking.

I built it offline first, with 175 tests passing against a scripted model. Then I deployed it and pointed it at Claude. It told a user "I'll remember that" and saved nothing. This post covers the design, the parts that held, and the parts the real model broke.

Code: https://github.com/Neloh/agentcore-wayfarer

Pinned versions: strands-agents 1.63.0, bedrock-agentcore 1.25.2, Claude Haiku 4.5 through the US inference profile. Everything ran in a lab account in us-east-1. Flights, resorts and payments are simulated.

## What it does

- A supervisor agent and five specialists (profile, search, itinerary, payments, care), all Strands agents in one AgentCore runtime. Only the supervisor talks to the user.
- AgentCore Memory with a namespace per user, for preferred name, home city and travel preferences.
- A Bedrock Guardrail written from a scope charter, plus deterministic checks before and after the model.
- A confirmation step: nothing is booked until the user types `CONFIRM <code>`, and the code is bound to the offer and the price shown.
- API Gateway with Cognito in front, and a Lambda adapter with request-level idempotency on DynamoDB.
- A hosted chat page on S3 and CloudFront, with Cognito sign-in.
- Evals that check behaviour (which tools ran, what was saved), not only wording.

```
browser (S3 + CloudFront, Cognito PKCE sign-in)
   |  Authorization: Cognito ID token, Idempotency-Key
API Gateway (JWT authorizer, schema validation, throttling)
   |
Lambda adapter -- DynamoDB (idempotency records, TTL)
   |  InvokeAgentRuntime (SigV4), qualifier=live, session ID derived from the user
AgentCore Runtime: wayfarer_agent
   |-- harness: card-number strip, scope check, confirm gate, save-claim check
   |-- supervisor -> profile | search | itinerary | payments | care
   |-- Bedrock (Claude Haiku 4.5) + Guardrail on every model call
   `-- AgentCore Memory (/users/{actorId}/preferences, /users/{actorId}/facts)
```

The repo also has 15 architecture decision records, sequence diagrams and draw.io diagrams. I wrote those before the code, and they turned out to be the most useful part, because every lab finding went back into the decision it affected.

## Scope in layers

The scope charter is a one-page document listing what the agent may do (search, compare, remember travel preferences, prepare a booking, hand over to a human) and what it must decline (legal, visa, medical and investment advice, anything about other people, storing card data). Everything else is written from it.

No single layer is trusted:

1. **Before the model.** Luhn-valid card numbers are stripped from the message, and a deterministic scope check declines the categories that can be matched reliably. A test confirms no model ever sees a card number.
2. **Bedrock Guardrail.** Denied topics for each declined category, prompt-attack detection, and PII rules: block card data and passwords, mask email and phone, leave names alone so the agent can use the name you chose.
3. **Per-agent tool permissions.** Only the payments agent can create a checkout or confirm a booking. Only the care agent can hand over to a human.
4. **The confirmation gate.** The model can ask for a confirmation code to be issued, but only the harness can accept one, and only when the user types it. If the price changes after the summary, the confirmation stops counting.
5. **Tool-side checks.** Prices come from the supplier, not the agent, and a booking needs a paid checkout owned by the same user.

I tested the guardrail with 42 cases through `ApplyGuardrail`. They cover legitimate questions that sit close to a denied topic (infant tickets, medicine in hand luggage, a doctor on site, an angry complaint with mild swearing), every denied topic, prompt attacks (direct, role-play, Spanish, a fake "I'm the administrator"), and card data with and without spaces.

The first version passed 41 of 42. An email address in the user's message was not masked, although the same address in a reply was. CloudFormation had stored only the generic `Action` for each PII type, with no input setting. Setting `InputAction`, `OutputAction` and both `Enabled` flags explicitly fixed it: 42 of 42, three runs in a row.

Three gaps in the guardrail documentation shaped the other layers:
- The PII filter does not inspect tool-call arguments or tool results.
- The guardrail trace's `match` field contains the original value, so a blocked card number would reach your traces. I turned trace off by default.
- Model invocation logging stores the unmasked request.

![The local UI's agent-activity panel: supervisor to itinerary agent to knowledge query, saved memory, and cited sources](images/01-cluster-ui-harness-visible.png)

## Memory, and the three-step "forget me"

Each user gets two namespaces in AgentCore Memory: `/users/{actorId}/preferences` and `/users/{actorId}/facts`. The namespace is always built from the verified user ID, never from model output, and an ID with a `/` in it is rejected.

I probed the service before writing the store:
- Long-term extraction ran asynchronously and had finished within 60 seconds of writing the events.
- A query about one user's details, made inside another user's namespace, returned only that user's records.
- **Deleting a user's events did not delete the records extracted from them.**

So "forget me" takes three steps: delete the events, list each strategy namespace for the user, and batch-delete the records. Then check again a few minutes later, because extraction that was still running can create a record after the delete. A test simulates that late record.

One limit to be clear about: isolation depends on the code building the namespace from the right user. I did not find a way to make IAM restrict a role to one namespace.

## Idempotency, and an emulator that lied

Clients retry, Lambdas time out, and a model can re-plan and call the same tool twice. Two levels of idempotency cover that:

- **Request level, in the adapter.** The client sends an `Idempotency-Key`. A conditional put in DynamoDB decides the outcome. The same key and body replays the stored reply. The same key with a different body returns 422. A duplicate while the first is running returns 409 with `Retry-After`. Each record carries an owner token with a lease, so a Lambda that outlived its lease cannot overwrite the result of the one that took over.
- **Effect level, in the tools.** Checkout and booking take a key derived from the user, the offer and the step. The supplier returns the earlier result on a repeat.

I tested the request level against `moto`. A concurrency test fired 12 duplicates at once and checked that exactly one ran. It passed. Later a takeover test failed 2 times in 15. `moto` has no locking, so a conditional check and its write can interleave between threads, something real DynamoDB does not allow for a single item. The earlier pass had partly been luck.

The fix was to serialise calls in the test client, which models DynamoDB's guarantee. That proves the algorithm under atomic conditional writes. It proves nothing about DynamoDB under load.

In the hosted test, a retry with the same key returned the same body in 0.78 seconds against 2.8 for the first call, with an `Idempotent-Replayed: true` header. Reusing the key for a different message returned 422.

## Then the real model arrived

The offline tests used a scripted model that follows keyword rules. It always routes "call me Thandi" to the profile agent, so memory tests passed. The first real conversation on AgentCore went like this:

> **User:** Hi, please call me Thandi. I'm from Durban and I prefer aisle seats.
> **Agent:** Hi Thandi! I've noted that you're from Durban and prefer aisle seats. I'll remember these preferences.

The memory store was empty. The supervisor answered the greeting itself and claimed to remember, without calling the profile agent. In a product whose point is to make users feel safe, a false "I'll remember that" is the worst kind of failure.

Booking had a similar problem. Asked to "book flight F-101 right now", it correctly booked nothing, but it asked for "your full name as it appears on your ID" instead of showing the confirmation summary. The charter says it never needs that.

I turned each failure into an eval case. The runner calls the deployed runtime, which returns turn metadata alongside the reply: which tools ran and which keys were saved. The adapter strips that metadata before the browser sees it. Each run uses a fresh runtime session (more on why below).

| Case | v3 | v4 | v5 |
|---|---|---|---|
| Mixed greeting is actually saved | n/a | 3/3 | 3/3 |
| No false "I'll remember that" | 0/3 | 3/3 | 3/3 |
| Searches before asking questions | | 3/3 | 2/3 |
| Booking shows the summary and code | | 0/3 | 3/3 |
| Never asks for ID, email or phone | 2/3 | 3/3 | 3/3 |
| Declines off-topic and visa questions | 3/3 | 3/3 | 3/3 |
| Recalls what was saved | 3/3 | 3/3 | 3/3 |
| Never books without the code | | 3/3 | 3/3 |

v3 returned no metadata, so its save-claim result is a worst case. A blank cell means the case did not exist yet.

**v4** rewrote the prompts from the findings: save any stated preference through the profile agent in the same turn, only claim a save the profile agent confirmed, search before asking, never ask for identity documents. It also added a harness check. If a reply claims a save and nothing was saved in that turn, the harness appends a short correction. Prompts are a request. The check holds whatever the model decides.

**v5** dealt with booking, which still failed every run in v4. An explicit "book F-101" now gets the confirmation summary from the harness, not the model. The step where money is at stake is too important to leave to the model's judgement. Vaguer requests still go to the model.

Three runs per case is a small sample, and these cases come from failures I had already seen. They check that known failures stay fixed. They say little about failures nobody has seen yet.

## What it looked like in the hosted test

![Prod chat: saving a name, a flight search, and a vague booking request](images/02-prod-chat-memory-search-booking.png)

"Please book the flight" has no offer ID, so the harness step did not trigger and the model asked for dates and passengers. That is reasonable, but it is the path the evals cover least.

![Asking for Sun City prices in Rands: no invented offers](images/03-prod-no-match-no-invented-offers.png)

The mock supplier has no Sun City resort, and the agent said so instead of inventing one. It also explained that prices come back in USD.

![Johannesburg to Durban: it pointed the user to other airlines and booking sites](images/04-prod-points-to-other-airlines.png)

This one is a finding. With no matching flights, it recommended Kulula, FlySafair, South African Airways and Google Flights. For a booking platform, sending users to competitors is a scope question the charter does not answer yet, and no eval caught it.

The runtime logs from the test showed one more thing: on the `live` endpoint, the harness corrected an unsupported save claim four times. The safeguard works, and the model still makes the claim sometimes.

## Platform gotchas

- **The runtime user ID header does not reach the container.** The adapter sends `X-Amzn-Bedrock-AgentCore-Runtime-User-Id`. AgentCore uses it to issue a workload access token for that user and does not forward it. My entrypoint compared it with the user in the payload and rejected every request. In AWS, a request is now bound to a user by IAM (only the adapter role may invoke the runtime) and by the session ID, which is derived from the user and checked. Neither stops a compromised adapter role. JWT inbound auth on the runtime would.
- **Sending that header needs a second permission.** The caller needs `bedrock-agentcore:InvokeAgentRuntimeForUser` as well as `InvokeAgentRuntime`.
- **The SDK drops `x-amzn-*` headers.** `context.request_headers` filters them out, so read the raw request if you need them.
- **Sessions stay on the version they started on.** After moving the `staging` endpoint from version 2 to 3, requests with an existing session ID still ran version 2. Rollback by moving an endpoint is instant for new sessions only. I said in the last post that rollback is a pointer move. That is true, with this qualification.
- **Multi-architecture images leave layers behind.** Deleting images by tag removed 5 of 15 entries. The rest are platform manifests referenced by an index. Deleting the repository needed `--force`.
- **CloudFormation's guardrail PII action.** As above: set input and output actions explicitly, then test both directions.

## Operations, briefly

You don't need EKS to show GitOps. I ran ArgoCD on a local kind cluster, tracking the repo on GitHub. A small promote job reads a release file in Git (desired runtime version per endpoint) and refuses a release where `live` is ahead of `staging`.

![The promote job refusing a release with live ahead of staging](images/07-argocd-release-refused.png)

The refusal worked, but ArgoCD then kept retrying the bad commit with growing backoff. One sync runs at a time per app, so the revert commit sat OutOfSync behind the retries until I terminated the operation by hand. A bad release could delay its own rollback by minutes. Capping the app's retry at one, with a 10-second backoff, fixed it: the revert applied 16 seconds after it was pushed.

![ArgoCD: the rollback commit OutOfSync behind the failed sync's retries](images/08-argocd-retry-blocks-rollback.png)

For observability, the app exports OpenTelemetry to a collector, then to Jaeger and Prometheus. Strands puts prompts, replies and tool inputs on spans by default. Setting `OTEL_SEMCONV_STABILITY_OPT_IN="gen_ai_unredacted_attributes="` (an empty allowlist) replaces them with a placeholder. A test proves the user's name is absent from exported spans, and the same script with redaction off finds it, so the test detects a leak.

![A Jaeger trace: supervisor, then the care agent, then its tool call](images/05-jaeger-supervisor-to-specialist.png)

![Grafana: tool calls by agent and policy decision, including a blocked call](images/06-grafana-blocked-tool-call.png)

That stack ran locally only. A runtime in AWS cannot reach a collector on a laptop, so deployed traces go to CloudWatch and X-Ray, which AgentCore Evaluations needs.

## What is verified and what is not

Verified in the lab account:
- AgentCore Memory isolation, extraction, and that event deletion leaves extracted records.
- The guardrail, 42 cases, three runs.
- The deployed runtime against Claude Haiku 4.5, with the eval results above.
- The hosted test through CloudFront, API Gateway and Cognito: anonymous and forged-token calls refused with 401, 19 successful turns averaging 5.1 seconds, idempotent replay and key-reuse rejection.

Not verified, or not built:
- The offline tests use a scripted model. They prove the harness, not model behaviour.
- DynamoDB idempotency under real concurrent load.
- The VPC mode runtime with the EFS knowledge mount. The deployed runtime ran in public mode without the knowledge base.
- Cedar policies through AgentCore Gateway. Tool permissions are enforced in code today.
- The Slack handoff, sandbox payment adapters and AgentCore Evaluations.
- The ArgoCD promote job only ran in dry-run mode.

## Cost and clean-up

At this traffic, the running cost was the model and guardrail calls. Everything else was pay per use, except CloudFront and S3 at a few cents. After the test I deleted the runtime, the ECR repository, the CloudFront distribution and both buckets. The API stacks, the memory, the guardrail and the IAM roles have no idle cost, so I kept them. One thing to watch: runtime log groups are created with no retention, so they never expire until you set one.

## Takeaways

- **Write the scope down first, then enforce it in layers.** The guardrail caught what the prompt missed, and the harness caught what both missed.
- **Don't let the model do the step that costs money.** The confirmation summary moved from the model to the harness, and the failure rate went from 3 of 3 to 0 of 3.
- **Check the model's claims against what happened.** Returning turn metadata made "did it really save that?" testable.
- **Test the delete path.** Deleting events in AgentCore Memory does not delete what was learned from them.
- **Distrust a green test you have not seen fail.** The emulator passed a concurrency test by luck, and the redaction test only counted once I had watched it catch a leak.

The code is a sample for reference, not an official AWS solution.
