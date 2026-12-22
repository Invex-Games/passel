import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_exception.dart';
import '../api/items.dart';
import '../api/outgoing.dart';
import '../api/retry_after.dart';
import '../api/uploads.dart';
import '../feed/feed_state.dart';
import '../providers.dart';
import 'phone_files.dart';

/// Where a file on its way stands.
sealed class SendStatus {
  const SendStatus();
}

/// Its turn hasn't come: files go one after another.
final class SendWaiting extends SendStatus {
  const SendWaiting();
}

/// Its bytes are going up.
final class SendUploading extends SendStatus {
  const SendUploading(this.sent, this.total);

  final int sent;

  /// Its size, or null when nothing says what it is.
  final int? total;

  /// How far it is, from 0 to 1, or null when that can't be told.
  double? get progress => switch (total) {
    final total? when total > 0 => (sent / total).clamp(0.0, 1.0),
    _ => null,
  };
}

/// Its bytes are there, and the item is being sent. It can't be cancelled any more.
final class SendFinishing extends SendStatus {
  const SendFinishing();
}

/// What trying a failed file again does.
enum SendRetry {
  /// Nothing helps.
  none,

  /// Uploads it again, from the beginning.
  startAgain,

  /// Sends the upload the API already has. It never makes a second copy.
  sendAgain,
}

/// It wasn't sent, or may not have been.
final class SendFailed extends SendStatus {
  const SendFailed(this.message, this.retry);

  final String message;
  final SendRetry retry;
}

/// One file on its way.
final class FileSend {
  const FileSend({
    required this.id,
    required this.file,
    required this.status,
    this.isForTheUserToCheck = false,
  });

  /// Tells it apart from any other, the same file sent again included.
  final int id;
  final LocalFile file;
  final SendStatus status;

  /// It may be in the feed already, and trying again would send a second copy if it is: it is left
  /// out when every failed file is tried again.
  final bool isForTheUserToCheck;

  /// Whether [FileSends.retryAll] tries it again.
  bool get goesWithAll => switch (status) {
    SendFailed(:final retry) => retry != SendRetry.none && !isForTheUserToCheck,
    _ => false,
  };
}

/// The files on their way, in the order they go, and how many have arrived since there last were
/// none.
final class FileSendsState {
  const FileSendsState({this.files = const [], this.sent = 0});

  final List<FileSend> files;
  final int sent;

  /// Whether any is still going, or waiting to.
  bool get isBusy => files.any((f) => f.status is! SendFailed);
}

/// Sends files, one after another: uploads each one's bytes, then sends the item that names the
/// upload (docs/api/README.md, "Files").
///
/// - **A failed file stays,** with why, for the user to try again or to remove. Nothing is sent again
///   on its own, with the one exception below.
/// - **An upload that fails** starts again from the beginning: the API keeps nothing of it.
/// - **A send that fails** after its upload is sent again alone, while the API still has the
///   upload, an hour. One that had no answer, or a server fault, may have arrived. Sending it again
///   is safe, since the API sends an upload once: it then refuses with a 400 for `uploadId`, which
///   within the hour can only mean the first one arrived. After the hour the upload may as well
///   have expired, so the file isn't uploaded again unless the user has looked in the feed and says
///   so.
/// - **When a file like it turns up in the feed** after a send with no answer, that send is repeated
///   once on its own. The file there may be another device's, so only the API's answer can say.
/// - **A failure that isn't the file's own**, such as a lost connection, a rate limit or a server
///   short of space, fails the files waiting behind it too, untried: they would only meet the same.
/// - **They belong to one session.** Signing out gives up what is on its way and forgets the rest.
///
/// They go on when the user leaves the app or the screen locks, for as long as Android lets the app
/// (`BackgroundTransfers`). An upload that Android stops says so ([mayBeCutOff]).
final class FileSends extends Notifier<FileSendsState> {
  /// How long after its upload finished a send's 400 for `uploadId` still means the file arrived.
  /// The API keeps an upload for an hour; the rest is for the time its answer took, and the clocks.
  static const uploadLife = Duration(minutes: 55);

