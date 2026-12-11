import 'package:rl_tools/win_list.dart';
import 'package:test/test.dart';

void main() {
  String record(List<String> fields) => fields.join(fieldSeparator) + recordSeparator;

  group('parseWindows', () {
    test('reads each window with its tabs', () {
      final windows = parseWindows(record(['W', '618368302', 'false', '10,20,1010,820', 'Inbox - Mail']) +
          record(['T', '11', '1', 'false', 'https://mail.google.com/', 'Inbox - Mail']) +
          record(['T', '12', '2', 'true', 'https://github.com/x', 'Pull request #58']) +
          record(['W', '618368170', 'true', '', 'Docs']));
      expect(windows.map((w) => [w.id, w.title, w.minimized, w.bounds, w.tabs.length]), [
        ['618368302', 'Inbox - Mail', false, [10, 20, 1010, 820], 2],
        ['618368170', 'Docs', true, null, 0],
      ]);
      final tab = windows.first.tabs[1];
      expect([tab.id, tab.index, tab.active, tab.url, tab.title], ['12', 2, true, 'https://github.com/x', 'Pull request #58']);
    });

    test('keeps a title containing tabs or the separator', () {
      final windows = parseWindows(record(['W', '1', 'false', '', 'a\tb${fieldSeparator}c']) +
          record(['T', '', '1', 'true', '', 'x${fieldSeparator}y']));
      expect(windows.single.title, 'a\tb${fieldSeparator}c');
      expect(windows.single.tabs.single.title, 'x${fieldSeparator}y');
    });

    test('treats a missing URL as none', () {
      final windows = parseWindows(record(['W', '1', 'false', '', 'w']) + record(['T', '', '1', 'true', 'missing value', 't']));
      expect(windows.single.tabs.single.url, '');
    });

    test('allows an empty title', () {
      expect(parseWindows(record(['W', '7', 'false', '', ''])).single.title, '');
    });

    test('skips blank and malformed records, and tabs before any window', () {
      expect(parseWindows(''), isEmpty);
      expect(parseWindows('\n'), isEmpty);
      expect(parseWindows(record(['W', 'two'])), isEmpty);
      expect(parseWindows(record(['T', '1', '1', 'true', '', 'orphan'])), isEmpty);
      expect(parseWindows(record(['W', '1', 'false', '', 'w']) + record(['T', '1', 'x', 'true', '', 't'])).single.tabs,
          isEmpty);
    });
  });

  group('parseBounds', () {
    test('reads four numbers, rounding', () {
      expect(parseBounds('0,25,1920.0,1080'), [0, 25, 1920, 1080]);
      expect(parseBounds('-1800, 266, 0, 1305.6'), [-1800, 266, 0, 1306]);
    });

    test('is null for anything else', () {
      expect(parseBounds(''), isNull);
      expect(parseBounds('1,2,3'), isNull);
      expect(parseBounds('a,b,c,d'), isNull);
    });
  });

  group('desktops', () {
    const json = '{"current":["Desktop 1","Desktop 4"],"windows":['
        '{"bounds":[574,439,2791,1591],"desktops":["Desktop 3"]},'
        '{"bounds":[0,0,1,1],"desktops":["Desktop 2"]},'
        '{"bounds":[100,100,900,700],"desktops":["Desktop 1"]},'
        '{"bounds":[100,100,900,700],"desktops":["Desktop 2"]},'
        '{"bounds":[5,5,500,500],"desktops":[]}]}';

    test('find the desktop of a window by its bounds', () {
      final info = parseDesktops(json)!;
      expect(info.current, {'Desktop 1', 'Desktop 4'});
      expect(info.desktopOf(const AppWindow('1', 'a', bounds: [574, 439, 2791, 1591])), 'Desktop 3');
      // Within a point, as the two report positions slightly differently.
      expect(info.desktopOf(const AppWindow('1', 'a', bounds: [575, 439, 2791, 1590])), 'Desktop 3');
    });

    test('give no desktop when unknown or ambiguous', () {
      final info = parseDesktops(json)!;
      expect(info.desktopOf(const AppWindow('1', 'a')), isNull);
      expect(info.desktopOf(const AppWindow('1', 'a', bounds: [1, 2, 3, 4])), isNull);
      expect(info.desktopOf(const AppWindow('1', 'a', bounds: [100, 100, 900, 700])), isNull);
      // Minimized windows are on no desktop.
      expect(info.desktopOf(const AppWindow('1', 'a', bounds: [5, 5, 500, 500])), isNull);
    });

    test('ignore output that is not the expected JSON', () {
      expect(parseDesktops(''), isNull);
      expect(parseDesktops('{"current": 3}'), isNull);
    });

    test('the script looks for the app by its exact name', () {
      expect(desktopsScript('Google Chrome'), contains('w.kCGWindowOwnerName === "Google Chrome"'));
    });
  });

  group('clip and shortUrl', () {
    test('clip cuts long text with an ellipsis', () {
      expect(clip('short', 10), 'short');
      expect(clip('exactly10!', 10), 'exactly10!');
      expect(clip('much too long', 8), 'much to…');
    });

    test('shortUrl drops the scheme and www.', () {
      expect(shortUrl('https://www.github.com/a'), 'github.com/a');
      expect(shortUrl('chrome://settings'), 'settings');
      expect(shortUrl(''), '');
    });
  });

  group('matchApps', () {
    const running = ['Finder', 'Google Chrome', 'Google Chrome Canary', 'Slack', 'Terminal'];

    test('prefers an exact name, ignoring case', () {
      expect(matchApps(running, 'google chrome'), ['Google Chrome']);
      expect(matchApps(running, 'FINDER'), ['Finder']);
    });

    test('falls back to part of a name', () {
      expect(matchApps(running, 'chrome'), ['Google Chrome', 'Google Chrome Canary']);
      expect(matchApps(running, 'slac'), ['Slack']);
    });

    test('is empty when nothing matches', () {
      expect(matchApps(running, 'safari'), isEmpty);
    });
  });

  group('appleScriptString', () {
    test('quotes and escapes', () {
      expect(appleScriptString('Google Chrome'), '"Google Chrome"');
      expect(appleScriptString(r'say "hi" \ bye'), r'"say \"hi\" \\ bye"');
    });
  });

  group('scripts', () {
    const window = AppWindow('42', 'He said "hi"');
    const chromeTab = AppTab(3, 'Tab', id: '987');
    const safariTab = AppTab(2, 'Say "hi"');

    test('raise and close a window by id', () {
      expect(raiseScript('Google Chrome', window, TabStyle.chromium), contains('set w to window id 42'));
      expect(raiseScript('Google Chrome', window, TabStyle.chromium), isNot(contains('active tab index')));
      expect(closeScript('Google Chrome', window, TabStyle.chromium),
          'tell application "Google Chrome" to close window id 42');
    });

    test('activate the app unless asked not to', () {
      expect(raiseScript('Google Chrome', window, TabStyle.chromium), contains('\n  activate\n'));
      expect(raiseScript('Google Chrome', window, TabStyle.chromium, activate: false), isNot(contains('activate')));
      expect(raiseScript('Google Chrome', window, TabStyle.chromium, activate: false), contains('set index of w to 1'));
    });

    test('find a Chromium tab by its id', () {
      final raise = raiseScript('Google Chrome', window, TabStyle.chromium, tab: chromeTab);
      expect(raise, contains('if (id of tab i of w) as text is "987" then set n to i'));
      expect(raise, contains('set active tab index of w to n'));
      expect(closeScript('Google Chrome', window, TabStyle.chromium, tab: chromeTab), contains('close tab n of w'));
    });

    test('find a Safari tab by position, checking its title', () {
      final close = closeScript('Safari', window, TabStyle.safari, tab: safariTab);
      expect(close, contains('set n to 2'));
      expect(close, contains(r'if name of tab n of w is not "Say \"hi\""'));
      expect(raiseScript('Safari', window, TabStyle.safari, tab: safariTab),
          contains('set current tab of w to tab n of w'));
    });

    test("select a Terminal tab without checking its changing title", () {
      final raise = raiseScript('Terminal', window, TabStyle.terminal, tab: safariTab);
      expect(raise, contains('set selected tab of w to tab n of w'));
      expect(raise, isNot(contains('name of tab n')));
    });

    test('through System Events, check the title before acting', () {
      final script = closeScript('Slack', window, TabStyle.systemEvents);
      expect(script, contains('tell process "Slack"'));
      expect(script, contains(r'if name of w is not "He said \"hi\""'));
    });

    test('refuse an id that is not a number', () {
      expect(() => closeScript('X', const AppWindow('1 to quit', 't'), TabStyle.none), throwsFormatException);
    });

    test('list in the style asked for', () {
      expect(listScript('Google Chrome', TabStyle.chromium), contains('active tab index of w'));
      expect(listScript('Safari', TabStyle.safari), contains('current tab of w'));
      expect(listScript('Terminal', TabStyle.terminal), contains('custom title of t'));
      expect(listScript('Finder', TabStyle.none), isNot(contains('tabs of w')));
      expect(listScript('Slack', TabStyle.systemEvents), contains('tell process "Slack"'));
    });
  });

  group('scriptError', () {
    test('drops the position and error number', () {
      expect(scriptError("37:52: execution error: Slack got an error: Can't get window 1. (-1728)"),
          "Slack got an error: Can't get window 1.");
    });
  });
}
