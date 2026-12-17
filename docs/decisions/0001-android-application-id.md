# 0001: The Android application id

- **Date:** 17 December 2026
- **Status:** Accepted
- **Settles:** Open point 1 in the [decision agenda](agenda.md)

## Context

The application id is permanent on Play, and developer verification registers it against the release signing key. The Firebase app and the Android OAuth client need it. The proof of concept used `com.invex.passel.mobileapp`, under which nothing was published.

## Decision

- The application id is **`link.passel.app`**.

## Consequences

- It is the reverse of `passel.link`, which the owner holds, so nobody else can claim it.
- Android App Links can later be verified through `passel.link/.well-known/assetlinks.json`.
- It is fixed from the first Play upload and can never change.
