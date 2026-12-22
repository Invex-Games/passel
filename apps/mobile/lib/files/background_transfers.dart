import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import 'file_downloads.dart';
import 'file_sends.dart';
import 'phone_files.dart';
import 'transfer_service.dart';

/// Lets the files on their way go on once the user has left the app or the screen has locked, when
/// Android would cut the app off from the network within seconds.
///
/// - **Android's foreground service** ([TransferService]) runs from the first file until none is on
///   its way, across the whole queue, and never for anything else. It moves nothing itself: the files
///   go on where they were, in this isolate.
/// - **Android may refuse it,** or end it. Then a file needs Passel to stay open, as [state] says,
///   and one that Android stops says why. It is asked again once the app is back on the screen.
/// - **What fails while the app isn't on the screen** is told by a notification, until the user is
///   back or it no longer stands as failed.
///
/// The state is whether the files on their way need Passel to stay open. The screen stays on then.
final class BackgroundTransfers extends Notifier<bool> {
  /// How often Android hears how far the files are, at most: it drops what comes much faster.
  static const pace = Duration(seconds: 1);

  late TransferService _service;
  late PhoneFiles _phone;

  bool _isShown = true;

  // Whether a file is on its way, and whether Android keeps the app running for it
  bool _isUnderWay = false;
  bool _isKept = false;

  int _asks = 0;
  Timer? _pause;
  bool _isDue = false;

  // What stands as failed, and those among it that failed while the app wasn't on the screen: a file
  // sent by its number, and one fetched by its item's id
  Map<Object, _Doing> _failed = const {};
  Map<Object, _Doing> _told = const {};

  @override
  bool build() {
    _service = ref.read(transferServiceProvider);
    _phone = ref.read(phoneFilesProvider);

    // The container's own listeners: while another page covers the feed nothing else keeps these two
    // going, and a session's end must reach them, and stop the service, then too
    final sends = ref.container.listen(fileSendsProvider, (_, _) => _changed());
    final downloads = ref.container.listen(
      fileDownloadsProvider,
      (_, _) => _changed(),
    );
    final stopped = _service.stopped.listen((_) => _stopped());

    ref.onDispose(() {
      sends.close();
      downloads.close();
      unawaited(stopped.cancel());
      _pause?.cancel();
    });

    return false;
  }

  FileSends get _sends => ref.read(fileSendsProvider.notifier);
  FileDownloads get _downloads => ref.read(fileDownloadsProvider.notifier);

  /// Whether the app is on the screen, with the screen on.
  void appShown(bool isShown) {
    _isShown = isShown;
    _tellWhetherCutOff();
    if (!isShown) return;

    // The cards say it now
    if (_told.isNotEmpty) {
      _told = const {};
      unawaited(_service.forgetFailed());
    }
    if (_isUnderWay && !_isKept) unawaited(_keep());
  }

  void _changed() {
    _tellFailures();

    final isUnderWay = _underWay().isNotEmpty;
    if (!isUnderWay) {
      if (_isUnderWay) {
        _isUnderWay = false;
        unawaited(_service.stop());
        _setKept(false);
      }
    } else if (!_isUnderWay) {
      _isUnderWay = true;
      unawaited(_keep());
    } else if (_isKept) {
      _keepPaced();
    }
  }

  /// Has Android keep the app running, or shows it how far the files are.
  Future<void> _keep() async {
    final ask = ++_asks;
    final isKept = await _service.keep(_notice());
    // Only the last answer is about the files that are on their way now
    if (ask == _asks) _setKept(isKept);
  }

  void _keepPaced() {
    if (_pause != null) {
      _isDue = true;
      return;
    }
    unawaited(_keep());
    _pause = Timer(pace, () {
      _pause = null;
      if (!_isDue) return;
      _isDue = false;
      _keepPaced();
    });
  }

