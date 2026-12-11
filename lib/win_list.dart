import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:rl_tools/src/cli/picker.dart';
import 'package:rl_tools/src/cli/util.dart';
import 'package:rl_tools/src/support/macos_windows.dart';

/// Separates the fields of a window in the scripts' output.
const fieldSeparator = '\x1f';

/// Separates the windows in the scripts' output.
const recordSeparator = '\x1e';

/// The application --chrome picks.
const chromeApp = 'Google Chrome';

/// How long an AppleScript gets before it is given up on: long enough for a
/// busy app, short enough not to hang on a permission dialog nobody sees.
const scriptTimeout = Duration(seconds: 20);

/// How an app's tabs are scripted, if it has any.
enum TabStyle {
  /// Chrome and other Chromium browsers: tabs with ids, `active tab index`.
  chromium,

  /// Safari: tabs by position, `current tab`.
  safari,

  /// Terminal: tabs by position, `selected tab`, `custom title`.
  terminal,

  /// Windows only, through the app's own scripting.
  none,

  /// Windows only, through System Events (apps without scripting).
  systemEvents,
}

/// A tab of an [AppWindow].
class AppTab {
  /// The app's tab id (Chromium), or empty where tabs only have positions.
  final String id;

  /// Its 1-based position in the window when it was read.
  final int index;
  final String title;
  final String url;
  final bool active;

  const AppTab(this.index, this.title, {this.id = '', this.url = '', this.active = false});
}

/// A window of an application, as the picker shows it.
class AppWindow {
  /// The app's own window id, or through System Events, its 1-based index
  /// among the process's windows.
  final String id;
  final String title;
  final bool minimized;

  /// Where it is on screen, as left, top, right and bottom, when the app says.
  final List<int>? bounds;

  /// Its tabs, for apps whose tabs can be scripted.
  final List<AppTab> tabs;

  const AppWindow(this.id, this.title, {this.minimized = false, this.bounds, this.tabs = const []});
}

/// "left,top,right,bottom" as numbers, or null if it isn't that.
List<int>? parseBounds(String text) {
  final parts = text.split(',').map((p) => double.tryParse(p.trim())).toList();
  if (parts.length != 4 || parts.contains(null)) return null;
  return [for (final p in parts) p!.round()];
}

/// The windows in [output] of [listScript]. Each record is a window
/// (W, id, minimized, bounds, title) or a tab of the window before it (T,
/// id, index, active, URL, title).
List<AppWindow> parseWindows(String output) {
  final windows = <AppWindow>[];
  final tabs = <List<AppTab>>[];
  for (final record in output.split(recordSeparator)) {
    final fields = record.replaceFirst(RegExp(r'^\s+'), '').split(fieldSeparator);
    // A title could contain the separator; keep all of it.
    String rest(int from) => fields.sublist(from).join(fieldSeparator).trim();
    if (fields[0] == 'W' && fields.length >= 5 && fields[1].trim().isNotEmpty) {
      windows.add(AppWindow(fields[1].trim(), rest(4),
          minimized: fields[2].trim() == 'true', bounds: parseBounds(fields[3])));
      tabs.add([]);
    } else if (fields[0] == 'T' && fields.length >= 6 && tabs.isNotEmpty) {
      final index = int.tryParse(fields[2].trim());
      if (index == null) continue;
      final url = fields[4].trim();
      tabs.last.add(AppTab(index, rest(5),
          id: fields[1].trim(), url: url == 'missing value' ? '' : url, active: fields[3].trim() == 'true'));
    }
  }
  return [
    for (var i = 0; i < windows.length; i++)
      AppWindow(windows[i].id, windows[i].title,
          minimized: windows[i].minimized, bounds: windows[i].bounds, tabs: tabs[i]),
  ];
}

/// A window as the window server sees it, with the desktops it is on.
class ScreenWindow {
  final List<int> bounds;
  final List<String> desktops;

  /// Its window server number and its app's process id, for [focusWindow].
  final int number;
  final int pid;

  const ScreenWindow(this.bounds, this.desktops, {this.number = 0, this.pid = 0});
}

/// Where [app]'s windows are, from [desktopsScript]'s output.
class DesktopInfo {
  /// The desktops showing now, one per display.
  final Set<String> current;
  final List<ScreenWindow> windows;

