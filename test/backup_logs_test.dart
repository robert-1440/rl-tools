import 'dart:io';
import 'dart:math';

import 'package:rl_tools/backup_logs.dart';
import 'package:test/test.dart';

void main() {
  group('normalizeFilesystem', () {
    test('adds a leading slash when missing', () {
      expect(normalizeFilesystem('Volumes/Extreme SSD'), '/Volumes/Extreme SSD');
    });

    test('keeps an absolute path', () {
      expect(normalizeFilesystem('/Volumes/Extreme SSD'), '/Volumes/Extreme SSD');
    });

    test('drops trailing slashes and surrounding spaces', () {
      expect(normalizeFilesystem('  /Volumes/Backup//  '), '/Volumes/Backup');
      expect(normalizeFilesystem('/'), '/');
    });

    test('is null for nothing', () {
      expect(normalizeFilesystem(null), isNull);
      expect(normalizeFilesystem(''), isNull);
      expect(normalizeFilesystem('   '), isNull);
    });
  });

  group('backupFolder', () {
    test('is dated under backups/1440', () {
      expect(backupFolder('/Volumes/Extreme SSD', DateTime(2026, 3, 7)),
          '/Volumes/Extreme SSD/backups/1440/2026-03-07');
    });

    test('works for the root filesystem', () {
      expect(backupFolder('/', DateTime(2026, 12, 11)), '/backups/1440/2026-12-11');
    });
  });

  group('formatSize', () {
    test('shows bytes under a kilobyte', () {
      expect(formatSize(0), '0b');
      expect(formatSize(1023), '1023b');
    });

    test('uses the largest unit, to one decimal place', () {
      expect(formatSize(1024), '1.0kb');
      expect(formatSize((10.6 * 1024 * 1024).round()), '10.6mb');
      expect(formatSize((1.5 * 1024 * 1024 * 1024).round()), '1.5gb');
      expect(formatSize(3 * 1024 * 1024 * 1024 * 1024), '3.0tb');
    });

    test('rolls over to the next unit when rounding reaches 1024', () {
      expect(formatSize(1024 * 1024 - 10), '1.0mb');
    });
  });

  group('sizeTable', () {
    const mb = 1024 * 1024;

    test('shows each database before and after, with a total', () {
      final table = sizeTable({'a.db': 10 * mb, 'b.db': 2 * mb}, {'a.db': 4 * mb}, {'a.db': mb});
      final lines = table.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
      expect(lines[0].split(RegExp(r'\s{2,}')), ['Database', 'Before', 'After', 'Change', 'Backup (gz)']);
      expect(lines[2].split(RegExp(r'\s{2,}')), ['a.db', '10.0mb', '4.0mb', '-6.0mb (60%)', '1.0mb']);
      expect(lines[3].split(RegExp(r'\s{2,}')), ['b.db', '2.0mb', 'not pruned']);
      expect(lines[4].split(RegExp(r'\s{2,}')), ['Total', '12.0mb', '6.0mb', '-6.0mb (50%)', '1.0mb']);
    });
  });

  group('compressFile', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('backup_logs_test'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('replaces the file with a .gz of it, keeping its modified time', () async {
      final random = Random(1);
      final bytes = List<int>.generate(300000, (i) => i % 7 == 0 ? random.nextInt(256) : 65);
      final file = File('${dir.path}/a.db')..writeAsBytesSync(bytes);
      final modified = DateTime(2026, 1, 2, 3, 4, 5);
      file.setLastModifiedSync(modified);
      final progress = <int>[];

      final size = await compressFile(file.path, onProgress: (done, total) {
        expect(total, bytes.length);
        progress.add(done);
      });

      final gz = File('${file.path}.gz');
      expect(file.existsSync(), isFalse);
      expect(gzip.decode(gz.readAsBytesSync()), bytes);
      expect(size, gz.lengthSync());
      expect(size, lessThan(bytes.length));
      expect(gz.lastModifiedSync(), modified);
      expect(progress.last, bytes.length);
      expect(File('${file.path}.gz.partial').existsSync(), isFalse);
    });

    test('replaces an existing .gz', () async {
      final file = File('${dir.path}/a.db')..writeAsStringSync('new');
      File('${file.path}.gz').writeAsStringSync('old, and not even gzipped');

      await compressFile(file.path);

      expect(String.fromCharCodes(gzip.decode(File('${file.path}.gz').readAsBytesSync())), 'new');
    });

    test('leaves the file and nothing partial when it fails', () async {
      final file = File('${dir.path}/a.db')..writeAsStringSync('data');
      // A folder where the .gz has to go makes the rename fail.
      Directory('${file.path}.gz').createSync();

      await expectLater(compressFile(file.path), throwsA(isA<FileSystemException>()));

      expect(file.readAsStringSync(), 'data');
      expect(File('${file.path}.gz.partial').existsSync(), isFalse);
    });
  });

  group('progress lines', () {
    const mb = 1024 * 1024;

    test('show a bar, the amount done, and the rate', () {
      expect(progressLine('big.db', 2, 3, 57 * mb, 100 * mb, const Duration(seconds: 2), barWidth: 10),
          'Compressing big.db (2 of 3)  [######----]  57.0mb of 100.0mb  57%  28.5mb/s');
    });

    test('leave the rate out before any time has passed', () {
      expect(progressLine('a.db', 1, 1, 0, 0, Duration.zero, barWidth: 4),
          'Compressing a.db (1 of 1)  [####]  0b of 0b  100%');
    });

    test('sum up a finished file', () {
      expect(compressedLine('big.db', 100 * mb, 15 * mb, const Duration(milliseconds: 2450)),
          'Compressed big.db: 100.0mb → 15.0mb (85% smaller) in 2.5s');
    });

    test('name what is being done', () {
      expect(progressLine('a.db', 1, 2, mb, 4 * mb, const Duration(seconds: 1), barWidth: 4, verb: 'Copying'),
          'Copying a.db (1 of 2)  [#---]  1.0mb of 4.0mb  25%  1.0mb/s');
    });

    test('sum up a copied file', () {
      expect(copiedLine('big.db', 100 * mb, const Duration(milliseconds: 1250)), 'Copied big.db: 100.0mb in 1.3s');
    });
  });

  group('copyFile', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('backup_logs_copy'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('copies the file, keeping its times, and replaces the destination', () async {
      final bytes = List<int>.generate(250000, (i) => i % 251);
      final source = File('${dir.path}/a.db')..writeAsBytesSync(bytes);
      final modified = DateTime(2026, 2, 3, 4, 5, 6);
      final accessed = DateTime(2026, 2, 4, 5, 6, 7);
      source
        ..setLastModifiedSync(modified)
        ..setLastAccessedSync(accessed);
      Directory('${dir.path}/logs').createSync();
      final destination = File('${dir.path}/logs/a.db')..writeAsStringSync('the old database');
      final progress = <int>[];

      final size = await copyFile(source.path, destination.path, onProgress: (done, total) {
        expect(total, bytes.length);
        progress.add(done);
      });

      expect(size, bytes.length);
      expect(destination.readAsBytesSync(), bytes);
      expect(destination.lastModifiedSync(), modified);
      expect(destination.lastAccessedSync(), accessed);
      expect(source.existsSync(), isTrue);
      expect(progress.last, bytes.length);
      expect(File('${destination.path}.partial').existsSync(), isFalse);
    });

    test('leaves the destination and nothing partial when it fails', () async {
      final source = File('${dir.path}/a.db')..writeAsStringSync('new');
      // A folder where the copy has to go makes the rename fail.
      Directory('${dir.path}/b.db').createSync();

      await expectLater(copyFile(source.path, '${dir.path}/b.db'), throwsA(isA<FileSystemException>()));

      expect(Directory('${dir.path}/b.db').existsSync(), isTrue);
      expect(File('${dir.path}/b.db.partial').existsSync(), isFalse);
    });
  });
}