  void _setKept(bool isKept) {
    _isKept = isKept;
    if (!isKept) {
      _pause?.cancel();
      _pause = null;
      _isDue = false;
    }
    _tellWhetherCutOff();

    final needsOpen = _isUnderWay && !isKept;
    if (needsOpen == state) return;
    state = needsOpen;
    unawaited(_phone.keepScreenOn(needsOpen));
  }

  void _tellWhetherCutOff() {
    final may = !_isShown && !_isKept;
    _sends.mayBeCutOff(may);
    _downloads.mayBeCutOff(may);
  }

  /// Android has ended the service, and cuts the app off within seconds unless it is on the screen.
  void _stopped() {
    if (!_isUnderWay) return;
    _setKept(false);
    if (_isShown) return;

    // Now rather than then, when the app may no longer run to tell the user
    _sends.cutOff();
    _downloads.cutOff();
  }

  void _tellFailures() {
    final failed = {
      for (final send in ref.read(fileSendsProvider).files)
        if (send.status is SendFailed) send.id: _Doing.sending,
      for (final MapEntry(:key, :value)
          in ref.read(fileDownloadsProvider).entries)
        if (value is DownloadFailed) key: _Doing.of(value.purpose),
    };
    final before = _failed;
    _failed = failed;

    final told = {
      for (final MapEntry(:key, :value) in failed.entries)
        if (_told.containsKey(key) || !_isShown && !before.containsKey(key))
          key: value,
    };
    if (told.length == _told.length && told.keys.every(_told.containsKey)) {
      return;
    }
    _told = told;
    unawaited(
      told.isEmpty
          ? _service.forgetFailed()
          : _service.tellFailed(_couldNotFinish(told.values)),
    );
  }

  /// What the app is doing with each file on its way.
  List<_Doing> _underWay() => [
    for (final send in ref.read(fileSendsProvider).files)
      if (send.status is! SendFailed) _Doing.sending,
    for (final download in ref.read(fileDownloadsProvider).values)
      if (download is Downloading) _Doing.of(download.purpose),
  ];

  TransferNotice _notice() {
    final sends = ref.read(fileSendsProvider);
    final underWay = _underWay();
    final sending = underWay.where((d) => d == _Doing.sending).length;

    final title = switch (sending) {
      0 when underWay.toSet().length > 1 => 'fetching ${underWay.length} files',
      0 => _said(underWay),
      _ when sending < underWay.length => 'sending and fetching files',
      1 when sends.sent == 0 => 'sending a file',
      _ => 'sending file ${sends.sent + 1} of ${sends.sent + sending}',
    };

    return (
      title: '${title[0].toUpperCase()}${title.substring(1)}',
      percent: _percent(),
      failed: _couldNotFinish([..._told.values, ...underWay]),
    );
  }

  /// How far the files that move now are, all in all.
  int? _percent() {
    var done = 0;
    var all = 0;

    for (final send in ref.read(fileSendsProvider).files) {
      switch (send.status) {
        case SendUploading(:final sent, :final total?):
          done += sent;
          all += total;
        case SendUploading() || SendFinishing():
          return null;
        case SendWaiting() || SendFailed():
      }
    }
    for (final download in ref.read(fileDownloadsProvider).values) {
      if (download case Downloading(:final received, :final total)) {
        done += received;
        all += total;
      }
    }

    return all == 0 ? null : (done * 100 ~/ all).clamp(0, 100);
  }

  // True of a send with no answer too, which may have arrived
  static String _couldNotFinish(Iterable<_Doing> files) =>
      "Couldn't finish ${_said(files)}";

  static String _said(Iterable<_Doing> files) {
    final all = files.toSet();
    final what = files.length == 1 ? 'a file' : '${files.length} files';
    return all.length == 1 ? '${all.single.name} $what' : what;
  }
}

/// What the app does with a file on its way.
enum _Doing {
  sending,
  saving,
  fetching;

  static _Doing of(DownloadPurpose purpose) => switch (purpose) {
    DownloadPurpose.save => saving,
    DownloadPurpose.open => fetching,
  };
}
