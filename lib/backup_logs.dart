import 'dart:io';
import 'dart:math';

import 'package:rl_tools/src/cli/util.dart';

/// The environment variable naming the filesystem to back up to.
const backupFilesystemVariable = 'BACKUP_LOG_FILESYSTEM';

/// The Python script the prune-logs alias runs, relative to the home folder.
const pruneScript = 'repos/log-puller/src/log_puller/cleanup.py';

/// Where the logs live, relative to the home folder.
const logsFolder = 'aws-logs';

/// Where the backups go, relative to the filesystem.
const backupsFolder = 'backups/1440';

/// [filesystem] as an absolute path: with a leading '/' added when missing,
/// and without trailing slashes. Null when there is nothing to it.
String? normalizeFilesystem(String? filesystem) {
  var path = filesystem?.trim() ?? '';
  if (path.isEmpty) return null;
  if (!path.startsWith('/')) path = '/$path';
  path = path.replaceFirst(RegExp(r'/+$'), '');
  return path.isEmpty ? '/' : path;
}

/// [bytes] in the largest unit it fills, to one decimal place: 512b, 10.6mb,
/// 1.5gb.
String formatSize(int bytes) {
  const units = ['b', 'kb', 'mb', 'gb', 'tb', 'pb'];
  if (bytes < 1024) return '${bytes}b';
  var size = bytes.toDouble();
  var unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  // Rounding can reach 1024.0 (1023.96kb), which reads better as 1.0mb.
  if (size.toStringAsFixed(1) == '1024.0' && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  return '${size.toStringAsFixed(1)}${units[unit]}';
}

/// The size of each database in [folder] by file name, or with [compressed],
/// of each gzipped one (a.db.gz) by the name it had before (a.db).
Map<String, int> fileSizes(String folder, {bool compressed = false}) {
  final dir = Directory(folder);
  if (!dir.existsSync()) return {};
  final suffix = compressed ? '.db.gz' : '.db';
  final sizes = <String, int>{};
  for (final file in dir.listSync().whereType<File>()) {
    final name = file.path.split('/').last;
    if (!name.endsWith(suffix)) continue;
    sizes[compressed ? name.substring(0, name.length - 3) : name] = file.lengthSync();
  }
  return sizes;
}

/// A table of each database's size [before] the prune, [after] it (for those
/// that were pruned), and its [compressed] backup's, with a total row.
String sizeTable(Map<String, int> before, Map<String, int> after, Map<String, int> compressed) {
  final names = {...before.keys, ...after.keys}.toList()..sort();
  String change(int? from, int? to) {
    if (from == null || to == null) return '';
    if (to == from) return 'same';
    final percent = from == 0 ? 0 : ((from - to) * 100 / from).round();
    return to < from ? '-${formatSize(from - to)} ($percent%)' : '+${formatSize(to - from)}';
  }

  int total(Map<String, int> sizes) => sizes.values.fold(0, (a, b) => a + b);
  final table = TableBuilder()
    ..addColumn('name', displayName: 'Database')
    ..addColumn('before', displayName: 'Before')
    ..addColumn('after', displayName: 'After')
    ..addColumn('change', displayName: 'Change')
    ..addColumn('backup', displayName: 'Backup (gz)');
  for (final name in names) {
    final from = before[name];
    final to = after[name];
    table.addRow({
      'name': name,
      'before': from == null ? '' : formatSize(from),
      'after': to == null ? 'not pruned' : formatSize(to),
      'change': change(from, to),
      'backup': compressed[name] == null ? '' : formatSize(compressed[name]!),
    });
  }
  // The total after counts the unpruned databases at their size before.
  final totalBefore = total(before);
  final totalAfter = total({...before, ...after});
  table.addRow({
    'name': 'Total',
    'before': formatSize(totalBefore),
    'after': formatSize(totalAfter),
    'change': change(totalBefore, totalAfter),
    'backup': compressed.isEmpty ? '' : formatSize(total(compressed)),
  });
  return table.build();
}

/// Compresses [path] into [path].gz, as gzip does (at its default level),
/// replacing an existing .gz and deleting [path] once the .gz is complete. The
/// .gz keeps [path]'s modified time. [onProgress] is told how many of the
/// file's bytes have been read so far. Returns the .gz's size. On failure
/// [path] is left alone and nothing partial is left behind.
Future<int> compressFile(String path, {void Function(int done, int total)? onProgress}) async {
  final source = File(path);
  final stat = source.statSync();
  final total = stat.size;
  final partial = File('$path.gz.partial');
  var done = 0;
  try {
    final counted = source.openRead().map((chunk) {
      done += chunk.length;
      onProgress?.call(done, total);
      return chunk;
    });
    await counted.transform(GZipCodec(level: 6).encoder).pipe(partial.openWrite());
    final result = partial.renameSync('$path.gz');
    result.setLastModifiedSync(stat.modified);
    source.deleteSync();
    return result.lengthSync();
  } catch (_) {
    if (partial.existsSync()) partial.deleteSync();
    rethrow;
  }
}

/// Copies [path] to [destination] (a file path), replacing it once the copy
/// is complete, as cp -p does: the copy keeps [path]'s modified and accessed
/// times. [onProgress] is told how many bytes have been copied so far.
/// Returns the copy's size. On failure [destination] is left alone and
/// nothing partial is left behind.
Future<int> copyFile(String path, String destination, {void Function(int done, int total)? onProgress}) async {
  final source = File(path);
  final stat = source.statSync();
  final total = stat.size;
  final partial = File('$destination.partial');
  var done = 0;
  try {
    final counted = source.openRead().map((chunk) {
      done += chunk.length;
      onProgress?.call(done, total);
      return chunk;
    });
    await counted.pipe(partial.openWrite());
    final result = partial.renameSync(destination);
    result.setLastModifiedSync(stat.modified);
    result.setLastAccessedSync(stat.accessed);
    return result.lengthSync();
  } catch (_) {
    if (partial.existsSync()) partial.deleteSync();
    rethrow;
  }
}

/// The status line for a file being worked on: what is being done to it
/// ([verb], such as Compressing), its [name], which of [count] it is
/// ([number]), a bar, how much of its [total] bytes are [done], and how fast
/// that went over [elapsed].
String progressLine(String name, int number, int count, int done, int total, Duration elapsed,
    {int barWidth = 20, String verb = 'Compressing'}) {
  final fraction = total == 0 ? 1.0 : (done / total).clamp(0.0, 1.0);
  final filled = (fraction * barWidth).round();
  final seconds = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
  final rate = seconds > 0 ? '  ${formatSize((done / seconds).round())}/s' : '';
  return '$verb $name ($number of $count)  [${'#' * filled}${'-' * (barWidth - filled)}]  '
      '${formatSize(done)} of ${formatSize(total)}  ${total == 0 ? 100 : min(done, total) * 100 ~/ total}%$rate';
}

/// The line for a file of [size] bytes that was copied in [elapsed].
String copiedLine(String name, int size, Duration elapsed) =>
    'Copied $name: ${formatSize(size)} in ${(elapsed.inMilliseconds / 1000).toStringAsFixed(1)}s';

/// The line for a file that was compressed from [before] to [after] bytes in
/// [elapsed].
String compressedLine(String name, int before, int after, Duration elapsed) {
  final saved = before == 0 ? 0 : ((before - after) * 100 / before).round();
  return 'Compressed $name: ${formatSize(before)} → ${formatSize(after)} ($saved% smaller) '
      'in ${(elapsed.inMilliseconds / 1000).toStringAsFixed(1)}s';
}

/// Runs [work] on each of [paths], showing its progress on a terminal as
/// [verb] (such as Compressing), then the line [done] gives for it. [work]
/// returns the size of what it made. Fails with [failure] if [work] does.
Future<void> _eachWithProgress(
  List<String> paths,
  String verb,
  Future<int> Function(String path, void Function(int done, int total) onProgress) work,
  String Function(String name, int size, int result, Duration elapsed) done,
  String failure,
) async {
  final live = stdout.hasTerminal;
  for (var i = 0; i < paths.length; i++) {
    final path = paths[i];
    final name = path.split('/').last;
    final size = File(path).lengthSync();
    final watch = Stopwatch()..start();
    var lastDrawn = -1000;
    void draw(int done, int total) {
      if (!live) return;
      // At most ten redraws a second, plus the last one.
      if (done < total && watch.elapsedMilliseconds - lastDrawn < 100) return;
      lastDrawn = watch.elapsedMilliseconds;
      stdout.write('\r\x1b[2K${progressLine(name, i + 1, paths.length, done, total, watch.elapsed, verb: verb)}');
    }

    draw(0, size);
    final int result;
    try {
      result = await work(path, draw);
    } catch (e) {
      if (live) stdout.write('\r\x1b[2K');
      _fail('$failure $path: $e');
    }
    if (live) stdout.write('\r\x1b[2K');
    print(done(name, size, result, watch.elapsed));
  }
}

/// Compresses each of [paths], showing its progress on a terminal.
Future<void> _compressAll(List<String> paths) => _eachWithProgress(
      paths,
      'Compressing',
      (path, onProgress) => compressFile(path, onProgress: onProgress),
      compressedLine,
      'Unable to compress',
    );

/// Copies each of [paths] into [folder], showing its progress on a terminal.
Future<void> _copyAll(List<String> paths, String folder) => _eachWithProgress(
      paths,
      'Copying',
      (path, onProgress) => copyFile(path, '$folder/${path.split('/').last}', onProgress: onProgress),
      (name, size, _, elapsed) => copiedLine(name, size, elapsed),
      'Unable to copy',
    );

/// [date] as YYYY-MM-DD.
String dateFolderName(DateTime date) => '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

/// Today's backup folder on [filesystem].
String backupFolder(String filesystem, DateTime date) =>
    '${filesystem == '/' ? '' : filesystem}/$backupsFolder/${dateFolderName(date)}';

void _printUsage() {
  print('Usage: backup-logs [--target filesystem] [--eject] [--dry-run]');
  print('');
  print('Backs up the log databases in ~/$logsFolder:');
  print('');
  print('  1. Prunes them (as prune-logs --all does), vacuuming each one that had');
  print('     entries removed into <filesystem>/$backupsFolder/YYYY-MM-DD');
  print('  2. Copies those pruned databases back into ~/$logsFolder, keeping their');
  print('     file times (showing the progress)');
  print('  3. Compresses the backed-up databases (to .gz, showing the progress)');
  print('');
  print('The filesystem to back up to comes from \$$backupFilesystemVariable, or when it');
  print("isn't set, is asked for. A '/' is added to the front when it is missing,");
  print("so 'Volumes/Extreme SSD' means '/Volumes/Extreme SSD'.");
  print('');
  print('  --target filesystem  Back up to this filesystem instead');
  print('  --eject              Eject the filesystem (diskutil eject) once the backup');
  print('                       has finished successfully');
  print('  --dry-run            Describe what would be done, without doing it');
}

Never _fail(String message) {
  stderr.writeln('\x1b[31mError: $message\x1b[0m');
  exit(1);
}

/// The mount point of the filesystem [path] is on, or null if df can't say.
String? _mountPointOf(String path) {
  final result = Process.runSync('df', ['-P', path]);
  if (result.exitCode != 0) return null;
  final lines = result.stdout.toString().trim().split('\n');
  if (lines.length < 2) return null;
  // Filesystem 1024-blocks Used Available Capacity Mounted-on, where the
  // mount point (which may contain spaces) starts at the sixth field.
  final match = RegExp(r'^\S+\s+\d+\s+\d+\s+\d+\s+\d+%\s+(.+)$').firstMatch(lines.last);
  return match?.group(1);
}

/// True if [path] is where a filesystem is mounted.
bool _isMountPoint(String path) => _mountPointOf(path) == path;

/// [text] quoted for a shell when it needs to be.
String _quote(String text) =>
    RegExp(r'^[\w@%+=:,./-]+$').hasMatch(text) ? text : "'${text.replaceAll("'", "'\\''")}'";

/// Runs [executable] with the terminal attached, failing if it fails.
Future<void> _run(String executable, List<String> args, {String? workingDirectory}) async {
  final process = await Process.start(executable, args,
      workingDirectory: workingDirectory, mode: ProcessStartMode.inheritStdio);
  final code = await process.exitCode;
  if (code != 0) _fail('$executable ${args.join(' ')} failed (exit code $code)');
}

Future<void> process(List<String> args) async {
  String? targetArg;
  var dryRun = false;
  var eject = false;
  Never usageError(String message) {
    stderr.writeln('\x1b[31mError: $message\x1b[0m');
    _printUsage();
    exit(1);
  }

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '-h' || arg == '--help') {
      _printUsage();
      return;
    } else if (arg == '--dry-run') {
      dryRun = true;
    } else if (arg == '--eject') {
      eject = true;
    } else if (arg == '--target' || arg.startsWith('--target=')) {
      final value = arg == '--target' ? (++i < args.length ? args[i] : null) : arg.substring('--target='.length);
      if (value == null) usageError('--target needs a filesystem');
      targetArg = normalizeFilesystem(value);
      if (targetArg == null) usageError('--target needs a filesystem');
    } else {
      usageError("Unknown ${arg.startsWith('-') ? 'option' : 'argument'} '$arg'");
    }
  }

  final home = Platform.environment['HOME'];
  if (home == null || home.isEmpty) _fail('HOME is not set');

  var filesystem = targetArg ?? normalizeFilesystem(Platform.environment[backupFilesystemVariable]);
  if (filesystem == null) {
    stdout.write('Filesystem to back up to: ');
    filesystem = normalizeFilesystem(stdin.readLineSync());
    if (filesystem == null) _fail('No filesystem given');
  }
  if (!Directory(filesystem).existsSync()) _fail("'$filesystem' doesn't exist; is it mounted?");
  if (eject && filesystem == '/') _fail("--eject can't eject the root filesystem");
  if (eject && !_isMountPoint(filesystem)) {
    _fail("--eject needs a mounted drive, but '$filesystem' is a folder on ${_mountPointOf(filesystem) ?? 'another filesystem'}");
  }

  final logs = '$home/$logsFolder';
  if (!Directory(logs).existsSync()) _fail("'$logs' doesn't exist");
  final script = '$home/$pruneScript';
  if (!File(script).existsSync()) _fail("The prune script '$script' doesn't exist");

  final target = backupFolder(filesystem, DateTime.now());
  if (dryRun) {
    final current = Directory(logs)
        .listSync()
        .whereType<File>()
        .map((f) => f.path.split('/').last)
        .where((n) => n.endsWith('.db'))
        .toList()
      ..sort();
    final sizes = fileSizes(logs);
    if (sizes.isNotEmpty) {
      final table = TableBuilder()
        ..addColumn('name', displayName: 'Database')
        ..addColumn('size', displayName: 'Size');
      for (final name in sizes.keys.toList()..sort()) {
        table.addRow({'name': name, 'size': formatSize(sizes[name]!)});
      }
      table.addRow({'name': 'Total', 'size': formatSize(sizes.values.fold(0, (a, b) => a + b))});
      print(table.build().trimRight());
      print('');
    }
    print('Dry run: nothing will be changed. backup-logs would:');
    print('');
    print('  1. Prune the ${current.length} database${current.length == 1 ? '' : 's'} in $logs'
        '${current.isEmpty ? '' : ' (${current.join(', ')})'},');
    print('     vacuuming each one that has entries removed into $target:');
    print('       cd ${_quote(logs)} && python3 ${_quote(script)} --all --target ${_quote(target)}');
    print('  2. Copy the pruned databases back into $logs, keeping their');
    print('     file times (as cp -p would)');
    print('  3. Compress the backed-up databases to .gz, replacing each .db in');
    print('     $target (as gzip -f would)');
    if (eject) {
      print('  4. Eject $filesystem:');
      print('       diskutil eject ${_quote(filesystem)}');
    }
    if (Directory(target).existsSync()) {
      print('');
      print('$target already exists; databases pruned again would replace those in it.');
    }
    return;
  }
  print('Backing up $logs to $target');

  final before = fileSizes(logs);

  // prune-logs --all --target <folder>
  await _run('python3', [script, '--all', '--target', target], workingDirectory: logs);

  final targetDir = Directory(target);
  final databases = targetDir.existsSync()
      ? (targetDir.listSync().whereType<File>().map((f) => f.path).where((p) => p.endsWith('.db')).toList()..sort())
      : <String>[];
  final after = fileSizes(target);
  if (databases.isEmpty) {
    print('No databases were pruned, so there is nothing to copy back or compress');
    print('');
    print(sizeTable(before, after, const {}).trimRight());
  } else {
    print('Copying ${databases.length} pruned database${databases.length == 1 ? '' : 's'} back to $logs ...');
    await _copyAll(databases, logs);

    print('Compressing the backups in $target ...');
    await _compressAll(databases);

    print('');
    // Only this run's backups, not ones left by an earlier run today.
    final compressed = fileSizes(target, compressed: true)..removeWhere((name, _) => !after.containsKey(name));
    print(sizeTable(before, after, compressed).trimRight());
    print('');
    print('\x1b[32mBacked up ${databases.length} database${databases.length == 1 ? '' : 's'} to $target\x1b[0m');
  }

  if (eject) {
    print('Ejecting $filesystem ...');
    final result = await Process.run('diskutil', ['eject', filesystem]);
    final output = '${result.stdout}${result.stderr}'.trim();
    if (result.exitCode != 0) {
      _fail('The backup finished, but $filesystem could not be ejected'
          '${output.isEmpty ? '' : ': $output'}');
    }
    if (output.isNotEmpty) print(output);
  }
}
