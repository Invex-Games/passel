# 0019: Files

- **Date:** 22 December 2026
- **Status:** Accepted
- **Settles:** How files are sent, stored, limited and deleted, for the Files row and the storage part of the Limits row of the [API contract](../api/README.md#later)

## Context

Files are the third thing Passel sends, and the last large feature. The limits were already decided: 100 MB a file and 1 GB a user (0017). Open were how long files stay, what happens when a user's 1 GB is full, how an upload works, and where the bytes go. The server's `compose.yaml` has mounted a `files` volume from the first deploy, and the nightly backup has covered it (0009). The files share the server's disk with the database.

## Decision

Decided by the owner on 17 and 22 December 2026:

- **Files stay until the user deletes them,** like links and notes. Nothing expires.
- **A full quota refuses the new file.** When a user's 1 GB is full, the API refuses a new file, with a problem that clients can tell apart from the one for a file over 100 MB. Nothing old is deleted to make room.
- **An upload is one request.** One that fails starts again from the beginning. Resuming may come later.
- **Files are kept on the server's disk,** in the existing `files` volume at `/var/lib/passel/files`, which the nightly backup already covers.
- **An export has the files' real names.** In the zip of all of a user's files, each has the name it was sent with. The first version named them by their items' ids, without an extension, so nobody could tell them apart or open one with a double-click.

## Consequences

The choices below were made while building it. They aren't the owner's decisions, and can change without a new record.

- **Upload, then send.** `POST /api/uploads` takes the bytes, and a send of kind `file` names the upload and gives the file's name ([API contract](../api/README.md#files)). The name travels in the send's JSON, never in a URL or a header, so nothing on the way logs it.
- **Sizes are binary:** 100 MB is 104,857,600 bytes, and 1 GB is 1,073,741,824.
- **The limits hold on the bytes that arrive,** whatever length the client declares. Uploads of one user that run at once share what is left of the quota, and the database decides about each finished one, so two can't both take the last of it.
- **An upload that is never sent is deleted after an hour.** Until then it counts towards the quota, although the user can't see it. That happens when the app is closed between the two requests, or the upload's response is lost, so the hour is short. A client can't delete an upload itself.
- **A sweep every 15 minutes** deletes those uploads, and any bytes on the disk that no record refers to once they are an hour old. A crash, or a rollback to a release from before files, can leave such bytes.
- **The disk keeps a margin.** An upload that would leave less than 5 GB free, counting what the other uploads have still to write, is refused with a problem of its own, **507**, and a Warning in the log. The owner can set another margin ([Deploying](../deploying.md#files)). It is a 5xx on purpose: three in ten minutes alert the owner ([Monitoring](../monitoring.md#files)), and nothing the user does helps.
- **At most 60 uploads a minute per user,** counted apart from the 60 sends. An upload that sends nothing for two minutes is given up.
- **The type is told from the file's first bytes.** What the client says the type is isn't used. HTML and SVG come out as `text/plain`, and Office documents as `application/zip`.
- **A download is always an attachment,** with `Content-Security-Policy: sandbox` and `X-Content-Type-Options: nosniff`, and needs the access token. There are no public or signed links. The server's Caddy must leave that policy alone, so its site block changed ([Deploying](../deploying.md#files)).
- **All files at once, as a zip.** `GET /api/me/export/files` is the second half of the export that [0010](0010-privacy-and-deletion.md) promises ([API contract](../api/README.md#exporting-the-files)). It is made as it is sent, never in memory whole or on the disk a second time. The files are stored in it uncompressed: most are compressed already, and so its length is known from the start. The API writes the zip itself, because .NET's own writer can only put a stored file's size after its bytes, and some readers refuse that. For the same reason each file is read twice, once for its checksum.
- **An export is whole, or it breaks off.** A file deleted before the zip has reached it breaks the export, and the user starts it again. Its length is already promised by then, so it can't be left out. Holding every file open from the start would avoid that, but someone with very many small files could then use up what the API may have open.
- **A name in the zip is changed only where it has to be,** so that the zip extracts on Windows, macOS, Linux and Android alike ([API contract](../api/README.md#exporting-the-files)). One bad name is enough to spoil a whole export. When this was tried, Explorer extracted nothing at all once one file's path was over 259 characters, and `Expand-Archive` stopped at two names that differ only in case. So names are cut to 150 characters, which leaves the rest for the folder, and two names that any of those systems takes for the same get a number. Android goes furthest there, and the comparison goes a little further than Android: a number too many does no harm, and one too few loses a file.
- **The entries say they come from Unix.** Ubuntu's `unzip` reads the names of entries from Windows in an old code page, even when they are marked as UTF-8.
- **An item's id is in its entry's comment.** That ties a file to its item in the JSON export with no more files in the zip, nor a change to the JSON.
- **Bytes that are lost don't stop an export.** Otherwise one lost file would keep its owner from ever exporting the rest. The zip lists such files in `missing.txt`, by id and name, and the API logs an Error for each, as for a download of one. A user's own file of that name always gets a number, so `missing.txt` is always that list.
- **One export at a time per user,** and no limit per minute, since an export can take far longer than that. One whose client takes no bytes, or hardly any, for two minutes is given up, so it doesn't hold the user's place.
- **The record and the bytes** can't be written in one transaction. The bytes are written first and deleted last, so a failure in between leaves bytes that the sweep deletes, never an item without its bytes.
- **On Azure later,** the bytes can move to Blob Storage behind the same endpoints. Only the API's own code for storing them knows about the disk.