  late PhoneFiles _phone;
  late Duration Function() _elapsed;
  late DateTime Function() _now;

  int _epoch = 0;
  int _ids = 0;
  bool _running = false;
  bool _mayBeCutOff = false;
  final List<_Job> _jobs = [];
  int _sent = 0;

  @override
  FileSendsState build() {
    ref.watch(sessionProvider);
    _phone = ref.read(phoneFilesProvider);
    _elapsed = ref.read(monotonicClockProvider);
    _now = ref.read(wallClockProvider);
    ref.onDispose(_giveUp);

    // A send that had no answer may turn up in the feed
    ref.listen(feedProvider.select((feed) => feed.items), (_, items) {
      final toAsk = _jobs
          .where(
            (job) => job.status is SendFailed && _isWorthAsking(job, items),
          )
          .toList();
      if (toAsk.isEmpty) return;
      for (final job in toAsk) {
        job.status = const SendWaiting();
      }
      _publish();
      unawaited(_run());
    });

    return const FileSendsState();
  }

  void _giveUp() {
    _epoch++;
    _running = false;
    for (final job in _jobs) {
      job.abort();
    }
    _jobs.clear();
    _sent = 0;
  }

  /// Sends [files], after any already on their way.
  void add(List<LocalFile> files) {
    if (!state.isBusy) _sent = 0;
    _jobs.addAll([for (final file in files) _Job(++_ids, file)]);
    _publish();
    unawaited(_run());
  }

  /// Gives up a file that waits or is being uploaded, or forgets one that failed.
  void remove(int id) {
    final job = _jobs.where((job) => job.id == id).firstOrNull;
    if (job == null || job.status is SendFinishing) return;

    _jobs.remove(job);
    job.abort();
    _publish();
  }

  /// Gives up every file still waiting for its turn.
  void removeWaiting() {
    _jobs.removeWhere((job) => job.status is SendWaiting);
    _publish();
  }

  /// Tries a failed file again.
  void retry(int id) => _retry(_jobs.where((job) => job.id == id));

  /// Tries every failed file again that trying again may help, but for those that would be uploaded
  /// again though they may have arrived: the user decides about each of them.
  void retryAll() => _retry(_jobs.where((job) => !job.mayHaveArrived));

  void _retry(Iterable<_Job> jobs) {
    if (!state.isBusy) _sent = 0;

    final again = [
      for (final job in jobs)
        if (job.status case SendFailed(:final retry)
            when retry != SendRetry.none)
          job,
    ];
    for (final job in again) {
      // Behind the files already waiting
      _jobs
        ..remove(job)
        ..add(job);
      job.status = const SendWaiting();
      // Uploading it again is the user's decision, so what an earlier send may have done is behind it
      if (job.upload == null) job.inDoubt = false;
    }
    _publish();
    unawaited(_run());
  }

  /// Whether Android may cut the app off from the network: it isn't on the screen, and nothing keeps
  /// it running. An upload that breaks then, or later but before it moves again, broke for that, and
  /// says so.
  void mayBeCutOff(bool may) {
    _mayBeCutOff = may;
    if (!may) return;
    for (final job in _jobs) {
      if (job.status is SendUploading) job.mayBeCutOff = true;
    }
  }

  /// Android is about to cut the app off: gives up the upload, and the files that wait, which stay
  /// as failed.
  void cutOff() {
    for (final job in _jobs) {
      if (job.status is SendUploading) {
        job.mayBeCutOff = true;
        job.abort();
      } else if (job.status is SendWaiting) {
        job.status = SendFailed(
          job.inDoubt
              ? _mayHaveArrived()
              : 'Not sent: Android stopped Passel before its turn came. Try '
                    'again, and keep Passel open.',
          job.retryNow,
        );
      }
    }
    _publish();
  }

