// Rungic's design system (desktop/design in the Rungic repository) is what this package mirrors:
// RUNGIC_SRC=<a Rungic checkout> for the mirror tests; without it they are skipped (CI checks Rungic out).
import 'dart:io';

/// RUNGIC_SRC/[relative], or null when there is no such checkout or file.
String? rungicSource(String relative) {
  final root = Platform.environment['RUNGIC_SRC'];
  if (root == null || root.isEmpty) return null;
  final path = '$root/$relative';
  return FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound ? null : path;
}

/// A test's `skip:` for what it reads from Rungic.
Object rungicSkip(String relative) =>
    rungicSource(relative) == null ? 'needs a Rungic checkout in RUNGIC_SRC ($relative)' : false;
