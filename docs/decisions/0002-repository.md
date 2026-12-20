# 0002: The repository: public, MIT

- **Date:** 17 December 2026
- **Status:** Accepted
- **Settles:** Open point 2 in the [decision agenda](agenda.md)

## Context

Visibility sets the deploy gate. On GitHub Free, a public repository gets environments, environment secrets and required reviewers; a private one needs GitHub Pro for environment secrets, and gets no required reviewers below Enterprise.

## Decision

- The repository is **public**, named **`passel`**, under the same GitHub organisation as Atom.
- The license is **MIT**, the same as Atom.
- The `production` environment requires the owner as reviewer, without "Prevent self-review".

## Consequences

- The deploy gate in the kickoff brief's [Secrets](../history/kickoff.md#secrets) section works as designed, at no cost.
- The server's own secrets never go through CI, so publishing the code exposes none of them.
- Workflows never use `pull_request_target`; forks run CI on public values only.
- Add `LICENSE` (MIT) with the first push in milestone 3.
- **18 December 2026:** the repository was pushed early, in milestone 2 ([0015](0015-pull-requests-from-milestone-2.md)), without a license file, so `LICENSE` (MIT, copyright Invex Games) was added afterwards in its own pull request.
