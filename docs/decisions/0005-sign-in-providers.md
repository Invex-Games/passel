# 0005: Google sign-in only at launch

- **Date:** 17 December 2026
- **Status:** Accepted
- **Settles:** Open point 5 in the [decision agenda](agenda.md)

## Context

Launch could offer Google only, or Microsoft too.

## Decision

- **Google only** at launch.
- Users are keyed by issuer and subject, never by email.

## Consequences

- Adding Microsoft later is a new provider, not a migration.
- Only one set of OAuth clients (web, extension, Android) is needed now.