  void _publish() => state = FileSendsState(
    files: [
      for (final job in _jobs)
        FileSend(
          id: job.id,
          file: job.file,
          status: job.status,
          isForTheUserToCheck: job.mayHaveArrived,
        ),
    ],
    sent: _sent,
  );

  void _show(_Job job, SendStatus status) {
    job.status = status;
    _publish();
  }

  void _finish(_Job job) {
    if (!_jobs.remove(job)) return;
    _sent++;
    _publish();
  }

  Future<void> _run() async {
    if (_running) return;
    _running = true;
    final epoch = _epoch;

    while (true) {
      final next = _jobs.where((job) => job.status is SendWaiting).firstOrNull;
      if (next == null) break;

      final others = await _send(next, () => epoch == _epoch);
      if (epoch != _epoch) return;

      if (others != null) {
        for (final job in _jobs) {
          if (job.status is SendWaiting) {
            job.status = SendFailed(
              job.inDoubt ? _mayHaveArrived() : others,
              job.retryNow,
            );
          }
        }
        _publish();
      }
    }

    _running = false;
  }

  /// Sends one file. Answers null once that is over, or, when it failed for a reason the files
  /// behind it share, with what to say of them.
  Future<String?> _send(_Job job, bool Function() isCurrent) async {
    final startedWithUpload = job.upload != null;

    // Whether the job is still wanted: neither removed nor from an earlier session
    bool wanted() => isCurrent() && _jobs.contains(job);

    while (true) {
      try {
        final upload = job.upload ?? await _upload(job, wanted);
        if (upload == null || !wanted()) return null;

        _show(job, const SendFinishing());
        job.beforeSending(ref.read(feedProvider));

        await ref
            .read(feedProvider.notifier)
            .send(OutgoingFile(uploadId: upload.id, name: job.file.name));
        if (wanted()) _finish(job);
        return null;
      } on ApiException catch (e) {
        if (!wanted()) return null;
        if (job.upload == null) return _uploadFailed(job, e);

        if (e.isUploadGone) {
          if (job.inDoubt && _age(job) < uploadLife) {
            _finish(job);
            return null;
          }

          job.upload = null;
          if (job.inDoubt) {
            _show(
              job,
              const SendFailed(
                "Passel can't tell whether this file arrived. Look for it in "
                "the feed, and start again only if it isn't there.",
                SendRetry.startAgain,
              ),
            );
            return null;
          }

          // Expired, and certainly never sent. The user has asked for it again already
          if (startedWithUpload && !job.restarted) {
            job.restarted = true;
            continue;
          }
          _show(
            job,
            const SendFailed(
              'Not sent: Passel no longer has the upload. Start again.',
              SendRetry.startAgain,
            ),
          );
          return null;
        }

        return _sendFailed(job, e);
      } on Object {
        // Nothing should get here, but one file must never hold up the others. A send of it may have
        // gone out
        if (!wanted()) return null;
        if (job.upload != null) job.inDoubt = true;
        _show(
          job,
          SendFailed(
            job.inDoubt
                ? _mayHaveArrived()
                : 'Not sent: something went wrong. Start again.',
            job.retryNow,
          ),
        );
        return null;
      }
    }
  }

  /// What is said of a file whose send may have arrived, while sending it again is safe.
  static String _mayHaveArrived([Duration? wait]) =>
      'This file may have arrived already. Try again'
      "${wait == null ? '' : ' in ${describeWait(wait)}'}: it won't be sent twice.";

  /// Whether to repeat a send of [job] that had no answer, because of a file like it in [items] that
  /// wasn't there before. Each such file is a reason only once.
  bool _isWorthAsking(_Job job, List<Item> items) =>
      job.inDoubt &&
      job.upload != null &&
      _age(job) < uploadLife &&
      job.findsNewLookalike(items);

  /// How long ago the API finished receiving the job's upload, by whichever clock says it is
  /// longer: one stops while the phone sleeps, and the other can be changed.
  Duration _age(_Job job) {
    final elapsed = _elapsed() - job.uploadedAt;
    final byDate = _now().difference(job.uploadedOn);
    return byDate > elapsed ? byDate : elapsed;
  }

