import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/api_exception.dart';
import '../api/items.dart';
import '../api/passel_api.dart';
import '../providers.dart';
import 'file_names.dart';
import 'phone_files.dart';

/// What a received file is fetched for.
enum DownloadPurpose { save, open }

/// Where fetching a received file stands. A file that isn't being fetched, and didn't fail, has
/// none.
sealed class DownloadStatus {
  const DownloadStatus(this.purpose);

  final DownloadPurpose purpose;
}

/// Its bytes are arriving.
final class Downloading extends DownloadStatus {
  const Downloading(super.purpose, this.received, this.total);

  final int received;
  final int total;

  /// How far it is, from 0 to 1.
  double get progress => total > 0 ? (received / total).clamp(0.0, 1.0) : 0;
}

/// It wasn't saved or opened, and nothing of it was kept.
final class DownloadFailed extends DownloadStatus {
  const DownloadFailed(super.purpose, this.message);

  final String message;
}

/// Saves received files where the user chooses, and opens them in other apps.
///
/// A file is written as it arrives, never held in memory whole, and one that doesn't arrive whole
/// is deleted. Opening keeps a copy in the app's cache, which another app may only read, until
/// another file is opened, its item is deleted, the session ends or the app starts again.
///
/// A file whose item is deleted, from here or another device, stops arriving and is given up: the API
/// would let it go on to its end. One saved whole by then is the user's own, and stays.
///
/// A download goes on when the user leaves the app or the screen locks, for as long as Android lets
/// the app (`BackgroundTransfers`). One that Android stops says so ([mayBeCutOff]); trying again
/// starts from the beginning.
final class FileDownloads extends Notifier<Map<String, DownloadStatus>> {
  /// How much is gathered before it is written: the network brings it in much smaller parts.
  static const _part = 256 * 1024;

  late PasselApi _api;
  late PhoneFiles _phone;

  int _epoch = 0;
  bool _isShown = true;
  bool _mayBeCutOff = false;

  // The items the user has asked for that aren't done, each with a token for the asking, and the
  // downloads among them that can be stopped
  final Map<String, Object> _asked = {};
  final Map<String, _Download> _running = {};

  // The items there is a finished copy of to open, but for one that starting another has deleted
  final Set<String> _copied = {};

  @override
  Map<String, DownloadStatus> build() {
    ref.watch(sessionProvider);
    _api = ref.read(passelApiProvider);
    _phone = ref.read(phoneFilesProvider);
    ref.onDispose(_endSession);

    ref.listen(feedProvider.select((feed) => feed.deletedIds), (_, deleted) {
      // All of them, not only the new ones: while nothing listens to this provider it is paused, and
      // then hears the last change alone
      for (final id in deleted) {
        _running[id]?.cancel();
        if (_copied.remove(id)) unawaited(_phone.forgetCopy(id));
      }
    });

    return const {};
  }

  /// Whether the item [id] is gone. Only while its session lasts.
  bool _isDeleted(String id) => ref.read(feedProvider).deletedIds.contains(id);

  void _endSession() {
    _epoch++;
    for (final download in _running.values) {
      download.cancel();
    }
    _running.clear();
    _asked.clear();
    _copied.clear();
    // Nothing one account received stays for the next
    unawaited(_phone.forgetOpened());
  }

  /// Whether the app is on the screen, with the screen on: nothing is opened while it isn't.
  void appShown(bool isShown) => _isShown = isShown;

  /// Whether Android may cut the app off from the network: it isn't on the screen, and nothing keeps
  /// it running. A download that breaks then, or later but before it moves again, broke for that,
  /// and says so.
  void mayBeCutOff(bool may) {
    _mayBeCutOff = may;
    if (!may) return;
    for (final download in _running.values) {
      download.mayBeCutOff = true;
    }
  }

  /// Android is about to cut the app off: gives up what is arriving, which stays as failed.
  void cutOff() {
    for (final download in _running.values) {
      download
        ..isCutOff = true
        ..cancel();
    }
  }

