# 0009: Backups: restic to Azure Blob Storage

- **Date:** 17 December 2026
- **Status:** Accepted
- **Settles:** The second question before milestone 2 in the [decision agenda](agenda.md)

## Context

The proof of concept dumped backups onto the same host. Backups need to be encrypted and off the server, with a stated recovery point, retention and a restore drill. The owner asked for Azure storage, which also fits the path to Azure.

## Decision

- Every night, the database dump and the files are archived together, encrypted with **restic**, and sent to **Azure Blob Storage**: a Standard storage account, **Hot tier, locally redundant (LRS)**.
- restic authenticates with a **SAS token scoped to one container**, never the account key.
- **Recovery point:** 24 hours. **Recovery time:** under 2 hours, from the documented restore.
- **Retention:** 7 daily, 4 weekly and 3 monthly snapshots, so a deleted account's data is gone from backups within 90 days.
- Each backup pings a **Healthchecks.io** check, which alerts when a ping is late.
- **Restore drill:** a milestone 3 task. Restore the latest backup into a fresh Compose stack on another machine, compare counts and sample files, and write the steps down. Repeat every six months.

## Consequences

- Owner-only: create the storage account and container, issue the SAS token, and store the restic password in the password manager with the offline copy.
- The SAS token and restic password live only in the server's root-only secrets.
- The Cool tier was rejected: restic's prune would incur early-deletion charges.
