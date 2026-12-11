import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:rl_tools/src/cli/util.dart';


/// The key named by the escape sequence `ESC [ <params> <finalByte>` (or
/// `ESC O ...`), as [TerminalKeys.next] names keys, or null for others.
String? keyForEscapeSequence(String params, int finalByte) {
  switch (String.fromCharCode(finalByte)) {
    case 'A':
      return params.isEmpty ? 'up' : (params == '1;2' ? 'shift-up' : null);
    case 'B':
      return params.isEmpty ? 'down' : (params == '1;2' ? 'shift-down' : null);
    case '~':
      if (params == '3') return 'delete';
      if (params == '15') return 'f5';
      if (params == '21') return 'f10';
  }
  return null;
}

/// Reads single keys from the controlling terminal. While open, the terminal
/// is unbuffered and silent, with a short read timeout so that a lone ESC can
/// be told apart from the start of an arrow key's escape sequence.
class TerminalKeys {
  final RandomAccessFile _tty;
  final String _savedMode;

  TerminalKeys._(this._tty, this._savedMode);

  /// Returns null when there is no terminal to read from.
  static TerminalKeys? open() {
    final saved = _stty(['-g']);
    if (saved == null) return null;
    // -isig: Ctrl-C arrives as a key, so the terminal is always restored.
    if (_stty(['-icanon', '-echo', '-isig', 'min', '0', 'time', '1']) == null) return null;
    try {
      return TerminalKeys._(File('/dev/tty').openSync(), saved);
    } on FileSystemException {
      _stty([saved]);
      return null;
    }
  }

  static String? _stty(List<String> args) {
    final result = Process.runSync('sh', ['-c', 'stty "\$@" < /dev/tty', 'stty', ...args], stdoutEncoding: utf8);
    return result.exitCode == 0 ? result.stdout.toString().trim() : null;
  }

  int _read() => _tty.readByteSync();

  /// Waits for a key: 'up', 'down', 'shift-up' (also K), 'shift-down' (also
  /// J), 'enter', 'toggle' (space), 'tab', 'f5', 'f10', 'open', 'copy-branch',
  /// 'push', 'pull-request', 'ignore', 'ctrl-r', 'merged', 'tag', 'delete', 'yes', 'no', 'escape', 'quit', or null
  /// for anything else. Both the
  /// backspace-style Delete key and forward delete give 'delete'.
  String? next() {
    var byte = _read();
    while (byte < 0) {
      byte = _read();
    }
    switch (byte) {
      case 13:
      case 10:
        return 'enter';
      case 3:
      case 113: // q
        return 'quit';
      case 107: // k
        return 'up';
      case 106: // j
        return 'down';
      case 111: // o
      case 79: // O
        return 'open';
      case 98: // b
      case 66: // B
        return 'copy-branch';
      case 112: // p
      case 80: // P
        return 'push';
      case 114: // r
      case 82: // R
        return 'pull-request';
      case 105: // i
      case 73: // I
        return 'ignore';
      case 18: // Ctrl+R
        return 'ctrl-r';
      case 109: // m
      case 77: // M
        return 'merged';
      case 116: // t
      case 84: // T
        return 'tag';
      case 127: // Delete (backspace)
      case 8:
        return 'delete';
      case 121: // y
      case 89: // Y
        return 'yes';
      case 110: // n
      case 78: // N
        return 'no';
      case 32:
        return 'toggle';
      case 9:
        return 'tab';
      case 75: // K
        return 'shift-up';
      case 74: // J
        return 'shift-down';
      case 27:
        final second = _read();
        if (second < 0) return 'escape';
        if (second != 91 && second != 79) return null; // '[' or 'O'
        // Parameter bytes up to the final byte, as in ESC [ 1 ; 2 A.
        final params = StringBuffer();
        for (;;) {
          final next = _read();
          if (next < 0) return null;
          if (next >= 0x40 && next <= 0x7e) return keyForEscapeSequence(params.toString(), next);
          params.writeCharCode(next);
        }
    }
    return null;
  }

  void close() {
    _tty.closeSync();
    _stty([_savedMode]);
  }
}

/// What a key press in [pickFromTable] leads to: a line to show under the
/// table, or an action to run once the terminal has been restored.
class PickOutcome {
  final String message;
  final Future<void> Function()? then;

  /// Lines for a confirmation box; when set, [onConfirm] runs on y. What it
  /// returns may itself be another confirmation.
  final List<String>? confirm;
  final Future<PickOutcome> Function()? onConfirm;

  /// Drops the selected row from the table.
  final bool removeRow;

  /// Replaces the whole table (header included) with this text, keeping the
  /// selected row number where it can.
  final String? table;

  const PickOutcome.message(this.message, {this.removeRow = false, this.table})
      : then = null,
        confirm = null,
        onConfirm = null;
  const PickOutcome.finish(Future<void> Function() this.then)
      : message = '',
        confirm = null,
        onConfirm = null,
        removeRow = false,
        table = null;

  /// Asks a yes/no question in a box over the picker; any key but y cancels.
  const PickOutcome.confirm(List<String> this.confirm, Future<PickOutcome> Function() this.onConfirm)
      : message = '',
        then = null,
        removeRow = false,
        table = null;
}