  /// Saves [item] where the user chooses, and answers whether it was saved.
  Future<bool> save(FileItem item) =>
      _once(item, DownloadPurpose.save, (current) async {
        final writer = await _phone.save(savedFileName(item.name));
        if (writer == null) return false;
        return _fetch(item, DownloadPurpose.save, writer, current);
      });

  /// Opens [item] in another app, fetching it first unless its copy is still here.
  Future<void> open(FileItem item) => _once(item, DownloadPurpose.open, (
    current,
  ) async {
    final name = openedFileName(item.name);
    var viewed = await _phone.view(item.id, name, item.mediaType);

    if (viewed == ViewResult.missing && current()) {
      _copied.clear();
      final writer = await _phone.copyToOpen(item.id, name);
      final whole = await _fetch(item, DownloadPurpose.open, writer, current);
      // Android doesn't let an app in the background open another: the next tap finds the copy here
      if (!whole || !current() || !_isShown) return false;
      viewed = await _phone.view(item.id, name, item.mediaType);
    }

    final why = switch (viewed) {
      ViewResult.noApp =>
        'No app on this phone opens this kind of file. You can still save it.',
      ViewResult.androidApp =>
        "Passel can't install apps. Save it, and open it from the Files app.",
      ViewResult.opened || ViewResult.missing => null,
    };
    if (why != null && current()) {
      _show(item.id, DownloadFailed(DownloadPurpose.open, why));
    }
    return viewed == ViewResult.opened;
  });

  /// Stops fetching the file of the item [id].
  void cancel(String id) {
    final download = _running.remove(id);
    if (download == null) return;
    download.cancel();
    _asked.remove(id);
    _show(id, null);
  }

  /// Runs [work] unless something is being done with [item] already.
  Future<bool> _once(
    FileItem item,
    DownloadPurpose purpose,
    Future<bool> Function(bool Function() current) work,
  ) async {
    if (_asked.containsKey(item.id)) return false;
    final token = _asked[item.id] = Object();
    final epoch = _epoch;
    bool current() => epoch == _epoch;
    _show(item.id, null);

    var done = false;
    try {
      return done = await work(current);
    } on PhoneFileException catch (e) {
      if (current() && !_isDeleted(item.id)) {
        _show(item.id, DownloadFailed(purpose, _phoneMessage(e, purpose)));
      }
      return false;
    } finally {
      // Cancelled, it may have been asked for again since
      if (identical(_asked[item.id], token)) {
        _asked.remove(item.id);
        if (!done && current() && _isDeleted(item.id)) {
          _running.remove(item.id);
          _show(
            item.id,
            DownloadFailed(
              purpose,
              '${_failed(purpose)}: "${shortFileName(item.name)}" was deleted.',
            ),
          );
        }
      }
    }
  }

