# Decisions

Each record says what was decided, when and why. Up to 0015 they were made in the decision session on 17 December 2026, from [the agenda](agenda.md).

| Record | Decision |
|-|-|
| [0001](0001-android-application-id.md) | The Android application id |
| [0002](0002-repository.md) | The repository: public, MIT |
| [0003](0003-one-origin.md) | One origin for the web app and the API |
| [0004](0004-web-app-base.md) | SvelteKit with the static adapter for the web app |
| [0005](0005-sign-in-providers.md) | Google sign-in only at launch |
| [0006](0006-signup-cap.md) | The signup cap: rules and mechanics |
| [0007](0007-no-pre-prod.md) | No pre-production environment at launch |
| [0008](0008-android-distribution.md) | Android distribution: Play, plus APKs on GitHub Releases |
| [0009](0009-backups.md) | Backups: restic to Azure Blob Storage |
| [0010](0010-privacy-and-deletion.md) | Privacy, deletion and contact |
| [0011](0011-monitoring.md) | Monitoring: log-based alerts with Loki and Grafana |
| [0012](0012-fcm-authentication.md) | FCM authentication: a no-organisation project and a scoped key |
| [0013](0013-cost-and-donations.md) | Costs and the donation channel |
| [0014](0014-owner-only-steps.md) | The owner-only steps, in order |
| [0015](0015-pull-requests-from-milestone-2.md) | Pull requests from milestone 2 |
| [0016](0016-milestone-3-deploy.md) | Milestone 3's first deploy, public images, and monitoring and the APK in milestone 3 |
| [0017](0017-tokens-and-limits.md) | Token lifetimes, file quotas and the send limit |
| [0018](0018-devices-and-push.md) | Devices and push notifications: data-only pushes, Android only, devices are installations |
| [0019](0019-files.md) | Files: kept until deleted, a full quota refuses, one-request uploads, on the server's disk |
| [0020](0020-item-limit.md) | The item limit: 10,000 a user, and at the limit a new item is refused |

A new decision gets the next number, the date and its status, in the same shape.