/// Draws [lines] in a yellow box, followed by a y/n prompt.
List<String> confirmBox(List<String> lines) {
  const prompt = '[y] Yes    [n] No';
  final width = [prompt, ...lines].map(visibleLength).reduce(max);
  String border(String text) => '\x1b[33m$text\x1b[0m';
  String row(String text) => '${border('│')} $text${' ' * (width - visibleLength(text))} ${border('│')}';
  final indent = ' ' * ((width - prompt.length) ~/ 2);
  return [
    border('┌─${'─' * width}─┐'),
    for (final line in lines) row(line),
    row(''),
    row('$indent\x1b[1m$prompt\x1b[0m'),
    border('└─${'─' * width}─┘'),
  ];
}

/// Shows [tableText] with one highlighted row that the arrow keys (or j/k)
/// move; ESC or q exits. Any other recognized key ('enter', 'open',
/// 'copy-branch', 'delete', ...) goes to [onKey] with the selected row's index,
/// and returns null to ignore it. [hint] is shown under the table, or when
/// [hintFor] is given, what it returns for the selected row. The row at
/// [initialIndex] starts out selected.
Future<void> pickFromTable(
  String tableText,
  String hint,
  Future<PickOutcome?> Function(String key, int index) onKey, {
  String Function(int index)? hintFor,
  int initialIndex = 0,
  String noTerminalMessage = 'This needs a terminal',
}) async {
  final lines = tableText.split('\n').where((l) => l.isNotEmpty).toList();
  final header = lines.take(2).toList();
  final rows = lines.skip(2).toList();
  if (rows.isEmpty) return;

  final keys = TerminalKeys.open();
  if (keys == null) {
    print("\x1b[31mError: $noTerminalMessage\x1b[0m");
    exit(1);
  }

  final screenLines = stdout.hasTerminal ? stdout.terminalLines : 24;
  var selected = initialIndex.clamp(0, rows.length - 1);
  var top = 0;
  var message = '';
  var drawn = 0;
  PickOutcome? confirming;

  void draw() {
    final footer = confirming != null
        ? confirmBox(confirming.confirm!)
        : [
            if (rows.isNotEmpty)
              '\x1b[2m${hintFor?.call(selected) ?? hint}${rows.length > 1 ? '  (${selected + 1}/${rows.length})' : ''}\x1b[0m',
            message,
          ];
    final visible = min(rows.length, max(1, screenLines - header.length - footer.length - 1));
    if (selected < top) top = selected;
    if (selected >= top + visible) top = selected - visible + 1;
    if (top + visible > rows.length) top = max(0, rows.length - visible);
    final out = StringBuffer();
    // Back to the top of the last drawing, clearing it all: the table may
    // have shrunk.
    if (drawn > 0) out.write('\x1b[${drawn}A');
    out.write('\r\x1b[J');
    for (final line in header) {
      out.write('$line\n');
    }
    for (var i = top; i < top + visible; i++) {
      out.write(i == selected ? '\x1b[7m${rows[i]}\x1b[0m\n' : '${rows[i]}\n');
    }
    for (final line in footer) {
      out.write('$line\n');
    }
    drawn = header.length + visible + footer.length;
    stdout.write(out);
  }

  void apply(PickOutcome outcome) {
    message = outcome.message;
    if (outcome.removeRow) {
      rows.removeAt(selected);
      if (selected >= rows.length) selected = rows.length - 1;
    }
    final table = outcome.table;
    if (table != null) {
      final lines = table.split('\n').where((l) => l.isNotEmpty).toList();
      // An empty table (no rows left) keeps the old header.
      if (lines.isNotEmpty) {
        header
          ..clear()
          ..addAll(lines.take(2));
      }
      rows
        ..clear()
        ..addAll(lines.skip(2));
      selected = min(selected, rows.length - 1);
    }
  }

  stdout.write('\n\x1b[?25l');
  Future<void> Function()? then;
  try {
    while (rows.isNotEmpty) {
      draw();
      final key = keys.next();
      if (key == null) continue;
      final pending = confirming;
      if (pending != null) {
        confirming = null;
        message = '';
        if (key == 'yes') {
          final outcome = await pending.onConfirm!();
          // A confirmation can lead to another, such as a force delete.
          if (outcome.confirm != null) {
            confirming = outcome;
          } else {
            apply(outcome);
          }
        }
        continue;
      }
      switch (key) {
        case 'up':
          selected = (selected - 1 + rows.length) % rows.length;
          message = '';
        case 'down':
          selected = (selected + 1) % rows.length;
          message = '';
        case 'escape':
        case 'quit':
          return;
        default:
          final outcome = await onKey(key, selected);
          if (outcome == null) break;
          if (outcome.then != null) {
            then = outcome.then;
            return;
          }
          if (outcome.confirm != null) {
            confirming = outcome;
            break;
          }
          apply(outcome);
      }
    }
    // Every row is gone; show the final message under the header.
    draw();
  } finally {
    keys.close();
    stdout.write('\x1b[?25h');
    if (then != null) {
      await then();
    }
  }
}