  /// Fetches [item] into [writer], which it finishes or discards, and answers whether it is whole.
  Future<bool> _fetch(
    FileItem item,
    DownloadPurpose purpose,
    FileWriter writer,
    bool Function() current,
  ) async {
    // Choosing where to save it may have taken a while
    if (!current() || _isDeleted(item.id)) {
      await writer.discard();
      return false;
    }

    final download = _Download()..mayBeCutOff = _mayBeCutOff;
    _running[item.id] = download;
    _show(item.id, Downloading(purpose, 0, item.size));

    var whole = false;
    String? failure;

    // Whether it is still wanted: neither cancelled, nor from an earlier session, nor deleted, which
    // comes too late for one saved whole
    bool wanted() =>
        current() &&
        identical(_running[item.id], download) &&
        (whole && purpose == DownloadPurpose.save || !_isDeleted(item.id));

    try {
      final bytes = await _api.download(item.id);
      if (!wanted() || download.isCutOff) {
        // The request is only given up by cancelling a stream something listens to
        unawaited(bytes.listen((_) {}).cancel());
        if (download.isCutOff) throw const ApiException.network('Cut off');
        return false;
      }
      final chunks = download.chunks = StreamIterator(bytes);

      final gathered = BytesBuilder(copy: false);
      var received = 0;

      Future<void> write() async {
        received += gathered.length;
        await writer.write(gathered.takeBytes());
        if (wanted()) {
          if (!_mayBeCutOff) download.mayBeCutOff = false;
          _show(item.id, Downloading(purpose, received, item.size));
        }
      }

      while (await chunks.moveNext()) {
        if (!wanted()) return false;
        gathered.add(chunks.current);
        if (gathered.length >= _part) await write();
      }
      if (!wanted()) return false;
      if (gathered.isNotEmpty) await write();
      if (!wanted()) return false;

      if (received != item.size) {
        throw const ApiException.network('The download ended early');
      }

      await writer.finish();
      whole = true;
      if (purpose == DownloadPurpose.open) {
        // The end of a session deletes the copies, and a deletion its item's: either may have come
        // too early for this one
        if (!current()) {
          await _phone.forgetOpened();
        } else if (_isDeleted(item.id)) {
          await _phone.forgetCopy(item.id);
        } else {
          _copied.add(item.id);
        }
      }
      return wanted();
    } on ApiException catch (e) {
      failure = _apiMessage(
        e,
        purpose,
        isAndroid: download.mayBeCutOff || download.isCutOff,
      );
      return false;
    } on PhoneFileException catch (e) {
      failure = _phoneMessage(e, purpose);
      return false;
    } finally {
      download.cancel();
      if (!whole) await writer.discard();
      if (wanted()) {
        _running.remove(item.id);
        _show(
          item.id,
          failure == null ? null : DownloadFailed(purpose, failure),
        );
      }
    }
  }

  void _show(String id, DownloadStatus? status) {
    if (status == null && !state.containsKey(id)) return;
    state = {
      for (final MapEntry(:key, :value) in state.entries)
        if (key != id) key: value,
      id: ?status,
    };
  }

  static String _failed(DownloadPurpose purpose) => switch (purpose) {
    DownloadPurpose.save => 'Not saved',
    DownloadPurpose.open => 'Not opened',
  };

  static String _apiMessage(
    ApiException e,
    DownloadPurpose purpose, {
    required bool isAndroid,
  }) {
    final why = switch (e) {
      ApiException(status: null) when isAndroid =>
        "Android stopped the download while Passel wasn't on the screen. Try "
            'again, and keep Passel open.',
      ApiException(status: null) =>
        'the connection to Passel broke. Try again.',
      // Deleted while no event could say so, or lost by the server, which leaves an item to delete
      ApiException(status: 404) => 'Passel no longer has this file.',
      _ => e.message,
    };
    return '${_failed(purpose)}: $why';
  }

  static String _phoneMessage(PhoneFileException e, DownloadPurpose purpose) =>
      switch ((e.problem, purpose)) {
        (PhoneFileProblem.noSpace, DownloadPurpose.open) =>
          'Not opened: this phone is short of space.',
        (PhoneFileProblem.noSpace, _) => 'Not saved: there is no space for it.',
        (PhoneFileProblem.busy, _) =>
          '${_failed(purpose)}: another file is being saved.',
        (PhoneFileProblem.noApp, _) =>
          '${_failed(purpose)}: this phone has no app to choose a place with.',
        (_, DownloadPurpose.save) =>
          'Not saved: Android could not write it there. Try another place.',
        _ => 'Not opened: Android could not keep a copy to open.',
      };
}

final class _Download {
  StreamIterator<List<int>>? chunks;

  /// Android may have cut the app off, and it hasn't moved since.
  bool mayBeCutOff = false;

  /// It was given up because Android is about to.
  bool isCutOff = false;

  void cancel() {
    unawaited(chunks?.cancel());
    chunks = null;
  }
}