  const DesktopInfo(this.current, this.windows);

  /// The desktop [window] is on, found by its bounds; null if no window of
  /// the app is there, or windows there disagree.
  String? desktopOf(AppWindow window) {
    final bounds = window.bounds;
    if (bounds == null) return null;
    final found = {
      for (final w in windows)
        if (w.desktops.isNotEmpty && _sameBounds(w.bounds, bounds)) w.desktops.join(', '),
    };
    return found.length == 1 ? found.single : null;
  }

  /// The window server's window for [window], found by its bounds; null
  /// unless exactly one window on a desktop is there.
  ScreenWindow? screenWindowOf(AppWindow window) {
    final bounds = window.bounds;
    if (bounds == null) return null;
    final found = [
      for (final w in windows)
        if (w.desktops.isNotEmpty && _sameBounds(w.bounds, bounds)) w,
    ];
    return found.length == 1 ? found.single : null;
  }

  static bool _sameBounds(List<int> a, List<int> b) => [for (var i = 0; i < 4; i++) (a[i] - b[i]).abs() <= 1].every((x) => x);
}

/// Parses [desktopsScript]'s JSON output.
DesktopInfo? parseDesktops(String output) {
  try {
    final json = jsonDecode(output) as Map<String, dynamic>;
    final windows = <ScreenWindow>[];
    for (final w in json['windows'] as List) {
      final bounds = (w['bounds'] as List).map((n) => (n as num).round()).toList();
      if (bounds.length != 4) continue;
      windows.add(ScreenWindow(bounds, [for (final d in w['desktops'] as List) d as String],
          number: (w['number'] as num?)?.toInt() ?? 0, pid: (w['pid'] as num?)?.toInt() ?? 0));
    }
    return DesktopInfo({for (final d in json['current'] as List) d as String}, windows);
  } on Object {
    return null;
  }
}

/// JavaScript for Automation that reports which desktop (Space) each of
/// [app]'s windows is on, through the private calls Mission Control uses.
/// Desktops are numbered across displays as Mission Control numbers them.
String desktopsScript(String app) => '''
ObjC.import('CoreGraphics');
ObjC.bindFunction('CGSMainConnectionID', ['int', []]);
ObjC.bindFunction('CGSCopySpacesForWindows', ['id', ['int', 'int', 'id']]);
ObjC.bindFunction('CGSCopyManagedDisplaySpaces', ['id', ['int']]);
const cid = \$.CGSMainConnectionID();
const names = {};
let n = 0;
const displays = ObjC.deepUnwrap(\$.CGSCopyManagedDisplaySpaces(cid)) || [];
displays.forEach(d => (d.Spaces || []).forEach(s => {
  names[s.ManagedSpaceID] = s.type === 0 ? 'Desktop ' + (++n) : 'Full screen';
}));
const current = displays.map(d => d['Current Space'] && names[d['Current Space'].ManagedSpaceID]).filter(x => x);
const info = ObjC.deepUnwrap(ObjC.castRefToObject(\$.CGWindowListCopyWindowInfo(0, 0))) || [];
const windows = info
  .filter(w => w.kCGWindowOwnerName === ${jsonEncode(app)} && w.kCGWindowLayer === 0)
  .map(w => {
    const b = w.kCGWindowBounds;
    const spaces = ObjC.deepUnwrap(\$.CGSCopySpacesForWindows(cid, 7, \$([w.kCGWindowNumber]))) || [];
    return {bounds: [b.X, b.Y, b.X + b.Width, b.Y + b.Height], desktops: spaces.map(s => names[s]).filter(x => x),
      number: w.kCGWindowNumber, pid: w.kCGWindowOwnerPID};
  });
JSON.stringify({current: current, windows: windows});
''';

/// [text] cut to at most [width] characters, with … in place of the rest.
String clip(String text, int width) =>
    text.runes.length <= width ? text : '${String.fromCharCodes(text.runes.take(width - 1))}…';

/// [url] without its scheme or a leading www., to save room.
String shortUrl(String url) => url.replaceFirst(RegExp(r'^[a-z]+://'), '').replaceFirst(RegExp(r'^www\.'), '');

/// The running apps matching [query]: those named exactly that (ignoring
/// case), or else those whose name contains it.
List<String> matchApps(List<String> running, String query) {
  final q = query.toLowerCase();
  final exact = running.where((name) => name.toLowerCase() == q).toList();
  if (exact.isNotEmpty) return exact;
  return running.where((name) => name.toLowerCase().contains(q)).toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}

