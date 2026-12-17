# 0007: No pre-production environment at launch

- **Date:** 17 December 2026
- **Status:** Accepted
- **Settles:** Open point 7 in the [decision agenda](agenda.md)

## Context

A pre-prod on the production server would need production's approval anyway, because a deploy gets the whole Docker daemon, and would add a second database, DNS name and set of redirect URIs.

## Decision

- **No pre-prod at launch.**
- Changes are verified locally under Aspire and in CI.
- Production is deployed by image digest, followed by a smoke test, with a one-command rollback to the previous tag. Migrations are add-only, so a rollback is safe.

## Consequences

- One `production` environment and one Compose stack.
- Revisit when Passel moves to Azure, where a separate environment is cheap.
