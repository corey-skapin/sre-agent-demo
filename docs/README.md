# Docs

These pages are for you, the person who cloned this repo, usually working through an AI
tool. New here? Read the [root README](../README.md) for the pitch and the demo menu,
then [getting started](getting-started.md).

## What do you want to do?

| I want to | Read |
| --- | --- |
| Understand what this is and what I get | [Root README](../README.md) |
| Get from a clone to a working agent and a first incident | [Getting started](getting-started.md) |
| Build, verify, park, wake or remove the agent, with every command | [Build, park, wake and remove](build-and-lifecycle.md) |
| Run a demo | [The demos](#the-demos) |
| Present it to an audience | [Presenting](#presenting) |
| Know what it costs and what's been proven live | [Cost](sre-cost-and-demo-fidelity.md), [status and evidence](status-and-evidence.md) |
| Rename things for my customer or my estate | [Reskin guide](reskin-guide.md) |
| Change the agent's configuration or understand how it's built | [Configuration reference](sre-response-plan-automation.md) |
| Change the repo | [Contributing](contributing.md) |

## The demos

Start with T09. Each other demo is a switch in your private skin's
`sre.requiredScenarios`, and each page has its own setup, run steps, limits and what's
been proven live. "Act" numbers follow the order in the presenter guide.

| Demo | Switch | What the audience sees | Page |
| --- | --- | --- | --- |
| Container App restarts | `T09` | The closed loop: alert, investigation, one approved fix, recovery | [T09 runbook](t09-native-containerapp-closed-loop.md) |
| LOB app on an Arc server | `T11` | A hybrid app fails; evidence and a recovery you run | [T11](t11-lob-app-on-arc-bridge.md) |
| The Friday release | `T12` | A bad release breaks checkout; the agent proposes redeploying the last good version | [T12](t12-friday-release.md) |
| Ask it anything (Act 1) | `ASK` | The audience questions the agent about their estate | [Act 1](ask-anything.md) |
| It remembers (Act 3) | `MEMORY` | A new chat already knows the estate and the last incident | [Act 3](it-remembers.md) |
| It works when nothing is broken (Act 4) | `PROACTIVE` | A health check, a Bicep drift scan and a governance deck | [Act 4](proactive-checks.md) |
| The server room (Act 6) | `ARC` | The Arc server's app fails; one repair for you to approve | [Act 6](arc-server-room.md) |

## Presenting

Open `.local/presenter-runsheet.md` and follow it from top to bottom. It has your
resource links and query scope filled in. The Arc repo has its own section.
[delivery-runsheet.md](delivery-runsheet.md) is the template it's generated from. If the
local guide is missing, [generate it](ai-deploy-handbook.md#your-presenter-guide) from
your saved context. [Sales guidance](sre-sales-rollout-guidance.md) helps you plan a
workshop or PoC around the demo.

## All pages

| Page | What it is |
| --- | --- |
| [README.md](README.md) | This index |
| [getting-started.md](getting-started.md) | From clone to first incident |
| [build-and-lifecycle.md](build-and-lifecycle.md) | Build, verify, park, wake and remove |
| [status-and-evidence.md](status-and-evidence.md) | What's been proven live, and the screenshots |
| [ai-deploy-handbook.md](ai-deploy-handbook.md) | Presenter context and guide, LOB and SQL setup, and the steps your AI tool follows |
| [sre-response-plan-automation.md](sre-response-plan-automation.md) | Configuration and lifecycle reference: handler, response plans, protocol pin, readiness |
| [delivery-runsheet.md](delivery-runsheet.md) | Presenter guide template |
| [sre-cost-and-demo-fidelity.md](sre-cost-and-demo-fidelity.md) | What the SRE layer costs and how parking changes it |
| [sre-sales-rollout-guidance.md](sre-sales-rollout-guidance.md) | Workshop and PoC planning |
| [reskin-guide.md](reskin-guide.md) | Names, labels and region in your private skin |
| [contributing.md](contributing.md) | Layout, private-value rules and checks |
| [scenarios/README.md](scenarios/README.md) | The scenario catalog, how to rebuild it and its diagrams |
| [scenarios/out/README.md](scenarios/out/README.md) | The interactive diagrams: how to open, rebuild and verify them |
| The demo pages above | [T09](t09-native-containerapp-closed-loop.md), [T11](t11-lob-app-on-arc-bridge.md), [T12](t12-friday-release.md), [Act 1](ask-anything.md), [Act 3](it-remembers.md), [Act 4](proactive-checks.md), [Act 6](arc-server-room.md) |