/// [text] as an AppleScript string literal.
String appleScriptString(String text) => '"${text.replaceAll('\\', '\\\\').replaceAll('"', '\\"')}"';

const _sep = 'character id 31';
const _end = 'character id 30';

/// AppleScript for a window record of `w`, whose minimized state is `m` and
/// bounds `b`.
const _windowRecord = '"W" & $_sep & (id of w) & $_sep & m & $_sep & b & $_sep & (name of w) & $_end';

/// AppleScript lines setting `b` to the bounds of `w` as text, if it has any.
const _boundsLines = '''
    set b to ""
    try
      set b to my boundsText(bounds of w)
    end try''';

/// The handler for [_boundsLines]: bounds {left, top, right, bottom} as
/// "left,top,right,bottom".
const _boundsHandler = '''
on boundsText(b)
  return ((item 1 of b) as text) & "," & (item 2 of b) & "," & (item 3 of b) & "," & (item 4 of b)
end boundsText
''';

/// AppleScript for a tab record from expressions for each of its fields.
String _tabRecord(String id, String index, String active, String url, String title) =>
    '"T" & $_sep & $id & $_sep & $index & $_sep & $active & $_sep & $url & $_sep & $title & $_end';

/// Lists [app]'s windows (and tabs) in the given [style]. Every style but
/// [TabStyle.systemEvents] uses the app's own scripting dictionary, whose
/// terms only compile for apps that have them, so the wrong style fails.
String listScript(String app, TabStyle style) => _boundsHandler + _listBody(app, style);

String _listBody(String app, TabStyle style) {
  final tell = 'tell application ${appleScriptString(app)}';
  switch (style) {
    case TabStyle.systemEvents:
      return '''
set out to ""
tell application "System Events" to tell process ${appleScriptString(app)}
  repeat with i from 1 to count of windows
    set w to window i
    set m to "false"
    try
      set m to (value of attribute "AXMinimized" of w) as text
    end try
    set b to ""
    try
      set {x, y} to position of w
      set {wd, ht} to size of w
      set b to (x as text) & "," & y & "," & (x + wd) & "," & (y + ht)
    end try
    set out to out & "W" & $_sep & i & $_sep & m & $_sep & b & $_sep & (name of w) & $_end
  end repeat
end tell
return out''';
    case TabStyle.chromium:
      return '''
set out to ""
$tell
  repeat with w in windows
    set m to (minimized of w) as text
    set a to active tab index of w
$_boundsLines
    set out to out & $_windowRecord
    set i to 0
    repeat with t in tabs of w
      set i to i + 1
      set out to out & ${_tabRecord('(id of t)', 'i', '((i = a) as text)', '(URL of t)', '(title of t)')}
    end repeat
  end repeat
end tell
return out''';
    case TabStyle.safari:
      return '''
set out to ""
$tell
  repeat with w in windows
    set m to (miniaturized of w) as text
    set a to 0
    try
      set a to index of current tab of w
    end try
$_boundsLines
    set out to out & $_windowRecord
    set i to 0
    repeat with t in tabs of w
      set i to i + 1
      set u to ""
      try
        set u to (URL of t) as text
      end try
      set out to out & ${_tabRecord('""', 'i', '((i = a) as text)', 'u', '(name of t)')}
    end repeat
  end repeat
end tell
return out''';
    case TabStyle.terminal:
      return '''
set out to ""
$tell
  repeat with w in windows
    set m to (miniaturized of w) as text
$_boundsLines
    set out to out & $_windowRecord
    set i to 0
    repeat with t in tabs of w
      set i to i + 1
      set c to custom title of t
      if c is missing value or c is "" then set c to name of w
      set out to out & ${_tabRecord('""', 'i', '((selected of t) as text)', '""', 'c')}
    end repeat
  end repeat
end tell
return out''';
    case TabStyle.none:
      // Unknown single-word terms only fail where they're used, so each
      // way of asking whether it's minimized is tried.
      return '''
set out to ""
$tell
  repeat with w in windows
    set m to "false"
    try
      set m to (minimized of w) as text
    on error
      try
        set m to (miniaturized of w) as text
      on error
        try
          set m to (collapsed of w) as text
        end try
      end try
    end try
$_boundsLines
    set out to out & $_windowRecord
  end repeat
end tell
return out''';
  }
}