  /// Uploads the job's file and keeps the upload, or answers null when it couldn't, having shown
  /// why. Throws the API's refusals.
  Future<Upload?> _upload(_Job job, bool Function() wanted) async {
    final abort = job.abortable();
    job.mayBeCutOff = _mayBeCutOff;
    _show(job, SendUploading(0, job.file.size));

    try {
      final upload = await ref
          .read(passelApiProvider)
          .upload(
            _phone.source(job.file),
            onProgress: (sent) {
              if (!wanted() || job.status is! SendUploading) return;
              if (!_mayBeCutOff) job.mayBeCutOff = false;
              _show(job, SendUploading(sent, job.file.size));
            },
            abort: abort,
          );
      job
        ..upload = upload
        ..uploadedSize = upload.size
        ..uploadedAt = _elapsed()
        ..uploadedOn = _now();
      return upload;
    } on FileTooLargeException {
      if (wanted()) _show(job, const SendFailed(_tooLarge, SendRetry.none));
    } on FileChangedException {
      if (wanted()) {
        _show(
          job,
          const SendFailed(
            'Not sent: the file changed while it was being sent. Start again.',
            SendRetry.startAgain,
          ),
        );
      }
    } on PhoneFileException {
      if (wanted()) {
        _show(
          job,
          const SendFailed(
            "Not sent: Passel can't read this file any more. Pick it or share "
            'it again.',
            SendRetry.startAgain,
          ),
        );
      }
    }
    return null;
  }

  static const _tooLarge =
      'Not sent: this file is over 100 MB, the most Passel takes.';

  String? _uploadFailed(_Job job, ApiException e) {
    final brokeOff = job.brokeOff;
    job.brokeOff = e.status == null && !e.unsent;

    // Only this file's own
    if (e.status == 413) {
      _show(job, const SendFailed(_tooLarge, SendRetry.none));
      return null;
    }
    if (e.isStorageFull) {
      _show(
        job,
        SendFailed(
          brokeOff
              ? 'Not sent: your 1 GB of files is full. The upload that broke '
                    'off may still count: wait two minutes, or delete files to '
                    'make room, and start again.'
              : 'Not sent: your 1 GB of files is full. Delete files to make '
                    'room, then start again.',
          SendRetry.startAgain,
        ),
      );
      return null;
    }

    final (message, others) = switch (e) {
      _ when job.mayBeCutOff && e.status == null => (
        "Not sent: Android stopped the upload while Passel wasn't on the "
            'screen. Start again, and keep Passel open.',
        'Not sent: an upload before it stopped.',
      ),
      ApiException(isRateLimited: true, unsent: true) => _both(
        _networkLimited(e),
      ),
      ApiException(isRateLimited: true) => _both(
        'Not sent: that is more than 60 files in a minute. Try again in '
        '${describeWait(e.retryAfter ?? minRetryAfter)}.',
      ),
      ApiException(isServerStorageFull: true) => _both(
        "Not sent: Passel's server has no room for files right now. Try again "
        'later. Links and notes still work.',
      ),
      ApiException(status: 408) => (
        'Not sent: the upload stood still for too long. Start again.',
        'Not sent: an upload before it stopped.',
      ),
      ApiException(status: null, unsent: true) => _both(
        'Not sent: Passel could not be reached. Try again.',
      ),
      ApiException(status: null) => (
        'Not sent: the connection to Passel broke. Start again.',
        'Not sent: the connection to Passel broke.',
      ),
      _ => _both('Not sent: ${e.message}'),
    };

    _show(job, SendFailed(message, SendRetry.startAgain));
    return others;
  }

