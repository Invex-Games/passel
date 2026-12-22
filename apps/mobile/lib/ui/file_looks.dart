import 'package:material_ui/material_ui.dart';

import '../theme/passel_tokens.g.dart';

/// What a kind of file looks like: its icon, and the word for it.
typedef FileLook = ({IconData icon, String label});

/// The look of a file of [mediaType] named [name]. The API tells a type from the first bytes, where
/// an Office document is a zip and a spreadsheet in text is text, so the name's extension decides
/// those.
FileLook fileLook(String? mediaType, String name) {
  final type = mediaType ?? '';
  final dot = name.lastIndexOf('.');
  final extension = dot < 0 ? '' : name.substring(dot + 1).toLowerCase();

  return switch ((type, extension)) {
    (_, 'doc' || 'docx' || 'odt' || 'rtf') => (
      icon: Icons.description_rounded,
      label: 'Document',
    ),
    (_, 'xls' || 'xlsx' || 'ods' || 'csv') => (
      icon: Icons.table_chart_rounded,
      label: 'Spreadsheet',
    ),
    (_, 'ppt' || 'pptx' || 'odp') => (
      icon: Icons.slideshow_rounded,
      label: 'Presentation',
    ),
    (_, 'apk') => (icon: Icons.android_rounded, label: 'Android app'),
    ('application/pdf', _) => (
      icon: Icons.picture_as_pdf_rounded,
      label: 'PDF',
    ),
    _ when type.startsWith('image/') => (
      icon: Icons.image_rounded,
      label: 'Image',
    ),
    _ when type.startsWith('video/') => (
      icon: Icons.movie_rounded,
      label: 'Video',
    ),
    _ when type.startsWith('audio/') => (
      icon: Icons.audio_file_rounded,
      label: 'Audio',
    ),
    _ when type.startsWith('text/') => (
      icon: Icons.article_rounded,
      label: 'Text',
    ),
    _ when _archive.hasMatch(type) => (
      icon: Icons.folder_zip_rounded,
      label: 'Archive',
    ),
    _ => (icon: Icons.insert_drive_file_rounded, label: 'File'),
  };
}

final _archive = RegExp('zip|rar|7z|tar|compressed|zstd|xz');

/// A size as the app says it, counted in binary as the API's limits are: "0 bytes", "3.4 KB", "178
/// KB", "100 MB".
String formatSize(int bytes) {
  if (bytes == 1) return '1 byte';
  if (bytes < 1024) return '$bytes bytes';

  var value = bytes / 1024;
  var unit = 'KB';
  // 1,023.6 KB would round to 1024 KB
  if (value.round() >= 1024) {
    value /= 1024;
    unit = 'MB';
  }
  if (value.round() >= 1024) {
    value /= 1024;
    unit = 'GB';
  }

  final text = value < 9.95
      ? value.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '')
      : '${value.round()}';
  return '$text $unit';
}

/// A file's icon in a rounded shape, its name in large type, and a line about it. With a [picture],
/// that is in the icon's place: across the whole width, above the text.
class FileSummary extends StatelessWidget {
  const FileSummary({
    super.key,
    required this.name,
    required this.mediaType,
    required this.size,
    required this.background,
    required this.foreground,
    this.picture,
  });

  final String name;
  final String? mediaType;

  /// Null when it isn't known.
  final int? size;

  /// The colours of the icon's shape and of everything on it and beside it.
  final Color background;
  final Color foreground;

  final Widget? picture;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final look = fileLook(mediaType, name);

    final about = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          name,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: text.titleLarge?.copyWith(color: foreground),
        ),
        Text(
          size == null ? look.label : '${look.label}, ${formatSize(size!)}',
          style: text.bodyLarge?.copyWith(
            color: foreground.withValues(alpha: 0.8),
          ),
        ),
      ],
    );

    if (picture case final picture?) {
      return MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [picture, const SizedBox(height: 16), about],
        ),
      );
    }

    return MergeSemantics(
      child: Row(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: background,
              borderRadius: BorderRadius.circular(PasselShape.largeIncreased),
            ),
            child: Icon(look.icon, size: 32, color: foreground),
          ),
          const SizedBox(width: 16),
          Expanded(child: about),
        ],
      ),
    );
  }
}

/// How far a file on its way is, in a thick bar with the amounts under it, and a way to stop it.
class TransferProgress extends StatelessWidget {
  const TransferProgress({
    super.key,
    required this.label,
    required this.progress,
    required this.amount,
    required this.foreground,
    required this.cancelLabel,
    required this.onCancel,
  });

  /// What a screen reader calls it, such as "Sending menu.pdf".
  final String label;

  /// From 0 to 1, or null when it can't be told.
  final double? progress;

  /// Such as "12 MB of 100 MB".
  final String amount;
  final Color foreground;

  /// What a screen reader calls the Cancel button.
  final String cancelLabel;

  /// Null when it can't be stopped any more.
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;

    return Row(
      children: [
        Expanded(
          child: Semantics(
            container: true,
            label: label,
            value: switch (progress) {
              final progress? => '${(progress * 100).floor()}%, $amount',
              null => amount,
            },
            excludeSemantics: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(
                  value: progress,
                  minHeight: 12,
                  borderRadius: BorderRadius.circular(6),
                  color: foreground,
                  backgroundColor: foreground.withValues(alpha: 0.2),
                ),
                const SizedBox(height: 8),
                Text(
                  amount,
                  style: text.bodyLarge?.copyWith(color: foreground),
                ),
              ],
            ),
          ),
        ),
        if (onCancel != null) ...[
          const SizedBox(width: 8),
          TextButton(
            onPressed: onCancel,
            style: TextButton.styleFrom(foregroundColor: foreground),
            child: Text('Cancel', semanticsLabel: cancelLabel),
          ),
        ],
      ],
    );
  }
}