/// AppleScript lines that set `w` to [window]; through System Events, also
/// checking it still has the same title, as it is found by position.
String _findWindow(AppWindow window, TabStyle style) => style == TabStyle.systemEvents
    ? '''
  set w to window ${int.parse(window.id)}
  if name of w is not ${appleScriptString(window.title)} then error "The window has changed; refresh with F5"'''
    : '  set w to window id ${int.parse(window.id)}';

/// AppleScript lines that set `n` to [tab]'s current position in `w`: found
/// by id for Chromium, else by position, checked against its title for
/// Safari (not Terminal, whose titles change as programs run).
String _findTab(AppTab tab, TabStyle style) {
  if (style == TabStyle.chromium) {
    return '''
  set n to 0
  repeat with i from 1 to count of tabs of w
    if (id of tab i of w) as text is ${appleScriptString(tab.id)} then set n to i
  end repeat
  if n is 0 then error "The tab has closed; refresh with F5"''';
  }
  final check = style == TabStyle.safari
      ? '\n  if name of tab n of w is not ${appleScriptString(tab.title)} then error "The tab has changed; refresh with F5"'
      : '';
  return '''
  set n to ${tab.index}
  if n > (count of tabs of w) then error "The tab has closed; refresh with F5"$check''';
}

/// Un-minimizes [window] of [app], switches it to [tab] when given, and
/// brings it to the front; without [activate], leaves the app where it is (for
/// [focusWindow] to bring it up instead).
String raiseScript(String app, AppWindow window, TabStyle style, {AppTab? tab, bool activate = true}) {
  if (style == TabStyle.systemEvents) {
    return '''
tell application "System Events" to tell process ${appleScriptString(app)}
${_findWindow(window, style)}
  try
    set value of attribute "AXMinimized" of w to false
  end try
  perform action "AXRaise" of w
  set frontmost to true
end tell''';
  }
  final select = switch (style) {
    TabStyle.chromium => 'set active tab index of w to n',
    TabStyle.safari => 'set current tab of w to tab n of w',
    _ => 'set selected tab of w to tab n of w',
  };
  return '''
tell application ${appleScriptString(app)}
${_findWindow(window, style)}
${tab == null ? '' : '${_findTab(tab, style)}\n  $select\n'}  try
    set minimized of w to false
  end try
  try
    set miniaturized of w to false
  end try
  try
    set collapsed of w to false
  end try
  set index of w to 1
${activate ? "  activate" : ""}
end tell''';
}

/// Closes [window] of [app], or just its [tab] when given.
String closeScript(String app, AppWindow window, TabStyle style, {AppTab? tab}) {
  if (style == TabStyle.systemEvents) {
    return '''
tell application "System Events" to tell process ${appleScriptString(app)}
${_findWindow(window, style)}
  click (first button of w whose subrole is "AXCloseButton")
end tell''';
  }
  if (tab == null) {
    return 'tell application ${appleScriptString(app)} to close window id ${int.parse(window.id)}';
  }
  return '''
tell application ${appleScriptString(app)}
${_findWindow(window, style)}
${_findTab(tab, style)}
  close tab n of w
end tell''';
}

/// What running an AppleScript gave.
class ScriptResult {
  final bool ok;
  final String output;
  final bool timedOut;

  const ScriptResult(this.ok, this.output, {this.timedOut = false});
}

Future<ScriptResult> _runScript(String script, {bool javaScript = false}) async {
  final process = await Process.start('osascript', [if (javaScript) ...['-l', 'JavaScript'], '-']);
  process.stdin.write(script);
  await process.stdin.close();
  final stdoutText = process.stdout.transform(utf8.decoder).join();
  final stderrText = process.stderr.transform(utf8.decoder).join();
  final int code;
  try {
    code = await process.exitCode.timeout(scriptTimeout);
  } on TimeoutException {
    process.kill();
    return const ScriptResult(false, '', timedOut: true);
  }
  final out = (await stdoutText).trimRight();
  final err = (await stderrText).trim();
  return code == 0 ? ScriptResult(true, out) : ScriptResult(false, err.isEmpty ? out : err);
}

