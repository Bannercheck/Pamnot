import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Package names of the `dependencies` block at the v3 base commit (`git show e7a5617:pubspec.yaml`).
/// v3 adds no pub package (Global Constraints), so the block must keep exactly these names.
const _baseDependencies = [
  'flutter',
  'cupertino_icons',
  'home_widget',
  'flutter_local_notifications',
  'timezone',
  'flutter_timezone',
  'path_provider',
  'uuid',
  'google_mlkit_digital_ink_recognition',
  'intl',
  'perfect_freehand',
  'shared_preferences',
  'flutter_localizations',
  'flutter_staggered_grid_view',
  'speech_to_text',
  'url_launcher',
  'device_calendar_plus',
];

/// The top-level package names (two-space indent) inside the `dependencies:` block.
List<String> _dependencyNames(String pubspec) {
  final names = <String>[];
  var inside = false;
  for (final line in pubspec.split('\n')) {
    if (RegExp(r'^\S').hasMatch(line)) {
      inside = line.trimRight() == 'dependencies:';
      continue;
    }
    final match = RegExp(r'^  ([a-z0-9_]+):').firstMatch(line);
    if (inside && match != null) names.add(match.group(1)!);
  }
  return names;
}

void main() {
  final pubspec = File('pubspec.yaml').readAsStringSync();

  test('derleme numarası 9', () {
    expect(RegExp(r'^version: (.+)$', multiLine: true).firstMatch(pubspec)?.group(1), '1.0.0+9');
  });

  test('yeni pub paketi yok: dependencies v3 tabanındaki paket adlarını taşır', () {
    expect(_dependencyNames(pubspec), _baseDependencies);
  });

  test('kılavuz videoları pakette değil', () {
    expect(Directory('assets/guide').existsSync(), isFalse);
    expect(pubspec, isNot(contains('assets/guide')));
  });
}
