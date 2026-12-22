import 'dart:async';
import 'dart:typed_data';

import 'package:passel/api/uploads.dart';
import 'package:passel/files/phone_files.dart';

/// A file on the phone, as another app describes it.
LocalFile localFile(
  String name, {
  int? size = 1000,
  String? mediaType = 'application/pdf',
}) => LocalFile(
  uri: 'content://com.example.files/$name',
  name: name,
  size: size,
  mediaType: mediaType,
);

/// Bytes to upload, in the parts they are read in, with what was done to them.
final class FakeSource implements UploadSource {
  FakeSource(this.parts, {this.length, this.file});

  /// One of a known length.
  FakeSource.of(List<int> bytes) : this([bytes], length: bytes.length);

  final Iterable<List<int>> parts;

  /// What the reader says its length is.
  final int? length;

  final LocalFile? file;

  /// When set, reading past the last part waits for it.
  Completer<void>? stuck;

  /// When set, opening waits for it.
  Completer<void>? opening;

  int opened = 0;
  int closed = 0;
  int read = 0;

  @override
  Future<FileReader> open() async {
    opened++;
    await opening?.future;
    return _FakeReader(this);
  }
}

final class _FakeReader implements FileReader {
  _FakeReader(this._source) : _parts = _source.parts.iterator;

  final FakeSource _source;
  final Iterator<List<int>> _parts;

  @override
  int? get length => _source.length;

  @override
  Future<Uint8List?> read() async {
    if (_parts.moveNext()) {
      _source.read += _parts.current.length;
      return Uint8List.fromList(_parts.current);
    }
    await _source.stuck?.future;
    return null;
  }

  @override
  Future<void> close() async => _source.closed++;
}

/// Android's files, driven by the test: what the user picks, where they save, and which copies exist.
final class FakePhoneFiles implements PhoneFiles {
  /// What picking answers, in order: a [LocalFile], null for a cancel, or a [PhoneFileException].
  final List<Object?> picks = [];

  /// What each save answers, in order: null for a cancel, or a [PhoneFileException]. Once empty, each
  /// gets a new [FakeWriter].
  final List<Object?> saveAnswers = [];

  /// When set, choosing where to save waits for it.
  Completer<void>? choosing;

  /// The names suggested for each save, in order.
  final List<String> saveNames = [];

  /// The files being written, in order, saved and copied alike.
  final List<FakeWriter> writers = [];

  /// When set, the next writers fail with it.
  PhoneFileProblem? writeProblem;

  /// The copies there are to open, by item id.
  final Map<String, FakeWriter> copies = {};

  /// Every attempt to open a copy: the item, the copy's name and its type.
  final List<(String, String, String)> views = [];

  /// Whether some app opens files.
  bool hasViewer = true;

  /// The items whose copy was deleted on its own, in order.
  final List<String> forgottenCopies = [];
  int forgotten = 0;
  final List<bool> screenOn = [];
  int movedToBack = 0;

  @override
  Future<LocalFile?> pick() async {
    final answer = picks.removeAt(0);
    if (answer is PhoneFileException) throw answer;
    return answer as LocalFile?;
  }

  @override
  UploadSource source(LocalFile file) => FakeSource(const [], file: file);

  @override
  Future<FileWriter?> save(String name) async {
    saveNames.add(name);
    await choosing?.future;
    if (saveAnswers.isNotEmpty) {
      final answer = saveAnswers.removeAt(0);
      if (answer is PhoneFileException) throw answer;
      return null;
    }
    return _writer();
  }

  FakeWriter _writer() {
    final writer = FakeWriter(problem: writeProblem);
    writers.add(writer);
    return writer;
  }

  @override
  Future<FileWriter> copyToOpen(String id, String name) async {
    copies.clear();
    return copies[id] = _writer();
  }

  @override
  Future<ViewResult> view(String id, String name, String mediaType) async {
    views.add((id, name, mediaType));
    if (name.endsWith('.apk')) return ViewResult.androidApp;
    if (copies[id]?.isFinished != true) return ViewResult.missing;
    return hasViewer ? ViewResult.opened : ViewResult.noApp;
  }

  @override
  Future<void> forgetCopy(String id) async {
    forgottenCopies.add(id);
    copies.remove(id);
  }

  @override
  Future<void> forgetOpened() async {
    forgotten++;
    copies.clear();
  }

  @override
  Future<void> keepScreenOn(bool on) async => screenOn.add(on);

  @override
  Future<void> moveToBack() async => movedToBack++;
}

/// A file being written, in memory.
final class FakeWriter implements FileWriter {
  FakeWriter({this.problem});

  PhoneFileProblem? problem;

  final List<int> bytes = [];

  /// How many bytes each write had.
  final List<int> writes = [];
  bool isFinished = false;
  bool isDiscarded = false;

  /// When set, finishing waits for it.
  Completer<void>? finishing;

  @override
  Future<void> write(Uint8List bytes) async {
    if (problem case final problem?) throw PhoneFileException(problem);
    writes.add(bytes.length);
    this.bytes.addAll(bytes);
  }

  @override
  Future<void> finish() async {
    await finishing?.future;
    if (problem case final problem?) throw PhoneFileException(problem);
    isFinished = true;
  }

  @override
  Future<void> discard() async => isDiscarded = true;
}
