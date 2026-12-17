# 0012: FCM authentication: a no-organisation project and a scoped key

- **Date:** 17 December 2026
- **Status:** Accepted
- **Settles:** The fifth question before milestone 2 in the [decision agenda](agenda.md)

## Context

A Google Cloud organisation created after May 2024 blocks service-account keys by default. Workload identity federation needs an identity provider whose tokens Google trusts, which a self-hosted server doesn't have.

## Decision

- The Google Cloud project is created under **"No organization"**.
- The server sends through FCM HTTP v1 with a **service-account key** that has only the Firebase Cloud Messaging role.
- The key lives only in the server's root-only `.env` or a Compose secret, never in CI, and is **rotated yearly**.

## Consequences

- On Azure, switch to workload identity federation with the Container App's managed identity, and delete the key.