  String? _sendFailed(_Job job, ApiException e) {
    if (e.isTransient && !e.unsent) {
      job.inDoubt = true;
      // It may be in the feed by now, ahead of the answer that never came
      if (_isWorthAsking(job, ref.read(feedProvider).items)) {
        _show(job, const SendWaiting());
        return null;
      }
      _show(
        job,
        const SendFailed(
          "Passel didn't answer, so this file may have arrived. Try again: it "
          "won't be sent twice.",
          SendRetry.sendAgain,
        ),
      );
      return 'Not sent: Passel could not be reached.';
    }

    final message = switch (e) {
      ApiException(isRateLimited: true, unsent: true) => _networkLimited(e),
      ApiException(isRateLimited: true) =>
        'Not sent: that is more than 60 sends in a minute. Try again in '
            '${describeWait(e.retryAfter ?? minRetryAfter)}.',
      ApiException(status: null) =>
        'Not sent: Passel could not be reached. Try again.',
      _ => 'Not sent: ${e.message}',
    };
    // Only this try certainly didn't arrive: an earlier one still may have, unless the API would
    // have refused that one for its name too
    final isUnsettled = job.inDoubt && e.status != 400;
    _show(
      job,
      SendFailed(
        isUnsettled
            ? _mayHaveArrived(
                e.isRateLimited ? e.retryAfter ?? minRetryAfter : null,
              )
            : message,
        SendRetry.sendAgain,
      ),
    );

    // A 400 is about this one's name
    return e.status == 400 ? null : message;
  }

  static (String, String) _both(String message) => (message, message);

  // Refreshing the sign-in was refused, so nothing of the file went
  static String _networkLimited(ApiException e) =>
      'Not sent: too many requests from this network. Try again in '
      '${describeWait(e.retryAfter ?? minRetryAfter)}.';
}

/// A file on its way, and what the next step of it depends on.
final class _Job {
  _Job(this.id, this.file);

  final int id;
  final LocalFile file;
  SendStatus status = const SendWaiting();

  /// The finished upload, until the API says it is gone, its size, and when it finished by both
  /// clocks.
  Upload? upload;
  int uploadedSize = 0;
  Duration uploadedAt = Duration.zero;
  DateTime uploadedOn = DateTime.utc(0);

  /// A send of it had no answer, or a server fault: it may have arrived.
  bool inDoubt = false;

  /// Android may have cut the app off while it was being uploaded, and it hasn't moved since.
  bool mayBeCutOff = false;

  /// Its last upload's connection broke, so for two minutes the API may still count it.
  bool brokeOff = false;

  /// It was uploaded again already because its upload had expired.
  bool restarted = false;

  // The feed's items just before its first send, or null when the feed hadn't loaded
  Set<String>? _before;

  // The files like it that turned up in the feed since
  final Set<String> _lookalikes = {};
  bool _beforeKnown = false;

  Completer<void>? _abort;

  /// It may be in the feed already, so only the user can say whether to upload it again.
  bool get mayHaveArrived => inDoubt && upload == null;

  SendRetry get retryNow =>
      upload == null ? SendRetry.startAgain : SendRetry.sendAgain;

  /// A trigger for [abort], for one upload.
  Future<void> abortable() => (_abort = Completer<void>()).future;

  void abort() {
    if (_abort case final abort? when !abort.isCompleted) abort.complete();
  }

  /// Remembers what [feed] holds just before a send, but for one that repeats a send in doubt: that
  /// one's item may be there by now.
  void beforeSending(FeedState feed) {
    if (_beforeKnown && inDoubt) return;
    _beforeKnown = true;
    _before = feed.firstPageLoaded ? {for (final i in feed.items) i.id} : null;
  }

  /// Whether [items] hold a file of its name and size, above everything that was in the feed before
  /// its send, that this hasn't answered true for already.
  bool findsNewLookalike(List<Item> items) {
    final before = _before;
    if (before == null) return false;

    final found = {
      for (final item in items.takeWhile((item) => !before.contains(item.id)))
        if (item is FileItem &&
            item.name == file.name &&
            item.size == uploadedSize)
          item.id,
    };
    if (_lookalikes.containsAll(found)) return false;
    _lookalikes.addAll(found);
    return true;
  }
}
