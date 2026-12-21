# 0017: Token lifetimes, file quotas and the send limit

- **Date:** 20 December 2026
- **Status:** Accepted
- **Settles:** The numbers behind Google sign-in ([0005](0005-sign-in-providers.md)), the per-user file quota that [0011](0011-monitoring.md) sizes the disk by, and the per-user send limit

## Context

Google sign-in exchanges a Google ID token once for Passel's own tokens ([API contract](../api/README.md#authentication)). That needs an access token lifetime and rules for refresh tokens. The later files feature needs a size limit and a quota, and 0011 asks for quotas that still fit the disk when all 100 users fill theirs. Sends needed a rate limit.

## Decision

Decided by the owner on 20 December 2026:

- **Access tokens last 15 minutes.**
- **Refresh tokens:** one per installation, rotated on every use, and expiring after 90 days unused. Presenting a refresh token that was already rotated revokes that installation, which signs that device out.
- **Files:** at most 100 MB each, and 1 GB per user, so 100 full quotas are 100 GB.
- **Sends:** at most 60 a minute per user. Past that the API answers **429** with `Retry-After`.

## Consequences

- An event stream ends when the access token that opened it expires, so a client reconnects at least every 15 minutes, with a fresh token.
- A client must not refresh twice at once with the same token: the second refresh counts as reuse and signs the device out. Each client runs one refresh at a time.
- The API checks on every request that an access token's installation still exists, so signing out or a detected reuse refuses that installation's access tokens from the next request on, not 15 minutes later. An event stream already open ends when its token expires.
  - **Amended 22 December 2026:** an event stream already open now ends at once too, on every API instance, when its installation signs out or is signed out by a detected reuse, as 0018 already did for a device signed out from another one. The tokens and their lifetimes are unchanged.
- The server's disk needs room for 100 GB of files on top of the database ([0011](0011-monitoring.md)).
- The token lifetimes are built with Google sign-in. The file limits come with files, and the send limit in a later pull request with the other per-user limits.
