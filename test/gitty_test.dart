import 'dart:convert';

import 'package:rl_tools/gitty.dart';
import 'package:rl_tools/src/cli/picker.dart';
import 'package:rl_tools/src/cli/util.dart';
import 'package:test/test.dart';

void main() {
  group('parseRequestedPrPage', () {
    String response(List<Map<String, dynamic>> nodes, {bool more = false}) => jsonEncode({
          'data': {
            'search': {
              'pageInfo': {'hasNextPage': more, 'endCursor': more ? 'abc' : null},
              'nodes': nodes,
            }
          }
        });
    Map<String, dynamic> node({int? number = 259, String owner = 'Org-1', String repo = 'Repo', Map<String, dynamic> extra = const {}}) => {
          if (number != null) 'number': number,
          'url': 'https://github.com/$owner/$repo/pull/$number',
          'state': 'OPEN',
          'author': {'login': 'jeff-1440'},
          'repository': {'name': repo, 'owner': {'login': owner}},
          ...extra,
        };

    test('reads the url, repository, number, author and status', () {
      final page = parseRequestedPrPage(response([node(extra: {'reviewDecision': 'CHANGES_REQUESTED'})]));
      final pr = page.prs.single;
      expect(pr.url, 'https://github.com/Org-1/Repo/pull/259');
      expect(pr.owner, 'Org-1');
      expect(pr.repo, 'Repo');
      expect(pr.number, 259);
      expect(pr.author, 'jeff-1440');
      expect(pr.status, 'OPEN (changes requested)');
      expect(pr.key, 'org-1/repo#259');
      expect(page.nextCursor, isNull);
    });

    test('describes drafts like pr-review-check', () {
      expect(parseRequestedPrPage(response([node(extra: {'isDraft': true})])).prs.single.status, 'OPEN (draft)');
    });

    test('returns the cursor when there are more pages', () {
      expect(parseRequestedPrPage(response([node()], more: true)).nextCursor, 'abc');
    });

    test('skips entries without a repository or number', () {
      expect(parseRequestedPrPage(response([node(number: null), node(owner: ''), {}])).prs, isEmpty);
    });

    test('returns nothing without search data', () {
      final page = parseRequestedPrPage('{"errors":[]}');
      expect(page.prs, isEmpty);
      expect(page.nextCursor, isNull);
    });
  });

  group('isReviewRequestedFrom', () {
    Map<String, dynamic> pr(List<Map<String, dynamic>>? requests, {String state = 'OPEN'}) =>
        {'state': state, if (requests != null) 'reviewRequests': requests};

    test('is true when the login is a requested reviewer', () {
      expect(isReviewRequestedFrom(pr([{'login': 'other'}, {'login': 'me'}]), 'me'), isTrue);
    });

    test('matches the login case-insensitively', () {
      expect(isReviewRequestedFrom(pr([{'login': 'Robert-1440'}]), 'robert-1440'), isTrue);
    });

    test('is false when only others are requested', () {
      expect(isReviewRequestedFrom(pr([{'login': 'other'}]), 'me'), isFalse);
    });

    test('ignores team requests', () {
      expect(isReviewRequestedFrom(pr([{'name': 'me', 'slug': 'me'}]), 'me'), isFalse);
    });

    test('is false once the pull request is merged or closed', () {
      expect(isReviewRequestedFrom(pr([{'login': 'me'}], state: 'MERGED'), 'me'), isFalse);
      expect(isReviewRequestedFrom(pr([{'login': 'me'}], state: 'CLOSED'), 'me'), isFalse);
    });

    test('is false without review requests', () {
      expect(isReviewRequestedFrom(pr(null), 'me'), isFalse);
      expect(isReviewRequestedFrom(pr([]), 'me'), isFalse);
    });
  });

  group('parseRemoteUrl', () {
    void expectRepo(String input, String host, String owner, String repo) {
      final parsed = parseRemoteUrl(input);
      expect(parsed, isNotNull, reason: "failed to parse '$input'");
      expect(parsed!.host, host);
      expect(parsed.owner, owner);
      expect(parsed.repo, repo);
    }

    test('parses https urls, with or without .git', () {
      expectRepo('https://github.com/rlibby/rl-tools.git', 'github.com', 'rlibby', 'rl-tools');
      expectRepo('https://github.com/rlibby/rl-tools', 'github.com', 'rlibby', 'rl-tools');
      expectRepo('https://user@github.com/rlibby/rl-tools/', 'github.com', 'rlibby', 'rl-tools');
    });

    test('parses ssh urls, including a port', () {
      expectRepo('ssh://git@github.com/rlibby/rl-tools.git', 'github.com', 'rlibby', 'rl-tools');
      expectRepo('ssh://git@git.example.com:2222/o/r.git', 'git.example.com', 'o', 'r');
    });

    test('parses scp-like urls', () {
      expectRepo('git@github.com:rlibby/rl-tools.git', 'github.com', 'rlibby', 'rl-tools');
      expectRepo('github.com:rlibby/rl-tools', 'github.com', 'rlibby', 'rl-tools');
    });

    test('keeps nested group paths as the owner', () {
      expectRepo('https://gitlab.com/group/sub/repo.git', 'gitlab.com', 'group/sub', 'repo');
    });

    test('rejects urls without an owner and repo', () {
      expect(parseRemoteUrl('https://github.com/rl-tools.git'), isNull);
      expect(parseRemoteUrl('/local/path/repo.git'), isNull);
      expect(parseRemoteUrl('../repo'), isNull);
      expect(parseRemoteUrl('https://github.com/../repo'), isNull);
      expect(parseRemoteUrl(''), isNull);
    });
  });

  group('parsePrRef', () {
    void expectRef(String input, String host, String owner, String repo, int number) {
      final ref = parsePrRef(input);
      expect(ref, isNotNull, reason: "failed to parse '$input'");
      expect(ref!.host, host);
      expect(ref.owner, owner);
      expect(ref.repo, repo);
      expect(ref.number, number);
    }

    test('parses a full https PR url', () {
      expectRef('https://github.com/rlibby/rl-tools/pull/42', 'github.com', 'rlibby', 'rl-tools', 42);
    });

    test('parses urls without a scheme', () {
      expectRef('github.com/rlibby/rl-tools/pull/42', 'github.com', 'rlibby', 'rl-tools', 42);
    });

    test('ignores trailing path, query and fragment', () {
      expectRef('https://github.com/o/r/pull/7/files', 'github.com', 'o', 'r', 7);
      expectRef('https://github.com/o/r/pull/7#issuecomment-1', 'github.com', 'o', 'r', 7);
      expectRef('https://github.com/o/r/pull/7?w=1', 'github.com', 'o', 'r', 7);
    });

    test('parses enterprise hosts', () {
      expectRef('https://git.example.com/o/r/pull/7', 'git.example.com', 'o', 'r', 7);
    });

    test('parses short forms', () {
      expectRef('rlibby/rl-tools#42', 'github.com', 'rlibby', 'rl-tools', 42);
      expectRef('rlibby/rl-tools/pull/42', 'github.com', 'rlibby', 'rl-tools', 42);
    });

    test('trims surrounding whitespace', () {
      expectRef('  https://github.com/o/r/pull/7\n', 'github.com', 'o', 'r', 7);
    });

    test('rejects unrecognized input', () {
      expect(parsePrRef(''), isNull);
      expect(parsePrRef('42'), isNull);
      expect(parsePrRef('https://github.com/o/r'), isNull);
      expect(parsePrRef('https://github.com/o/r/issues/7'), isNull);
      expect(parsePrRef('https://github.com/o/r/pull/abc'), isNull);
    });

    test('ghRepo omits github.com but keeps other hosts', () {
      expect(parsePrRef('https://github.com/o/r/pull/7')!.ghRepo, 'o/r');
      expect(parsePrRef('https://git.example.com/o/r/pull/7')!.ghRepo, 'git.example.com/o/r');
    });

    test('url round-trips', () {
      expect(parsePrRef('o/r#7')!.url, 'https://github.com/o/r/pull/7');
    });
  });

  group('parseLocalBranches', () {
    String line(String head, String name, [String upstream = '', String remote = '', String remoteRef = '', String track = '']) =>
        [head, 'refs/heads/$name', upstream, remote, remoteRef, track].join('\t');

    test('marks the current branch', () {
      final branches = parseLocalBranches([line('*', 'main'), line(' ', 'other')].join('\n'), {});
      expect(branches.map((b) => b.name), ['main', 'other']);
      expect(branches.map((b) => b.current), [true, false]);
    });

    test('reads the upstream', () {
      final b = parseLocalBranches(
          line(' ', 'feature/x', 'refs/remotes/upstream/feat-x', 'upstream', 'refs/heads/feat-x', 'ahead 2'), {}).single;
      expect(b.name, 'feature/x');
      expect(b.remoteRef, 'refs/remotes/upstream/feat-x');
      expect(b.remote, 'upstream/feat-x');
      expect(b.remoteBranch, 'feat-x');
      expect(b.gone, isFalse);
    });

    test('marks a gone upstream', () {
      expect(parseLocalBranches(line(' ', 'x', 'refs/remotes/origin/x', 'origin', 'refs/heads/x', 'gone'), {}).single.gone,
          isTrue);
    });

    test("falls back to origin's branch of the same name", () {
      final b = parseLocalBranches(line(' ', 'x'), {'refs/remotes/origin/x'}).single;
      expect(b.remoteRef, 'refs/remotes/origin/x');
      expect(b.remote, 'origin/x');
    });

    test('has no remote otherwise', () {
      final b = parseLocalBranches(line(' ', 'x'), {'refs/remotes/origin/y'}).single;
      expect(b.remoteRef, '');
      expect(b.remote, '');
    });
  });

  group('pullRequestWebUrl', () {
    test("opens GitHub's compare page for the branch", () {
      expect(pullRequestWebUrl(RemoteRepo('github.com', 'o', 'r'), 'feature/x'),
          'https://github.com/o/r/compare/feature/x?expand=1');
    });
  });

  group('branchPushArgs', () {
    test('pushes to the upstream branch', () {
      const b = LocalBranch('x', remoteRef: 'refs/remotes/up/y', remoteName: 'up', remoteBranch: 'y');
      expect(branchPushArgs(b, 'origin', hasUpstream: true), ['push', 'up', 'refs/heads/x:refs/heads/y']);
    });

    test('creates the remote branch and tracks it when there is none', () {
      expect(branchPushArgs(const LocalBranch('x'), 'origin', hasUpstream: false),
          ['push', '--set-upstream', 'origin', 'refs/heads/x:refs/heads/x']);
    });

    test("tracks origin's same-named branch when there is no upstream", () {
      const b = LocalBranch('x', remoteRef: 'refs/remotes/origin/x', remoteName: 'origin', remoteBranch: 'x');
      expect(branchPushArgs(b, 'origin', hasUpstream: false),
          ['push', '--set-upstream', 'origin', 'refs/heads/x:refs/heads/x']);
    });

    test('recreates a gone upstream branch', () {
      const b = LocalBranch('x', remoteRef: 'refs/remotes/origin/y', remoteName: 'origin', remoteBranch: 'y', gone: true);
      expect(branchPushArgs(b, 'origin', hasUpstream: true),
          ['push', '--set-upstream', 'origin', 'refs/heads/x:refs/heads/y']);
    });
  });

  group('branchWebUrl', () {
    test('keeps slashes and encodes the rest', () {
      expect(branchWebUrl(RemoteRepo('github.com', 'o', 'r'), 'feature/a#b'),
          'https://github.com/o/r/tree/feature/a%23b');
    });
  });

  group('keyForEscapeSequence', () {
    test('names arrows, shifted arrows, Delete and F10', () {
      expect(keyForEscapeSequence('', 'A'.codeUnitAt(0)), 'up');
      expect(keyForEscapeSequence('', 'B'.codeUnitAt(0)), 'down');
      expect(keyForEscapeSequence('1;2', 'A'.codeUnitAt(0)), 'shift-up');
      expect(keyForEscapeSequence('1;2', 'B'.codeUnitAt(0)), 'shift-down');
      expect(keyForEscapeSequence('3', '~'.codeUnitAt(0)), 'delete');
      expect(keyForEscapeSequence('15', '~'.codeUnitAt(0)), 'f5');
      expect(keyForEscapeSequence('21', '~'.codeUnitAt(0)), 'f10');
    });

    test('ignores other sequences', () {
      expect(keyForEscapeSequence('1;5', 'A'.codeUnitAt(0)), isNull);
      expect(keyForEscapeSequence('20', '~'.codeUnitAt(0)), isNull);
      expect(keyForEscapeSequence('', 'C'.codeUnitAt(0)), isNull);
    });
  });

  group('moveListItem', () {
    test('moves an item up and down', () {
      final items = ['a', 'b', 'c'];
      expect(moveListItem(items, 2, -1), 1);
      expect(items, ['a', 'c', 'b']);
      expect(moveListItem(items, 0, 1), 1);
      expect(items, ['c', 'a', 'b']);
    });

    test('does not move past either end', () {
      final items = ['a', 'b'];
      expect(moveListItem(items, 0, -1), 0);
      expect(moveListItem(items, 1, 1), 1);
      expect(items, ['a', 'b']);
    });
  });

  group('parseMergeLocalArgs', () {
    test('reads the new branch and the branches to merge', () {
      final o = parseMergeLocalArgs(['local-branch', 'branch1', 'branch2', 'branch3']);
      expect(o.error, isNull);
      expect(o.newBranch, 'local-branch');
      expect(o.branches, ['branch1', 'branch2', 'branch3']);
      expect(o.message, isNull);
    });

    test('reads -m anywhere', () {
      expect(parseMergeLocalArgs(['-m', 'Combined', 'new', 'a', 'b']).message, 'Combined');
      expect(parseMergeLocalArgs(['new', 'a', 'b', '--message', 'Combined']).message, 'Combined');
    });

    test('needs at least two branches to merge', () {
      expect(parseMergeLocalArgs([]).error, isNotNull);
      expect(parseMergeLocalArgs(['new']).error, isNotNull);
      expect(parseMergeLocalArgs(['new', 'a']).error, contains('At least two'));
    });

    test('rejects a repeated branch, a missing message and unknown options', () {
      expect(parseMergeLocalArgs(['new', 'a', 'b', 'a']).error, contains('more than once'));
      expect(parseMergeLocalArgs(['new', 'a', 'b', '-m']).error, isNotNull);
      expect(parseMergeLocalArgs(['new', 'a', 'b', '-x']).error, contains("'-x'"));
    });

    test('recognizes help', () {
      expect(parseMergeLocalArgs(['new', '-h']).help, isTrue);
    });

    test('with -i, needs neither the new branch nor the branches', () {
      for (final flag in ['-i', '--i']) {
        final o = parseMergeLocalArgs([flag]);
        expect(o.error, isNull);
        expect(o.interactive, isTrue);
        expect(o.newBranch, '');
        expect(o.branches, isEmpty);
      }
      final o = parseMergeLocalArgs(['-i', 'new', 'a']);
      expect(o.error, isNull);
      expect(o.newBranch, 'new');
      expect(o.branches, ['a']);
      expect(parseMergeLocalArgs(['-i', 'new', 'a', 'a']).error, contains('more than once'));
    });

    test('builds the default message', () {
      expect(defaultMergeLocalMessage('branch1', ['branch2', 'branch3']), 'Merge branch2, branch3 into branch1');
    });
  });

  group('parseSquashArgs', () {
    test('joins message words', () {
      final o = parseSquashArgs(['Fix', 'the', 'thing']);
      expect(o.error, isNull);
      expect(o.message, 'Fix the thing');
      expect(o.base, isNull);
      expect(o.force, isFalse);
    });

    test('ignores commit-style -m and -am', () {
      expect(parseSquashArgs(['-m', 'a message']).message, 'a message');
      expect(parseSquashArgs(['-am', 'a message']).message, 'a message');
    });

    test('reads --base in both forms', () {
      expect(parseSquashArgs(['--base', 'develop', 'msg']).base, 'develop');
      expect(parseSquashArgs(['--base=develop', 'msg']).base, 'develop');
    });

    test('reads the force flag', () {
      expect(parseSquashArgs(['-f', 'msg']).force, isTrue);
      expect(parseSquashArgs(['--force', 'msg']).force, isTrue);
    });

    test('reports help without requiring a message', () {
      expect(parseSquashArgs(['-h']).help, isTrue);
      expect(parseSquashArgs(['--help']).help, isTrue);
      expect(parseSquashArgs(['--help']).error, isNull);
    });

    test('requires a message', () {
      expect(parseSquashArgs([]).error, isNotNull);
      expect(parseSquashArgs(['--base', 'main']).error, isNotNull);
    });

    test('rejects a --base without a value and unknown options', () {
      expect(parseSquashArgs(['msg', '--base']).error, isNotNull);
      expect(parseSquashArgs(['--base=', 'msg']).error, isNotNull);
      expect(parseSquashArgs(['--bogus', 'msg']).error, contains('--bogus'));
    });
  });
  group('ignored repos', () {
    test('round-trips through the yaml file', () {
      final repos = ['1440-Messaging/ss-webhooks', 'octo.org/repo_name.js'];
      expect(parseIgnoredRepos(ignoredReposToYaml(repos)), repos);
    });

    test('an empty list round-trips', () {
      expect(parseIgnoredRepos(ignoredReposToYaml([])), isEmpty);
    });

    test('accepts a bare list and an empty file', () {
      expect(parseIgnoredRepos('- a/b\n- c/d\n'), ['a/b', 'c/d']);
      expect(parseIgnoredRepos(''), isEmpty);
    });

    test('drops blanks and case-insensitive duplicates', () {
      expect(parseIgnoredRepos('repos:\n  - Org/Repo\n  - ""\n  - org/repo\n  - x/y\n'), ['Org/Repo', 'x/y']);
    });

    test('keys ignore case', () {
      expect(ignoredRepoKey(ignoredRepoName('Org', 'Repo')), ignoredRepoKey('org/REPO'));
    });
  });
  group('parsePrsByBranch', () {
    String pr(int n, String branch, {bool fork = false}) =>
        '{"number":$n,"url":"https://github.com/Org/Repo/pull/$n","headRefName":"$branch","isCrossRepository":$fork}';

    test('maps branches to their pull requests', () {
      final prs = parsePrsByBranch('[${pr(5, 'feature/x')},${pr(7, 'fix')}]');
      expect(prs.keys, unorderedEquals(['feature/x', 'fix']));
      expect(prs['feature/x']!.number, 5);
      expect(prs['feature/x']!.key, 'org/repo#5');
    });

    test('prefers a pull request from the repository over a fork', () {
      expect(parsePrsByBranch('[${pr(3, 'main', fork: true)},${pr(9, 'main')}]')['main']!.number, 9);
      expect(parsePrsByBranch('[${pr(9, 'main')},${pr(3, 'main', fork: true)}]')['main']!.number, 9);
    });

    test('otherwise prefers the lowest number', () {
      expect(parsePrsByBranch('[${pr(9, 'b')},${pr(4, 'b')}]')['b']!.number, 4);
    });

    test('with newest, prefers the highest number', () {
      expect(parsePrsByBranch('[${pr(4, 'b')},${pr(9, 'b')}]', newest: true)['b']!.number, 9);
    });

    test('reads the head commit and base branch', () {
      final json = '[{"number":1,"url":"https://github.com/o/r/pull/1","headRefName":"b","headRefOid":"abc",'
          '"baseRefName":"develop"}]';
      expect(parsePrsByBranch(json)['b']!.headOid, 'abc');
      expect(parsePrsByBranch(json)['b']!.base, 'develop');
      expect(parsePrsByBranch('[${pr(2, 'c')}]')['c']!.headOid, '');
      expect(parsePrsByBranch('[${pr(2, 'c')}]')['c']!.base, '');
    });

    test('filters by state and describes the status', () {
      const json = '['
          '{"number":1,"url":"https://github.com/o/r/pull/1","headRefName":"b","state":"MERGED"},'
          '{"number":2,"url":"https://github.com/o/r/pull/2","headRefName":"b","state":"OPEN",'
          '"reviewDecision":"APPROVED"},'
          '{"number":3,"url":"https://github.com/o/r/pull/3","headRefName":"c","state":"OPEN","isDraft":true}]';
      expect(parsePrsByBranch(json, state: 'MERGED')['b']!.number, 1);
      expect(parsePrsByBranch(json, state: 'MERGED')['b']!.status, 'MERGED');
      expect(parsePrsByBranch(json, state: 'OPEN')['b']!.status, 'OPEN (approved)');
      expect(parsePrsByBranch(json, state: 'OPEN')['c']!.status, 'OPEN (draft)');
      expect(parsePrsByBranch(json, state: 'CLOSED'), isEmpty);
    });

    test('skips malformed entries', () {
      expect(parsePrsByBranch('[{"number":1},{"number":"x","url":"u","headRefName":"b"}]'), isEmpty);
      expect(parsePrsByBranch('{}'), isEmpty);
    });
  });
  group('terminalLink', () {
    test('wraps the text in an OSC 8 hyperlink', () {
      expect(terminalLink('https://x/1', '#1'), '\x1b]8;;https://x/1\x1b\\#1\x1b]8;;\x1b\\');
    });

    test('takes only the text\'s width', () {
      expect(visibleLength(terminalLink('https://x/1', '#1')), 2);
      expect(visibleLength('\x1b[33m#1\x1b[0m'), 2);
    });

    test('keeps table columns aligned', () {
      final table = (TableBuilder()
            ..addColumn('pr', displayName: 'PR')
            ..addColumn('status', displayName: 'Status')
            ..addRow({'pr': terminalLink('https://x/58', '#58'), 'status': 'OPEN'})
            ..addRow({'pr': '', 'status': 'none'}))
          .build()
          .split('\n')
          .map(visibleLength)
          .where((n) => n > 0)
          .toSet();
      expect(table, hasLength(1));
    });
  });
  group('todayTagName', () {
    test('pads the month and day', () {
      expect(todayTagName(DateTime(2026, 3, 7)), 'v2026-03-07');
      expect(todayTagName(DateTime(2026, 12, 10)), 'v2026-12-10');
    });
  });

  group('parseRemoteTags', () {
    test('reads lightweight tags', () {
      expect(parseRemoteTags('abc\trefs/tags/v1\ndef\trefs/tags/v2\n'), {'v1': 'abc', 'v2': 'def'});
    });

    test('uses the commit an annotated tag points to', () {
      expect(parseRemoteTags('tagobj\trefs/tags/v1\ncommit1\trefs/tags/v1^{}\n'), {'v1': 'commit1'});
      expect(parseRemoteTags('commit1\trefs/tags/v1^{}\ntagobj\trefs/tags/v1\n'), {'v1': 'commit1'});
    });

    test('is empty for no tags', () {
      expect(parseRemoteTags(''), isEmpty);
    });
  });

  group('versionTagsOn', () {
    test('finds only version tags on the commit', () {
      final tags = {'v2026-12-10': 'a', 'v1.0': 'a', 'very-old': 'a', 'release': 'a', 'v2': 'b'};
      expect(versionTagsOn(tags, 'a'), ['v1.0', 'v2026-12-10']);
      expect(versionTagsOn(tags, 'c'), isEmpty);
    });
  });
  group('parseTagsByCommit', () {
    test('groups tags by commit, using an annotated tag\'s commit', () {
      final tags = parseTagsByCommit('v2\tc1\t\nv1\ttagobj\tc1\nother\tc2\t\n');
      expect(tags, {
        'c1': ['v1', 'v2'],
        'c2': ['other'],
      });
    });

    test('is empty for no tags', () {
      expect(parseTagsByCommit(''), isEmpty);
    });
  });
}