/// osascript's error without its "execution error:" prefix and error number.
String scriptError(String message) => message
    .replaceFirst(RegExp(r'^\d+:\d+: execution error: '), '')
    .replaceFirst(RegExp(r'\s*\(-?\d+\)$'), '')
    .trim();

String _timeoutMessage(String app) => 'macOS did not answer within ${scriptTimeout.inSeconds}s. It may be '
    'showing a dialog asking whether your terminal may control "$app" (or System Events); '
    'allow it there, or in System Settings > Privacy & Security > Automation.';

void _printUsage() {
  print('Usage: win-list [app | --chrome]');
  print('');
  print("Lists an application's windows, such as Chrome's, each followed by its");
  print('tabs (for Chrome and other Chromium browsers, Safari and Terminal; ▸ marks');
  print('the active one), to pick one with the arrow keys (or j/k):');
  print('');
  print('  Enter   Bring the window to the front (un-minimizing it), or switch its');
  print('          window to the tab and bring that to the front');
  print('  Delete  Close the window or the tab, after confirming');
  print('  F5      Read the windows again');
  print('  Esc, q  Exit');
  print('');
  print('  --chrome  The "$chromeApp" application, without matching a name');
  print('');
  print('app is matched against the running applications, ignoring case: an exact');
  print("name first, or else part of one, so 'chrome' finds Google Chrome. When it");
  print('matches several, or is left out, the applications are listed to pick one.');
  print('');
  print('Windows are read through the app\'s own AppleScript support, which sees');
  print('every Space and minimized windows. Apps without it are read through');
  print('System Events instead, which needs Accessibility permission for your');
  print('terminal and only sees windows on the current Space.');
  print('');
  print('The Desktop column shows which desktop (Space) each window is on, numbered');
  print('as Mission Control numbers them at the time (with "Automatically rearrange');
  print('Spaces based on most recent use" on, the numbers change as you use them).');
  print('Enter on a window or tab on another desktop switches to that desktop. That');
  print('needs Accessibility permission for your terminal (System Settings > Privacy');
  print('& Security > Accessibility) and uses private macOS calls; without them,');
  print('win-list says which desktop the window is on.');
}

/// Lets the user pick one of [apps] under [heading]; null if they exit.
Future<String?> _pickApp(List<String> apps, String heading) async {
  final table = TableBuilder()..addColumn('app', displayName: 'Application');
  for (final app in apps) {
    table.addRow({'app': app});
  }
  String? chosen;
  print(heading);
  await pickFromTable(
    table.build(),
    '↑/↓ select, Enter list its windows, Esc exit',
    noTerminalMessage: 'win-list needs a terminal to pick an application; name one instead (win-list app)',
    (key, index) async {
      if (key != 'enter') return null;
      chosen = apps[index];
      return PickOutcome.finish(() async {});
    },
  );
  return chosen;
}

Never _fail(String message) {
  stderr.writeln('\x1b[31mError: $message\x1b[0m');
  exit(1);
}

