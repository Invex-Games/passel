# 0020: The item limit

- **Date:** 23 December 2026
- **Status:** Accepted
- **Settles:** How many items one user may keep, for the Limits row of the [API contract](../api/README.md#later)

## Context

A user's files are limited to 1 GB, and sends to 60 a minute (0017). Nothing limited how many notes and links a user keeps. A note can be 65,536 characters, so one account that sends the longest notes all day could add more than 5 GB a day to the server's database, and fill the disk that the database and the files share. This was to be settled before more people are invited.

## Decision

Decided by the owner on 23 December 2026:

- **One user keeps at most 10,000 items.** Links, notes and files count together.
- **At the limit a new item is refused** until the user deletes something. Passel never deletes anything itself to make room, as it doesn't when a user's 1 GB is full (0019).

## Consequences

The choices below were made while building it. They aren't the owner's decisions, and can change without a new record.

- **What counts is what the user has now.** Deleting one item makes room for one at once. An upload that waits to be sent isn't an item yet, so it doesn't count.
- **A refusal of its own.** The API answers **409** with the type `too-many-items` ([API contract](../api/README.md#the-item-limit)). Its words are written for people, because the clients that are installed already show them as they are, after "Couldn't send: " or "Not sent: ". So only the web app and the extension needed a change, for a refused upload, which they took for a lost connection.
- **An upload is refused before its bytes are read** when the user is at the limit, so nobody uploads 100 MB for nothing. The send still decides. One that is refused leaves its upload waiting for the hour that every upload has (0019).
- **Sends of one user queue.** Each locks the user's row, counts, and stores its item in one transaction, so sends at once can't pass the limit together, on one instance of the API or several. Recording an upload and deleting the account lock the same row first too, so none of them can deadlock with another. Other users' sends don't wait.
- **Counting is cheap.** An index has all it needs, and it counts no further than the limit. When this was measured, on a developer's computer, a send took about 2.4 ms for an empty account and about 3 ms at 9,999 items. Before the limit it took about 1.8 ms.
- **A file's upload is looked up before the limit is applied.** A client that repeats a send whose answer was lost is told that the upload was sent, and takes the file as arrived. If the limit came first, the file that took the last place would look refused.
- **Someone who has more already keeps everything,** and is only refused new items until they have fewer than the limit. The number is a setting of the API, `Items:MaxPerUser`, so lowering it deletes nothing.
- **It bounds one account, not all of them.** The longest notes take up to 192 KB each, so 10,000 of them come to almost 2 GB. If many accounts did that, the disk would still fill, and its alert (0011) is what tells the owner.
- **No client shows the count,** or warns before the limit. At 10,000 items few people will meet it.
