# 0005. ArgoCD on kind, with a runtime release manifest

Status: accepted

## Context
We want GitHub commits tracked and the deployed state tied to Git. ArgoCD syncs
Kubernetes resources. AgentCore runtimes are not Kubernetes resources.

## Options
1. Skip ArgoCD, use CodePipeline for everything (v1 approach).
2. ArgoCD for Kubernetes workloads only, CodePipeline for runtimes.
3. ArgoCD for Kubernetes workloads, plus a runtime release manifest in Git applied by an ArgoCD PostSync Job.

## Decision
Option 3, on a local kind cluster.
- `deploy/gitops/apps/` holds Kubernetes manifests for the chat UI, OpenTelemetry collector, Jaeger, Prometheus and Grafana.
- `deploy/gitops/releases/live.yaml` holds the desired runtime version per endpoint (`staging`, `live`).
- A PostSync Job runs `deploy/agentcore.py promote` for whatever `live.yaml` says, using short-lived AWS credentials delivered as described in ADR 0013. No credentials are stored in Git or in a hand-made Kubernetes Secret.
- Rollback is a `git revert` of the release manifest commit. v1's direct `rollback` command stays as the emergency path.

## Consequences
- ArgoCD shows which Git commit each part runs from, which gives us the commit tracking.
- A local cluster has no uptime guarantee. This is a demonstration of the pattern, not a production control plane. The article must say so.
- Container images are still built by CodeBuild (ARM64), and image tags are written into the manifest.

## Implementation and local verification (Phase 5)
Built in `deploy/gitops/` and run on a local kind cluster (`scripts/gitops_up.sh`, removed with `scripts/gitops_down.sh`). ArgoCD v3.6.7 tracks branch `v2` of `github.com/Neloh/agentcore-enterprise-poc` (public repo, so no repository credentials are needed).
- App of apps: `wayfarer-root` creates `wayfarer-observability` (OpenTelemetry collector, Jaeger, Prometheus, Grafana) and `wayfarer-release` (the release manifest and the promote job).
- Nothing is published from the cluster. The API server listens on 127.0.0.1, and UIs are reached with `kubectl port-forward --address 127.0.0.1`. Grafana's admin password is random, created by the bootstrap script, and never stored in Git. Anonymous access is off.
- The promote job runs after each sync of `wayfarer-release` (a PostSync hook). The release ConfigMap has a content hash in its name, so every change to `releases.json` produces a new run.
- The release file is JSON, because the job image has no YAML library and the job needs no dependencies in dry-run.
- The promote script refuses a `live` version ahead of `staging`, compares against the endpoint's `targetVersion` first so a re-run during an update does not issue a second update, and only updates endpoints that differ. Unit-tested against a fake control plane whose field names were checked against the botocore model.
- The tools were installed from official release binaries with checksum verification, because Homebrew could not run inside the agent's sandbox.

What was run, all on the local cluster, all in dry-run (no AWS calls):
1. Initial sync: all three apps Synced and Healthy on the first pushed commit.
2. Release commit (`live` 1 to 2): ArgoCD synced the new commit and the job planned `live` to 2.
3. Bad release (`live` 5, ahead of `staging` 2): the job refused it with exit code 2, and ArgoCD recorded the sync as failed. The app health badge still showed Healthy, because health only describes the running resources. The failed sync is shown separately as the last sync result.
4. Finding: ArgoCD kept retrying the bad commit with growing backoff (5 attempts seen). One sync runs at a time per app, so the revert commit stayed OutOfSync behind the retries until the operation was terminated by hand (`argocd app terminate-op wayfarer-release --core`). A bad release could therefore delay its own rollback by minutes.
5. Fix: the release app's sync retry is capped at one retry with a 10-second backoff. Re-test: the bad release failed fast, and the revert applied 16 seconds after it was pushed.
6. Rollback by `git revert` of the release commit returned `releases.json` to `live` 1, and ArgoCD synced it.

Not done yet:
- The job has never run with `DRY_RUN=false`. The wayfarer runtime is not deployed, and the short-lived credential flow into the cluster (ADR 0013) is not built.
- The images are pulled from public registries by tag. Pinning by digest would make the cluster reproducible.
- The observability stack is running but receives no telemetry yet. The agent's OpenTelemetry export to the collector is the next step.
- The chat UI is not deployed to the cluster. Its dev server deliberately binds only to 127.0.0.1, and a container version needs its own review of the bind and the auth.

## Lab finding: sessions stay on their version
After the `staging` endpoint moved from version 2 to version 3, requests with an existing runtime session ID still ran version 2 code. Only a new session reached version 3. So "rollback is instant" holds for new sessions only. A session that started on a bad version keeps it until the session ends (idle timeout or explicit stop). Consequences:
- The bake period must allow for old sessions draining.
- An emergency rollback may also need to stop affected sessions (`StopRuntimeSession`). Not built yet.
- v1's article said rollback is a pointer move with no redeploy. That is true, but it needs this qualification.

## Repository move
The project moved to `github.com/Neloh/agentcore-wayfarer` (branch `main`), with full history from branch `v2` of `Neloh/agentcore-enterprise-poc`. The ArgoCD manifests now track the new repository. The verification notes above were recorded against the old repository and branch.
