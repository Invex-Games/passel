# 0006: The signup cap: rules and mechanics

- **Date:** 17 December 2026
- **Status:** Accepted
- **Settles:** Open point 6, and the first question before milestone 2 in the [decision agenda](agenda.md)

## Context

Passel is capped at 100 users. The rules (waitlist, invites, deleted accounts) and the mechanics (counting under concurrency, the owner's account, new devices, an override) needed deciding.

## Decision

- **No waitlist.** A new sign-in after the cap sees a "Passel is full" page, and no email is kept.
- **Invites:** only the owner, through the admin override. Users can't invite.
- **A deleted account frees its place.** The cap counts accounts that exist now.
- **The owner's account counts** toward the 100.
- **Counting:** account creation runs in a transaction that first takes a PostgreSQL transaction-level advisory lock (`pg_advisory_xact_lock` on a fixed key), then counts and inserts. Concurrent sign-ins queue on the lock, so there is no account 101.
- **New devices:** a sign-in for an existing account always succeeds; only creating an account checks the cap.
- **Admin override:** server configuration `Signup:Cap` (default 100) and `Signup:AllowList` (Google subjects or verified emails allowed past the cap). There is no admin UI.

## Consequences

- Tests cover the race, the cap, a new device past the cap, and the allow-list.
- The privacy policy has no waitlist data to describe.