Future<void> process(List<String> args) async {
  String? query;
  for (final arg in args) {
    if (arg == '-h' || arg == '--help') {
      _printUsage();
      return;
    }
    if (arg == '--chrome' && query == null) {
      query = chromeApp;
      continue;
    }
    if (arg == '--chrome' || (query != null && !arg.startsWith('-'))) {
      stderr.writeln('\x1b[31mError: Give only one application (a name, or --chrome)\x1b[0m');
      _printUsage();
      exit(1);
    }
    if (arg.startsWith('-')) {
      stderr.writeln("\x1b[31mError: Unknown option '$arg'\x1b[0m");
      _printUsage();
      exit(1);
    }
    query = arg;
  }

  final running = await _runScript('''
set AppleScript's text item delimiters to linefeed
tell application "System Events" to set names to name of every process whose background only is false
return names as text''');
  if (running.timedOut) _fail(_timeoutMessage('System Events'));
  if (!running.ok) _fail('Unable to list the running applications: ${scriptError(running.output)}');
  final apps = running.output.split('\n').map((n) => n.trim()).where((n) => n.isNotEmpty).toSet().toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));

  final String app;
  if (query == null) {
    if (apps.isEmpty) _fail('No applications are running');
    final chosen = await _pickApp(apps, 'Running applications');
    if (chosen == null) return;
    app = chosen;
  } else {
    final matches = matchApps(apps, query);
    if (matches.isEmpty) {
      _fail("No running application matches '$query'. Running: ${apps.join(', ')}");
    }
    if (matches.length > 1) {
      final chosen = await _pickApp(matches, "Applications matching '$query'");
      if (chosen == null) return;
      app = chosen;
    } else {
      app = matches.single;
    }
  }

  TabStyle? style;
  var windows = <AppWindow>[];

  // Reads the windows, returning why it couldn't, if it couldn't. The first
  // time, each style is tried until one works.
  // Which desktop each window is on, when macOS will say (it's left out
  // otherwise).
  DesktopInfo? desktops;

  // The desktop [w] is on, marked when it is showing now.
  String desktopOf(AppWindow w) {
    final info = desktops;
    final desktop = info?.desktopOf(w);
    if (info == null || desktop == null) return '';
    return info.current.contains(desktop) ? '$desktop (current)' : desktop;
  }

  Future<String?> loadWindows() async {
    final tries = style == null ? TabStyle.values : [style!];
    String? lastError;
    for (final s in tries) {
      final result = await _runScript(listScript(app, s));
      if (result.timedOut) return _timeoutMessage(s == TabStyle.systemEvents ? 'System Events' : app);
      if (result.ok) {
        style = s;
        windows = parseWindows(result.output);
        return null;
      }
      lastError = scriptError(result.output);
    }
    if (style == null) {
      return '$app has no AppleScript support, and System Events could not read its windows '
          '($lastError). Your terminal may need Accessibility permission in '
          'System Settings > Privacy & Security > Accessibility.';
    }
    return 'Unable to read the windows of $app: $lastError';
  }

  // Reads the windows, and which desktops they're on.
  Future<String?> load() async {
    final desktopsRun = _runScript(desktopsScript(app), javaScript: true);
    final error = await loadWindows();
    final desktopsResult = await desktopsRun;
    desktops = desktopsResult.ok ? parseDesktops(desktopsResult.output) : null;
    return error;
  }

  // The picker's rows: each window, followed by its tabs.
  var rows = <(AppWindow, AppTab?)>[];

  String buildTable() {
    rows = [
      for (final w in windows) ...[(w, null), for (final t in w.tabs) (w, t)],
    ];
    final hasTabs = windows.any((w) => w.tabs.isNotEmpty);
    final hasUrls = windows.any((w) => w.tabs.any((t) => t.url.isNotEmpty));
    final table = TableBuilder()
      ..addColumn('n', displayName: '#')
      ..addColumn('title', displayName: 'Title');
    if (hasUrls) table.addColumn('url', displayName: 'URL');
    if (hasTabs && !hasUrls) table.addColumn('url', displayName: 'Tabs');
    final showDesktops = windows.any((w) => desktopOf(w).isNotEmpty);
    if (showDesktops) table.addColumn('desktop', displayName: 'Desktop');
    table.addColumn('minimized', displayName: 'Minimized');
    var number = 0;
    for (final (w, t) in rows) {
      if (t == null) {
        number++;
        table.addRow({
          'n': '$number',
          'title': clip(w.title.isEmpty ? '(untitled)' : w.title, 60),
          'url': w.tabs.isEmpty ? '' : '(window, ${tabCount(w.tabs.length)})',
          'desktop': desktopOf(w),
          'minimized': w.minimized ? 'yes' : '',
        });
      } else {
        // The active tab is marked with ▸.
        table.addRow({
          'n': '',
          'title': '${t.active ? '  ▸ ' : '    '}${clip(t.title.isEmpty ? '(untitled)' : t.title, 56)}',
          'url': clip(shortUrl(t.url), 50),
          'desktop': '',
          'minimized': '',
        });
      }
    }
    return table.build();
  }

  final error = await load();
  if (error != null) _fail(error);
  if (windows.isEmpty) {
    print('$app has no windows${style == TabStyle.systemEvents ? ' on this Space' : ''}');
    return;
  }

  PickOutcome warn(String text) => PickOutcome.message('\x1b[33m$text\x1b[0m');

  String hintFor(int index) {
    final (_, tab) = rows[index];
    return tab == null
        ? '↑/↓ select, Enter bring to front, Delete close window, F5 refresh, Esc exit'
        : '↑/↓ select, Enter switch to tab, Delete close tab, F5 refresh, Esc exit';
  }

  print('$app${style == TabStyle.systemEvents ? ' (through System Events: this Space only)' : ''}');
  await pickFromTable(
    buildTable(),
    '↑/↓ select, Enter bring to front, Delete close, F5 refresh, Esc exit',
    hintFor: hintFor,
    noTerminalMessage: 'win-list needs a terminal',
    (key, index) async {
      final (window, tab) = rows[index];
      final s = style!;
      switch (key) {
        case 'enter':
          return PickOutcome.finish(() async {
            Future<void> raise({required bool activate}) async {
              final result = await _runScript(raiseScript(app, window, s, tab: tab, activate: activate));
              if (result.timedOut) _fail(_timeoutMessage(app));
              if (!result.ok) {
                _fail('Unable to bring the ${tab == null ? 'window' : 'tab'} to the front: '
                    '${scriptError(result.output)}');
              }
            }

            // macOS only follows an app to another desktop when it has no
            // window on this one, so a window elsewhere is raised the way
            // window switchers do, which switches desktops. The app isn't
            // activated first: that starts its own switch, which can win.
            final desktop = desktops?.desktopOf(window);
            if (desktop == null || desktops!.current.contains(desktop)) {
              await raise(activate: true);
              return;
            }
            await raise(activate: false);
            final screenWindow = desktops!.screenWindowOf(window);
            final failure = screenWindow == null
                ? FocusFailure.notFound
                : focusWindow(screenWindow.pid, screenWindow.number);
            if (failure == null) return;
            await raise(activate: true);
            final why = switch (failure) {
              FocusFailure.notTrusted => ' (switching desktops needs Accessibility permission for your terminal, '
                  'in System Settings > Privacy & Security > Accessibility)',
              FocusFailure.unsupported => ' (this macOS does not offer the calls win-list switches desktops with)',
              FocusFailure.notFound => " (win-list couldn't find the window to switch to it)",
              FocusFailure.refused => ' (macOS refused to switch to it)',
            };
            print('\x1b[33mThat window is on $desktop$why. Switch there with Mission Control '
                'or Ctrl+←/→.\x1b[0m');
          });

        case 'delete':
          final title = (tab?.title ?? window.title).isEmpty ? '(untitled)' : (tab?.title ?? window.title);
          final lastTab = tab != null && window.tabs.length == 1;
          return PickOutcome.confirm([
            tab == null ? 'Close this $app window?' : 'Close this tab?',
            '',
            '  ${clip(title, 70)}',
            if (tab != null && tab.url.isNotEmpty) '  \x1b[2m${clip(shortUrl(tab.url), 70)}\x1b[0m',
            if (tab == null && window.tabs.length > 1) '\x1b[33m  It has ${tabCount(window.tabs.length)}\x1b[0m',
            if (lastTab) '\x1b[33m  It is the window\'s only tab, so the window closes too\x1b[0m',
          ], () async {
            final result = await _runScript(closeScript(app, window, s, tab: tab));
            if (result.timedOut) return warn(_timeoutMessage(app));
            if (!result.ok) {
              return warn('Unable to close the ${tab == null ? 'window' : 'tab'}: ${scriptError(result.output)}');
            }
            // Some apps ask first (unsaved changes, several tabs), so read
            // the windows again rather than assume it went.
            await Future<void>.delayed(const Duration(milliseconds: 300));
            final error = await load();
            if (error != null) return warn(error);
            final windowLeft = windows.where((w) => w.id == window.id).firstOrNull;
            final closed = tab == null || windowLeft == null
                ? windowLeft == null
                : !windowLeft.tabs.any((t) => tab.id.isNotEmpty ? t.id == tab.id : t.title == tab.title);
            return PickOutcome.message(
                closed
                    ? '\x1b[32mClosed ${clip(title, 70)}\x1b[0m'
                    : '\x1b[33m$app may be asking about closing it\x1b[0m',
                table: buildTable());
          });

        case 'f5':
          final error = await load();
          if (error != null) return warn(error);
          return PickOutcome.message('\x1b[32mRefreshed\x1b[0m', table: buildTable());
      }
      return null;
    },
  );
  if (windows.isEmpty) print('$app has no windows left');
}

String tabCount(int n) => '$n tab${n == 1 ? '' : 's'}';
