# Release and rollback through ArgoCD

Covers ADR 0005.

```mermaid
sequenceDiagram
    autonumber
    participant Dev as Developer
    participant GH as GitHub (main)
    participant CB as CodeBuild (ARM64)
    participant ECR as ECR
    participant AC as ArgoCD (kind)
    participant J as PostSync Job
    participant CP as AgentCore control plane
    participant EV as Eval gate

    Dev->>GH: merge change
    GH->>CB: build, unit tests, offline integration test
    CB->>ECR: push image (immutable tag)
    CB->>GH: commit new tag to releases/live.yaml (staging first)
    AC->>GH: detects commit, syncs
    AC->>J: run PostSync
    J->>CP: UpdateAgentRuntime (new version), point staging endpoint
    J->>EV: run golden, safety and scope evals
    EV-->>J: pass or fail
    alt pass, after approval
        Dev->>GH: commit live.yaml to promote
        AC->>J: PostSync
        J->>CP: point live endpoint at new version, store previous version
        J->>J: bake on composite alarm
        opt alarm fires
            J->>CP: point live endpoint at previous version
        end
    else fail
        J-->>Dev: staging stays on new version, live untouched
    end
    Note over Dev,GH: Manual rollback = git revert of the live.yaml commit.<br/>Emergency rollback = deploy/agentcore.py rollback.
```
