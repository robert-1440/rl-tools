import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:rl_tools/src/cli/util.dart';
import 'package:yaml/yaml.dart';

class Project {
  final String path;
  final List<String> allowlist;

  Project(this.path, this.allowlist);

  factory Project.fromMap(dynamic map) {
    final allowlist = map['allowlist'];
    return Project(
      map['path'] as String,
      allowlist != null ? List<String>.from(allowlist) : <String>[],
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'path': path,
      'allowlist': allowlist,
    };
  }
}

class GitStatus {
  final String path;
  final String status;
  final bool isStaged;
  final bool isModified;
  final bool isUntracked;

  GitStatus(this.path, this.status, this.isStaged, this.isModified, this.isUntracked);
}

class GittyConfig {
  final List<Project> projects;

  GittyConfig(this.projects);

  factory GittyConfig.fromYaml(String yamlContent) {
    final doc = loadYaml(yamlContent);
    if (doc == null || doc['projects'] == null) {
      return GittyConfig([]);
    }
    final projectsList = doc['projects'] as List;
    final projects = projectsList.map((p) => Project.fromMap(p)).toList();
    return GittyConfig(projects);
  }

  String toYaml() {
    final data = {
      'projects': projects.map((p) => p.toMap()).toList(),
    };
    return _mapToYamlString(data);
  }

  Project? findProjectByPath(String path) {
    for (var project in projects) {
      var expandedPath = project.path.replaceFirst('~', Platform.environment['HOME'] ?? '');
      if (path == expandedPath) {
        return project;
      }
    }
    return null;
  }

  void addProject(Project project) {
    projects.add(project);
  }

  void removeProject(String path) {
    projects.removeWhere((p) => p.path == path);
  }

  String _mapToYamlString(Map<String, dynamic> map) {
    final buffer = StringBuffer();
    _writeMapToBuffer(buffer, map, 0);
    return buffer.toString();
  }

  void _writeMapToBuffer(StringBuffer buffer, dynamic value, int indent) {
    final indentStr = '  ' * indent;

    if (value is Map) {
      for (var entry in value.entries) {
        buffer.writeln('$indentStr${entry.key}:');
        _writeMapToBuffer(buffer, entry.value, indent + 1);
      }
    } else if (value is List) {
      for (var item in value) {
        buffer.write('$indentStr- ');
        if (item is Map) {
          buffer.writeln();
          _writeMapToBuffer(buffer, item, indent + 1);
        } else {
          buffer.writeln(item);
        }
      }
    } else {
      buffer.writeln('$indentStr$value');
    }
  }
}

GittyConfig _loadConfig() {
  final configPath = '${getHomePath()}/.gitty/profiles.yaml';
  final configFile = File(configPath);

  if (!configFile.existsSync()) {
    configFile.parent.createSync(recursive: true);
    final emptyConfig = GittyConfig([]);
    _saveConfig(emptyConfig);
    return emptyConfig;
  }

  return GittyConfig.fromYaml(configFile.readAsStringSync());
}

void _saveConfig(GittyConfig config) {
  final configPath = '${Platform.environment['HOME']}/.gitty/profiles.yaml';
  final configFile = File(configPath);
  configFile.writeAsStringSync(config.toYaml());
}

void _showAddProjectUsage(String currentDir) {
  final projectPath = currentDir.replaceFirst(getHomePath(), '~');
  print("\x1b[31mError: Current directory is not a tracked project\x1b[0m");
  print("To add this directory as a project, run:");
  print("  \x1b[32mgitty projects add\x1b[0m");
  print("(This will add project: $projectPath)");
}

List<GitStatus> _getGitStatus() {
  final result = Process.runSync('git', ['status', '--porcelain']);
  if (result.exitCode != 0) {
    print("\x1b[31mError: Not a git repository or git command failed\x1b[0m");
    exit(1);
  }

  final lines = result.stdout.toString().split('\n');
  final statuses = <GitStatus>[];

  for (var line in lines) {
    if (line.trim().isEmpty) continue;

    final statusChars = line.substring(0, 2);
    final filePath = line.substring(3);

    final isStaged = statusChars[0] != ' ' && statusChars[0] != '?';
    final isModified = statusChars[1] != ' ';
    final isUntracked = statusChars == '??';

    statuses.add(GitStatus(filePath, statusChars, isStaged, isModified, isUntracked));
  }

  return statuses;
}

void _analyzeAndReport(List<GitStatus> gitStatus, Project project, bool apply, GittyConfig config) {
  final allowedFiles = Set<String>.from(project.allowlist);
  final toStage = <String>[];
  final toUnstage = <String>[];
  final properlyStaged = <String>[];
  final unknownFiles = <String>[];
  final unknownUntracked = <String>[];

  for (var status in gitStatus) {
    final isAllowed = allowedFiles.contains(status.path);

    if (isAllowed) {
      // For allowed files
      if (status.isStaged && !status.isModified) {
        // File is staged and has no additional changes - properly staged
        properlyStaged.add(status.path);
      } else if (status.isModified) {
        // File has unstaged changes (may or may not also be staged)
        toStage.add(status.path);
      } else if (status.isUntracked) {
        // Untracked file that's in allowlist should be staged
        toStage.add(status.path);
      }
    } else {
      // For files NOT in allowlist
      if (status.isStaged) {
        // Unknown file that's staged should be unstaged
        toUnstage.add(status.path);
      } else if (status.isModified || status.isUntracked) {
        // Unknown file with changes or untracked
        if (status.isUntracked) {
          unknownUntracked.add(status.path);
        } else {
          unknownFiles.add(status.path);
        }
      }
    }
  }

  // Report results
  if (properlyStaged.isNotEmpty) {
    print("\x1b[32mProperly staged files:\x1b[0m");
    for (var file in properlyStaged) {
      print("  \x1b[32m✓ $file\x1b[0m");
    }
    print("");
  }

  if (toStage.isNotEmpty) {
    print("\x1b[31mFiles that need staging:\x1b[0m");
    for (var file in toStage) {
      print("  \x1b[31m+ $file\x1b[0m");
    }
    print("");

    if (apply) {
      for (var file in toStage) {
        Process.runSync('git', ['add', file]);
      }
      print("\x1b[32mStaged ${toStage.length} files\x1b[0m");
    }
  }

  if (toUnstage.isNotEmpty) {
    print("\x1b[31mUnknown files that are staged (should be unstaged):\x1b[0m");
    for (var file in toUnstage) {
      print("  \x1b[31m- $file\x1b[0m");
    }
    print("");

    if (apply) {
      for (var file in toUnstage) {
        Process.runSync('git', ['restore', '--staged', file]);
      }
      print("\x1b[32mUnstaged ${toUnstage.length} files\x1b[0m");
    }
  }

  // Show unknown files that have changes but aren't in allowlist
  if (unknownFiles.isNotEmpty) {
    print("\x1b[33mUnknown modified files (not in allowlist):\x1b[0m");
    for (var file in unknownFiles) {
      print("  \x1b[33m? $file\x1b[0m");
    }
    print("");
  }

  // Show unknown untracked files
  if (unknownUntracked.isNotEmpty) {
    print("\x1b[33mUnknown untracked files (not in allowlist):\x1b[0m");
    for (var file in unknownUntracked) {
      print("  \x1b[33m? $file\x1b[0m");
    }
    print("");
  }
}

void _stageCommand(bool apply, List<String> args) {
  final currentDir = Directory.current.path;
  final config = _loadConfig();
  final project = config.findProjectByPath(currentDir);

  if (project == null) {
    _showAddProjectUsage(currentDir);
    exit(1);
  }

  final gitStatus = _getGitStatus();
  _analyzeAndReport(gitStatus, project, apply, config);
}

void _addCommand(List<String> args) {
  if (args.isEmpty) {
    print("\x1b[31mError: Please specify one or more files to add\x1b[0m");
    print("Usage: gitty add <file1> [file2] [file3] ...");
    exit(1);
  }

  final currentDir = Directory.current.path;
  final config = _loadConfig();
  final project = config.findProjectByPath(currentDir);

  if (project == null) {
    print("\x1b[31mError: Current directory is not a tracked project\x1b[0m");
    exit(1);
  }

  final added = <String>[];
  final skipped = <String>[];

  for (final file in args) {
    if (!project.allowlist.contains(file)) {
      project.allowlist.add(file);
      added.add(file);
    } else {
      skipped.add(file);
    }
  }

  if (added.isNotEmpty) {
    _saveConfig(config);
    if (added.length == 1) {
      print("\x1b[32mAdded ${added[0]} to allowlist for project ${project.path}\x1b[0m");
    } else {
      print("\x1b[32mAdded ${added.length} files to allowlist for project ${project.path}:\x1b[0m");
      for (final file in added) {
        print("  \x1b[32m+ $file\x1b[0m");
      }
    }
  }

  if (skipped.isNotEmpty) {
    if (skipped.length == 1) {
      print("File ${skipped[0]} is already in the allowlist");
    } else {
      print("${skipped.length} files were already in the allowlist:");
      for (final file in skipped) {
        print("  \x1b[33m✓ $file\x1b[0m");
      }
    }
  }
}

void _rmCommand(List<String> args) {
  if (args.isEmpty) {
    print("\x1b[31mError: Please specify one or more files to remove\x1b[0m");
    print("Usage: gitty rm <file1> [file2] [file3] ...");
    exit(1);
  }

  final currentDir = Directory.current.path;
  final config = _loadConfig();
  final project = config.findProjectByPath(currentDir);

  if (project == null) {
    print("\x1b[31mError: Current directory is not a tracked project\x1b[0m");
    exit(1);
  }

  final removed = <String>[];
  final notFound = <String>[];

  for (final file in args) {
    if (project.allowlist.remove(file)) {
      removed.add(file);
    } else {
      notFound.add(file);
    }
  }

  if (removed.isNotEmpty) {
    _saveConfig(config);
    if (removed.length == 1) {
      print("\x1b[32mRemoved ${removed[0]} from allowlist for project ${project.path}\x1b[0m");
    } else {
      print("\x1b[32mRemoved ${removed.length} files from allowlist for project ${project.path}:\x1b[0m");
      for (final file in removed) {
        print("  \x1b[32m- $file\x1b[0m");
      }
    }
  }

  if (notFound.isNotEmpty) {
    if (notFound.length == 1) {
      print("File ${notFound[0]} was not in the allowlist");
    } else {
      print("${notFound.length} files were not in the allowlist:");
      for (final file in notFound) {
        print("  \x1b[33m? $file\x1b[0m");
      }
    }
  }
}

// Options that can be used with 'git commit' that we want to ignore when parsing the commit message
final List<String> _commitOptions = ['-am', '-m'];

void _removeOptions(List<String> args) {
  for (var option in _commitOptions) {
    var index = args.indexOf(option);
    if (index > -1) {
      args.removeAt(index);
    }
  }
}

void _commitCommand(List<String> args) {
  _removeOptions(args);
  if (args.isEmpty) {
    print("\x1b[31mError: Please specify a commit message\x1b[0m");
    print("Usage: gitty commit <message>");
    exit(1);
  }

  final commitMessage = args.join(' ');
  final currentDir = Directory.current.path;
  final config = _loadConfig();
  final project = config.findProjectByPath(currentDir);

  if (project == null) {
    _showAddProjectUsage(currentDir);
    exit(1);
  }

  // Get git status to check for staged and unstaged changes
  final gitStatus = _getGitStatus();
  final allowedFiles = Set<String>.from(project.allowlist);

  bool hasStagedChanges = false;
  final unstagedTrackedFiles = <String>[];

  for (var status in gitStatus) {
    if (status.isStaged) {
      hasStagedChanges = true;
    }

    // Check for unstaged changes in tracked (allowed) files
    if (allowedFiles.contains(status.path) && status.isModified && !status.isUntracked) {
      unstagedTrackedFiles.add(status.path);
    }
  }

  if (!hasStagedChanges) {
    print("\x1b[31mError: No staged changes to commit\x1b[0m");
    print("Use 'gitty stage --apply' to stage allowed files first");
    exit(1);
  }

  if (unstagedTrackedFiles.isNotEmpty) {
    print("\x1b[31mError: There are unstaged changes in tracked files:\x1b[0m");
    for (var file in unstagedTrackedFiles) {
      print("  \x1b[31m• $file\x1b[0m");
    }
    print("Use 'gitty stage' to stage these changes first");
    exit(2);
  }

  // All checks passed, perform the commit
  final result = Process.runSync('git', ['commit', '-m', commitMessage]);
  if (result.exitCode != 0) {
    print("\x1b[31mError: Git commit failed\x1b[0m");
    print(result.stderr);
    exit(1);
  }

  print("\x1b[32mCommit successful!\x1b[0m");
  print(result.stdout);
}

/// The tag tag-today puts on a commit made on [date]: vYYYY-MM-DD.
String todayTagName(DateTime date) =>
    "v${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}";

/// The commit each tag is on according to `git ls-remote --tags` output:
/// for an annotated tag, the commit it points to (its `^{}` line).
Map<String, String> parseRemoteTags(String output) {
  const prefix = 'refs/tags/';
  final tags = <String, String>{};
  final peeled = <String>{};
  for (final line in output.split('\n')) {
    final fields = line.trim().split(RegExp(r'\s+'));
    if (fields.length != 2 || !fields[1].startsWith(prefix)) continue;
    var name = fields[1].substring(prefix.length);
    if (name.endsWith('^{}')) {
      name = name.substring(0, name.length - 3);
      tags[name] = fields[0];
      peeled.add(name);
    } else if (!peeled.contains(name)) {
      tags[name] = fields[0];
    }
  }
  return tags;
}

/// The `git for-each-ref refs/tags` format [parseTagsByCommit] reads: the
/// tag's name, the object it points to, and for an annotated tag, its commit.
const tagRefFormat = '%(refname:lstrip=2)%09%(objectname)%09%(*objectname)';

/// The tags on each commit, sorted by name, from `git for-each-ref refs/tags
/// --format=<tagRefFormat>` output.
Map<String, List<String>> parseTagsByCommit(String output) {
  final byCommit = <String, List<String>>{};
  for (final line in output.split('\n')) {
    final fields = line.split('\t');
    if (fields.length < 2 || fields[0].isEmpty) continue;
    final commit = fields.length > 2 && fields[2].isNotEmpty ? fields[2] : fields[1];
    byCommit.putIfAbsent(commit, () => []).add(fields[0]);
  }
  for (final tags in byCommit.values) {
    tags.sort();
  }
  return byCommit;
}

/// True for version tags like v1.2 or v2026-12-10: a v followed by a digit.
bool isVersionTag(String tag) => RegExp(r'^v\d').hasMatch(tag);

/// The version tags (see [isVersionTag]) in [tags] that are on [commit],
/// sorted.
List<String> versionTagsOn(Map<String, String> tags, String commit) =>
    [for (final e in tags.entries) if (e.value == commit && isVersionTag(e.key)) e.key]..sort();

/// The branch tag-today (and t in `branches`) tags, and that `branches`
/// won't delete or open pull requests from.
const _tagBranch = 'main';

void tagTodayCommand(List<String> args) {
  if (args.isNotEmpty) {
    print("\x1b[31mError: tag-today command does not take any arguments\x1b[0m");
    print("Usage: gitty tag-today");
    exit(1);
  }
  // Ensure the current branch is main
  String s = _executeGit(['branch', '--show-current']).trim();
  if (s != _tagBranch) {
    print("\x1b[31mError: You must be on the '$_tagBranch' branch to use tag-today\x1b[0m");
    exit(1);
  }

  final tagName = todayTagName(DateTime.now());
  print("Creating/updating tag '$tagName' to current commit...");
  _executeGit(['tag', '-f', tagName]);
  _executeGit(['push', '-f', 'origin', tagName]);
  print("\x1b[32mTag '$tagName' created/updated to current commit\x1b[0m");
}

void snapshotCommand(List<String> args) {
  if (args.isNotEmpty) {
    print("\x1b[31mError: snapshot command does not take any arguments\x1b[0m");
    print("Usage: gitty snapshot");
    exit(1);
  }

  final currentBranch = _executeGit(['branch', '--show-current']).trim();
  if (currentBranch.isEmpty) {
    print("\x1b[31mError: Not on any branch (detached HEAD)\x1b[0m");
    exit(1);
  }

  final currentSha = _executeGit(['rev-parse', 'HEAD']).trim();

  final date = DateTime.now();
  final datePart = "${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}";
  final baseName = "snapshots/$datePart";
  var branchName = baseName;

  var suffix = 0;
  while (true) {
    final result = Process.runSync('git', ['rev-parse', '--verify', branchName]);
    if (result.exitCode != 0) {
      break;
    }
    final existingSha = result.stdout.toString().trim();
    if (existingSha == currentSha) {
      print("Snapshot branch '$branchName' already exists at the same commit");
      return;
    }
    suffix++;
    branchName = "${baseName}_$suffix";
  }

  _executeGit(['checkout', '-b', branchName]);
  _executeGit(['push', '-u', 'origin', branchName]);
  _executeGit(['checkout', currentBranch]);

  print("\x1b[32mSnapshot branch '$branchName' created and pushed to origin\x1b[0m");
}


void _moveTagCommand(List<String> args) {
  if (args.length != 1) {
    print("\x1b[31mError: Please specify the tag name to move\x1b[0m");
    print("Usage: gitty move-tag <tag-name>");
    exit(1);
  }

  final tagName = args[0];
  _executeGit(['tag', '-d', tagName]);
  _executeGit(['push', 'origin', ':refs/tags/$tagName']);
  _executeGit(['tag', tagName]);
  _executeGit(['push', 'origin', tagName]);

  print("\x1b[32mTag '$tagName' moved to current commit\x1b[0m");
}

String _executeGit(List<String> args) {
  final result = Process.runSync('git', args, stdoutEncoding: utf8);
  if (result.exitCode != 0) {
    print("\x1b[31mError: Git command failed\x1b[0m");
    print(result.stderr);
    exit(1);
  }
  return result.stdout.toString();
}

void _projectsCommand(List<String> args) {
  if (args.isEmpty) {
    print("Usage: gitty projects <action>");
    print("");
    print("Actions:");
    print("  add     Add current directory as a project");
    print("  list    List all configured projects");
    print("  get     Show allowlist for current project");
    print("  rm [-f] Remove current project from tracking");
    return;
  }

  final action = args[0];
  final config = _loadConfig();

  switch (action) {
    case 'add':
      _projectsAddCommand(config);
      break;
    case 'list':
      _projectsListCommand(config);
      break;
    case 'get':
      _projectsGetCommand(config);
      break;
    case 'rm':
      _projectsRmCommand(config, args.skip(1).toList());
      break;
    default:
      print("\x1b[31mError: Unknown projects action '$action'\x1b[0m");
      print("Use: add, list, get, or rm");
      exit(1);
  }
}

void _projectsAddCommand(GittyConfig config) {
  final currentDir = Directory.current.path;
  final existingProject = config.findProjectByPath(currentDir);

  if (existingProject != null) {
    print("Current directory is already tracked as project: ${existingProject.path}");
    return;
  }

  final projectPath = currentDir.replaceFirst(getHomePath(), '~');
  final project = Project(projectPath, []);
  config.addProject(project);
  _saveConfig(config);
  print("\x1b[32mProject added for path: $projectPath\x1b[0m");
}

void _projectsListCommand(GittyConfig config) {
  if (config.projects.isEmpty) {
    print("No projects configured");
    return;
  }

  print("Configured projects:");
  for (var project in config.projects) {
    print("  \x1b[32m${project.path}\x1b[0m");
    print("    Files: ${project.allowlist.length} allowed");
    print("");
  }
}

void _projectsGetCommand(GittyConfig config) {
  final currentDir = Directory.current.path;
  final project = config.findProjectByPath(currentDir);

  if (project == null) {
    print("\x1b[31mError: Current directory is not a tracked project\x1b[0m");
    print("Use 'gitty projects add' to add it");
    exit(1);
  }

  print("Project: \x1b[32m${project.path}\x1b[0m");
  print("Allowlist:");

  if (project.allowlist.isEmpty) {
    print("  \x1b[33m(no files in allowlist)\x1b[0m");
  } else {
    for (var file in project.allowlist) {
      print("  \x1b[32m✓ $file\x1b[0m");
    }
  }
}

void _projectsRmCommand(GittyConfig config, List<String> args) {
  final currentDir = Directory.current.path;
  final project = config.findProjectByPath(currentDir);

  if (project == null) {
    print("\x1b[31mError: Current directory is not a tracked project\x1b[0m");
    exit(1);
  }

  final forceRemoval = args.contains('-f');

  if (!forceRemoval) {
    final confirmed = promptYes("Remove project ${project.path} from tracking");
    if (!confirmed) {
      print("Project removal cancelled");
      return;
    }
  }

  config.removeProject(project.path);
  _saveConfig(config);
  print("\x1b[32mRemoved project ${project.path} from tracking\x1b[0m");
}

/// A reference to a pull request on a GitHub (or GitHub Enterprise) host.
class PrRef {
  final String host;
  final String owner;
  final String repo;
  final int number;

  PrRef(this.host, this.owner, this.repo, this.number);

  /// The value to pass to gh's `-R` flag: `[HOST/]OWNER/REPO`.
  String get ghRepo => host == 'github.com' ? '$owner/$repo' : '$host/$owner/$repo';

  String get url => 'https://$host/$owner/$repo/pull/$number';

  @override
  String toString() => '$ghRepo#$number';
}

final RegExp _prUrlPattern = RegExp(
  r'^(?:https?://)?(?:www\.)?([A-Za-z0-9.-]+\.[A-Za-z]{2,})/'
  r'([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/pull/(\d+)(?:[/?#].*)?$',
);

final RegExp _shortPattern = RegExp(
  r'^([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)(?:#|/pull/)(\d+)$',
);

/// Parses a pull request reference. Accepts a full PR URL
/// (`https://github.com/owner/repo/pull/123`, with or without scheme and with
/// trailing path/query/fragment), or the short forms `owner/repo#123` and
/// `owner/repo/pull/123`. Returns null if the text is not recognized.
PrRef? parsePrRef(String text) {
  final input = text.trim();
  if (input.isEmpty) {
    return null;
  }

  var match = _prUrlPattern.firstMatch(input);
  if (match != null) {
    return PrRef(match.group(1)!, match.group(2)!, match.group(3)!, int.parse(match.group(4)!));
  }

  match = _shortPattern.firstMatch(input);
  if (match != null) {
    return PrRef('github.com', match.group(1)!, match.group(2)!, int.parse(match.group(3)!));
  }

  return null;
}

ProcessResult _runGh(List<String> args, {String? workingDirectory}) {
  try {
    return Process.runSync('gh', args, workingDirectory: workingDirectory, stdoutEncoding: utf8, stderrEncoding: utf8);
  } on ProcessException catch (e) {
    print("\x1b[31mError: Unable to run 'gh': ${e.message}\x1b[0m");
    print("The GitHub CLI is required. See https://cli.github.com/");
    exit(1);
  }
}

/// Runs gh, forwarding its output, and exits on failure. [onFailure] runs
/// before exiting, giving the caller a chance to clean up.
void _execGh(List<String> args, String failureMessage, {String? workingDirectory, void Function()? onFailure}) {
  final result = _runGh(args, workingDirectory: workingDirectory);
  final out = result.stdout.toString().trim();
  final err = result.stderr.toString().trim();
  if (out.isNotEmpty) {
    print(out);
  }
  if (result.exitCode != 0) {
    print("\x1b[31m$failureMessage\x1b[0m");
    if (err.isNotEmpty) {
      print(err);
    }
    onFailure?.call();
    exit(1);
  }
  if (err.isNotEmpty) {
    print(err);
  }
}

bool _isEmptyDir(Directory dir) => dir.listSync().isEmpty;

String _joinPath(List<String> parts) => parts.where((p) => p.isNotEmpty).join(separatorChar);

/// Creates [dir] and any missing parents, returning the directories that were
/// actually created, outermost first, so they can be removed again on failure.
List<Directory> _createDirTracked(Directory dir) {
  final created = <Directory>[];
  for (var d = dir; !d.existsSync(); d = d.parent) {
    created.insert(0, d);
    if (d.parent.path == d.path) break;
  }
  dir.createSync(recursive: true);
  return created;
}

/// Removes directories created by [_createDirTracked], innermost first, but
/// only while they are still empty.
void _removeIfEmpty(List<Directory> dirs) {
  for (final dir in dirs.reversed) {
    if (!dir.existsSync() || !_isEmptyDir(dir)) return;
    dir.deleteSync();
  }
}

Future<void> _clonePrCommand(List<String> args) async {
  final positional = <String>[];
  var launchClaude = false;
  String? baseDirOption;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '-h' || arg == '--help') {
      _printClonePrUsage();
      return;
    }
    if (arg == '--claude') {
      launchClaude = true;
      continue;
    }
    if (arg == '--dir') {
      if (i + 1 >= args.length || args[i + 1].isEmpty) {
        print("\x1b[31mError: --dir requires a directory\x1b[0m");
        _printClonePrUsage();
        exit(1);
      }
      baseDirOption = args[++i];
      continue;
    }
    if (arg.startsWith('--dir=')) {
      baseDirOption = arg.substring('--dir='.length);
      if (baseDirOption.isEmpty) {
        print("\x1b[31mError: --dir requires a directory\x1b[0m");
        _printClonePrUsage();
        exit(1);
      }
      continue;
    }
    if (arg.startsWith('-')) {
      print("\x1b[31mError: Unknown option '$arg'\x1b[0m");
      _printClonePrUsage();
      exit(1);
    }
    positional.add(arg);
  }

  if (positional.isEmpty) {
    print("\x1b[31mError: Please specify a pull request URL\x1b[0m");
    _printClonePrUsage();
    exit(1);
  }
  if (positional.length > 1) {
    print("\x1b[31mError: Too many arguments (use --dir to choose the base directory)\x1b[0m");
    _printClonePrUsage();
    exit(1);
  }

  final ref = parsePrRef(positional[0]);
  if (ref == null) {
    print("\x1b[31mError: '${positional[0]}' is not a recognized pull request reference\x1b[0m");
    print("Expected something like https://github.com/owner/repo/pull/123 or owner/repo#123");
    exit(1);
  }

  // Look up the PR first: it fails fast on a bad reference or missing auth,
  // and the author decides where the clone goes.
  final view = _runGh([
    'pr',
    'view',
    '${ref.number}',
    '-R',
    ref.ghRepo,
    '--json',
    'number,title,state,headRefName,baseRefName,isCrossRepository,author,url',
  ]);
  if (view.exitCode != 0) {
    print("\x1b[31mError: Unable to read pull request ${ref.url}\x1b[0m");
    final err = view.stderr.toString().trim();
    if (err.isNotEmpty) {
      print(err);
    }
    exit(1);
  }

  final pr = jsonDecode(view.stdout.toString()) as Map<String, dynamic>;
  final title = pr['title'] as String? ?? '';
  final state = pr['state'] as String? ?? '';
  final headRef = pr['headRefName'] as String? ?? '';
  final baseRef = pr['baseRefName'] as String? ?? '';
  final author = (pr['author'] as Map<String, dynamic>?)?['login'] as String? ?? '';

  print("Pull request \x1b[32m${ref.ghRepo}#${ref.number}\x1b[0m: $title");
  showMap({
    'Author': author,
    'State': state,
    'Branch': headRef,
    'Base': baseRef,
    'Fork': pr['isCrossRepository'] == true ? 'yes' : 'no',
  }, separator: ':');

  if (state != 'OPEN') {
    print("\x1b[33mNote: pull request is $state\x1b[0m");
  }

  // Lay the clone out as <base>/<owner>/PR-<number>/<repo>, where the base
  // defaults to ~/review-repos/<author>.
  if (baseDirOption == null && !RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(author)) {
    print("\x1b[31mError: Unable to determine the pull request's author; use --dir to choose the base directory\x1b[0m");
    exit(1);
  }
  final baseDir = checkHomeInPath(baseDirOption ?? '~/review-repos/$author');
  final prDir = _joinPath([baseDir, ref.owner, 'PR-${ref.number}']);
  final targetDir = _joinPath([prDir, ref.repo]);

  if (File(targetDir).existsSync()) {
    print("\x1b[31mError: '$targetDir' already exists and is not a directory\x1b[0m");
    exit(1);
  }
  final dir = Directory(targetDir);
  if (dir.existsSync() && !_isEmptyDir(dir)) {
    print("\x1b[31mError: Directory '$targetDir' already exists and is not empty\x1b[0m");
    exit(1);
  }

  final created = _createDirTracked(Directory(prDir));
  void cleanup() => _removeIfEmpty(created);

  print("Cloning ${ref.ghRepo} into '$targetDir'...");
  _execGh(['repo', 'clone', ref.ghRepo, targetDir], 'Error: Clone failed', onFailure: cleanup);

  print("Checking out pull request ${ref.number}...");
  // 'gh pr checkout' creates the local branch and, for fork PRs, wires up the
  // remote/refspec needed to track it.
  _execGh(['pr', 'checkout', '${ref.number}'], 'Error: Checkout failed', workingDirectory: targetDir);

  final branch = Process.runSync('git', ['branch', '--show-current'],
          workingDirectory: targetDir, stdoutEncoding: utf8)
      .stdout
      .toString()
      .trim();

  print("\x1b[32mReady: $targetDir on branch '${branch.isEmpty ? headRef : branch}'\x1b[0m");

  if (launchClaude) {
    await _launchClaudeForPr(targetDir, ref.number);
  }
}

/// Runs `claude` in [dir] with a session ID chosen here, first writing a
/// `resume.sh` next to the repository that updates the checkout to the pull
/// request's latest commits and picks the session back up.
Future<void> _launchClaudeForPr(String dir, int prNumber) async {
  final sessionId = _randomUuid();
  final resumeScript = File(_joinPath([Directory(dir).parent.path, 'resume.sh']));
  resumeScript.writeAsStringSync('#!/bin/sh\n'
      'cd ${_shellQuote(Directory(dir).absolute.path)} || exit 1\n'
      'gh pr checkout $prNumber --force || exit 1\n'
      'exec claude --resume $sessionId "\$@"\n');
  Process.runSync('chmod', ['+x', resumeScript.path]);
  print("Wrote '${resumeScript.path}' to resume this session");

  await _launchClaude(dir, ['--session-id', sessionId]);
}

/// Runs `claude` in [dir] attached to this terminal, then exits with claude's
/// exit code.
Future<void> _launchClaude(String dir, [List<String> args = const []]) async {
  print("Starting 'claude' in '$dir'...");
  final Process process;
  try {
    process = await Process.start('claude', args, workingDirectory: dir, mode: ProcessStartMode.inheritStdio);
  } on ProcessException catch (e) {
    print("\x1b[31mError: Unable to start claude: ${e.message}\x1b[0m");
    exit(1);
  }
  // Ctrl-C is claude's to handle; don't let it kill gitty out from under it.
  ProcessSignal.sigint.watch().listen((_) {});
  exit(await process.exitCode);
}

/// A random (version 4) UUID.
String _randomUuid() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

/// Quotes [value] for use as a single word in a POSIX shell script.
String _shellQuote(String value) => "'${value.replaceAll("'", "'\\''")}'";

void _printClonePrUsage() {
  print("Usage: gitty clone-pr [--dir <dir>] [--claude] <pr-url>");
  print("");
  print("Clones the pull request's repository and checks out its branch using gh,");
  print("laid out as:");
  print("");
  print("  <base-dir>/<owner>/PR-<number>/<repo>");
  print("");
  print("Accepted references:");
  print("  https://github.com/owner/repo/pull/123");
  print("  github.com/owner/repo/pull/123");
  print("  owner/repo#123");
  print("");
  print("The base directory defaults to ~/review-repos/<author>, where <author> is");
  print("the pull request author's GitHub login.");
  print("");
  print("Options:");
  print("  --dir <dir> Use <dir> as the base directory instead.");
  print("  --claude    After checkout, run 'claude' in the cloned repository;");
  print("              gitty exits when claude does. Also writes an executable");
  print("              <base-dir>/<owner>/PR-<number>/resume.sh that updates the");
  print("              checkout to the PR's latest commits and resumes that");
  print("              claude session.");
}

/// The repository a git remote URL points at.
class RemoteRepo {
  final String host;

  /// The organization or user; for hosts with nested groups, the full group
  /// path (`group/subgroup`).
  final String owner;
  final String repo;

  RemoteRepo(this.host, this.owner, this.repo);

  @override
  String toString() => '$host/$owner/$repo';
}

final RegExp _scpRemotePattern = RegExp(r'^(?:[^@/]+@)?([^:/]+):(?!//)(.+)$');
final RegExp _urlRemotePattern = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*://(?:[^@/]+@)?([^/:]+)(?::\d+)?/(.+)$');

/// Parses a git remote URL: `https://host/owner/repo.git`,
/// `ssh://git@host[:port]/owner/repo.git`, or the scp-like
/// `git@host:owner/repo.git`. Returns null if it has no owner/repo path.
RemoteRepo? parseRemoteUrl(String url) {
  final input = url.trim();
  final match = _urlRemotePattern.firstMatch(input) ?? _scpRemotePattern.firstMatch(input);
  if (match == null) {
    return null;
  }

  var path = match.group(2)!;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  if (path.endsWith('.git')) {
    path = path.substring(0, path.length - 4);
  }
  final parts = path.split('/').where((p) => p.isNotEmpty).toList();
  if (parts.length < 2 || parts.any((p) => p == '.' || p == '..')) {
    return null;
  }
  return RemoteRepo(match.group(1)!, parts.sublist(0, parts.length - 1).join('/'), parts.last);
}

/// Runs git in the current directory, returning its trimmed stdout, or null
/// if it fails.
String? _gitOutput(List<String> args) {
  final result = Process.runSync('git', args, stdoutEncoding: utf8, stderrEncoding: utf8);
  return result.exitCode == 0 ? result.stdout.toString().trim() : null;
}

Never _fail(String message) {
  print("\x1b[31mError: $message\x1b[0m");
  exit(1);
}

Future<void> _cloneBranchCommand(List<String> args) async {
  var launchClaude = false;
  var replaceExisting = false;
  for (final arg in args) {
    if (arg == '-h' || arg == '--help') {
      _printCloneBranchUsage();
      return;
    }
    if (arg == '--claude') {
      launchClaude = true;
      continue;
    }
    if (arg == '-d') {
      replaceExisting = true;
      continue;
    }
    print("\x1b[31mError: Unknown ${arg.startsWith('-') ? 'option' : 'argument'} '$arg'\x1b[0m");
    _printCloneBranchUsage();
    exit(1);
  }

  if (_gitOutput(['rev-parse', '--show-toplevel']) == null) {
    _fail("Not inside a git repository");
  }

  final branch = _gitOutput(['branch', '--show-current']) ?? '';
  if (branch.isEmpty) {
    _fail("HEAD is detached; check out the branch to clone first");
  }
  if (_gitOutput(['rev-parse', '--verify', '--quiet', 'HEAD^{commit}']) == null) {
    _fail("Branch '$branch' has no commits");
  }

  // The branch's upstream says both which repository to clone and which
  // branch there to check out (it need not share the local branch's name).
  final remote = _gitOutput(['config', '--get', 'branch.$branch.remote']);
  final mergeRef = _gitOutput(['config', '--get', 'branch.$branch.merge']);
  if (remote == null || mergeRef == null) {
    _fail("Branch '$branch' has not been pushed (it has no upstream branch)");
  }
  if (remote == '.') {
    _fail("Branch '$branch' tracks a local branch, so there is no repository to clone");
  }
  final remoteBranch = mergeRef.replaceFirst(RegExp(r'^refs/heads/'), '');

  // The URL as configured, before any insteadOf rewriting; git clone applies
  // that itself.
  final remoteUrl = _gitOutput(['config', '--get', 'remote.$remote.url']);
  if (remoteUrl == null) {
    _fail("Unable to find the URL of remote '$remote'");
  }
  final repo = parseRemoteUrl(remoteUrl);
  if (repo == null) {
    _fail("Unable to determine the repository from remote '$remote' ($remoteUrl)");
  }

  final upstream = '$remote/$remoteBranch';
  if (_gitOutput(['rev-parse', '--verify', '--quiet', '@{upstream}^{commit}']) == null) {
    _fail("Upstream branch '$upstream' no longer exists; push '$branch' first");
  }
  final unpushed = int.parse(_gitOutput(['rev-list', '--count', '@{upstream}..HEAD']) ?? '0');
  if (unpushed > 0) {
    _fail("Branch '$branch' has $unpushed commit${unpushed == 1 ? '' : 's'} not pushed to '$upstream'");
  }

  // A branch with nothing beyond the default branch has nothing to review.
  final defaultBranch = _gitOutput(['symbolic-ref', '--quiet', '--short', 'refs/remotes/$remote/HEAD']);
  if (defaultBranch == upstream) {
    _fail("Branch '$branch' is the default branch of '$remote'; there is nothing to review");
  }
  if (defaultBranch != null && _gitOutput(['rev-list', '--count', '$defaultBranch..HEAD']) == '0') {
    _fail("Branch '$branch' has no commits that are not already on '$defaultBranch'");
  }

  if ((_gitOutput(['status', '--porcelain']) ?? '').isNotEmpty) {
    print("\x1b[33mNote: uncommitted changes in this working tree will not be in the clone\x1b[0m");
  }

  // Like clone-pr's <owner>/PR-<number>/<repo>. A branch name with slashes
  // nests; git itself keeps such names from colliding (no 'a' next to 'a/b').
  final branchDir = _joinPath([checkHomeInPath('~/review-repos/local'), repo.owner, remoteBranch]);
  final targetDir = _joinPath([branchDir, repo.repo]);
  if (File(targetDir).existsSync()) {
    _fail("'$targetDir' already exists and is not a directory");
  }
  final dir = Directory(targetDir);
  if (dir.existsSync() && !replaceExisting && !_isEmptyDir(dir)) {
    _fail("Directory '$targetDir' already exists and is not empty (use -d to replace it)");
  }

  print("Branch \x1b[32m$upstream\x1b[0m of $repo");
  if (dir.existsSync() && replaceExisting) {
    print("Deleting existing '$targetDir'...");
    dir.deleteSync(recursive: true);
  }
  final created = _createDirTracked(Directory(branchDir));

  print("Cloning $remoteUrl into '$targetDir'...");
  final clone = Process.runSync('git', ['clone', '--branch', remoteBranch, remoteUrl, targetDir],
      stdoutEncoding: utf8, stderrEncoding: utf8);
  if (clone.exitCode != 0) {
    print("\x1b[31mError: Clone failed\x1b[0m");
    final err = clone.stderr.toString().trim();
    if (err.isNotEmpty) {
      print(err);
    }
    _removeIfEmpty(created);
    exit(1);
  }

  print("\x1b[32mReady: $targetDir on branch '$remoteBranch'\x1b[0m");

  if (launchClaude) {
    await _launchClaude(targetDir);
  }
}

void _printCloneBranchUsage() {
  print("Usage: gitty clone-branch [-d] [--claude]");
  print("");
  print("Clones the repository the current branch is pushed to and checks out that");
  print("branch, laid out as:");
  print("");
  print("  ~/review-repos/local/<owner>/<branch>/<repo>");
  print("");
  print("Fails if the current branch has no commits of its own, has not been");
  print("pushed, or has commits that have not been pushed.");
  print("");
  print("Options:");
  print("  -d          Delete the target directory first if it already exists.");
  print("  --claude    After checkout, run 'claude' in the cloned repository;");
  print("              gitty exits when claude does.");
}

/// One cloned pull request found under ~/review-repos, and what GitHub says
/// about it now.
class _ReviewedPr {
  final Directory dir;
  final String folder;
  final int number;
  final String url;
  final String branch;
  final String author;
  final String status;

  /// True once the pull request is merged or closed.
  final bool finished;

  /// True while the pull request is waiting on the current user's review.
  final bool reviewRequested;

  _ReviewedPr(this.dir, this.folder, this.number, this.url, this.branch, this.author, this.status,
      {this.finished = false, this.reviewRequested = false});
}

final RegExp _prFolderPattern = RegExp(r'^PR-(\d+)$');

/// Finds the `PR-<number>` folders under [root]. It does not descend into
/// them, into git repositories, or into hidden folders.
List<Directory> _findPrFolders(Directory root) {
  final found = <Directory>[];
  void walk(Directory dir) {
    final List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } on FileSystemException {
      return;
    }
    for (final entry in entries.whereType<Directory>()) {
      final name = getName(entry);
      if (name.startsWith('.')) continue;
      if (_prFolderPattern.hasMatch(name)) {
        found.add(entry);
      } else if (!Directory(_joinPath([entry.path, '.git'])).existsSync()) {
        walk(entry);
      }
    }
  }

  walk(root);
  return found;
}

/// Describes a pull request's state for the review table: MERGED, CLOSED, or
/// OPEN qualified by draft status or the review decision.
String _describePrStatus(Map<String, dynamic> pr) {
  final state = pr['state'] as String? ?? '';
  if (state != 'OPEN') return state;
  if (pr['isDraft'] == true) return 'OPEN (draft)';
  switch (pr['reviewDecision']) {
    case 'APPROVED':
      return 'OPEN (approved)';
    case 'CHANGES_REQUESTED':
      return 'OPEN (changes requested)';
    case 'REVIEW_REQUIRED':
      return 'OPEN (review required)';
  }
  return state;
}

/// True if [pr] (`gh pr view --json state,reviewRequests` output) is open and
/// has a pending review request for [login]. Requests made of a team are not
/// counted, as telling whether [login] is on the team takes more API access.
bool isReviewRequestedFrom(Map<String, dynamic> pr, String login) {
  if (pr['state'] != 'OPEN') return false;
  final requests = pr['reviewRequests'];
  if (requests is! List) return false;
  final me = login.toLowerCase();
  return requests.any((r) => r is Map && (r['login'] as String?)?.toLowerCase() == me);
}

/// The login of the user gh is authenticated as on [host], or null if gh
/// cannot tell.
Future<String?> _ghLogin(String host) async {
  try {
    final result = await Process.run(
        'gh', ['api', 'user', '-q', '.login', if (host != 'github.com') ...['--hostname', host]],
        stdoutEncoding: utf8, stderrEncoding: utf8);
    final login = result.stdout.toString().trim();
    return result.exitCode == 0 && login.isNotEmpty ? login : null;
  } on ProcessException {
    return null;
  }
}

/// [loginFor] gives the current user's login on a host, for the Review column.
Future<_ReviewedPr> _checkPrFolder(
    Directory prDir, String displayFolder, Future<String?> Function(String host) loginFor) async {
  final number = int.parse(_prFolderPattern.firstMatch(getName(prDir))!.group(1)!);
  _ReviewedPr result(String status,
          {String url = '',
          String branch = '',
          String author = '',
          bool finished = false,
          bool reviewRequested = false}) =>
      _ReviewedPr(prDir, displayFolder, number, url, branch, author, status,
          finished: finished, reviewRequested: reviewRequested);

  final clones = prDir
      .listSync(followLinks: false)
      .whereType<Directory>()
      .where((d) => Directory(_joinPath([d.path, '.git'])).existsSync())
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  if (clones.isEmpty) {
    return result('error: no clone found');
  }

  final remote = await Process.run('git', ['config', '--get', 'remote.origin.url'],
      workingDirectory: clones.first.path, stdoutEncoding: utf8);
  final repo = remote.exitCode == 0 ? parseRemoteUrl(remote.stdout.toString()) : null;
  if (repo == null) {
    return result('error: no usable origin remote');
  }
  final ghRepo = repo.host == 'github.com' ? '${repo.owner}/${repo.repo}' : repo.toString();
  final fallbackUrl = 'https://$repo/pull/$number';

  final ProcessResult view;
  try {
    view = await Process.run(
        'gh', ['pr', 'view', '$number', '-R', ghRepo, '--json', 'url,headRefName,author,state,isDraft,reviewDecision,reviewRequests'],
        stdoutEncoding: utf8, stderrEncoding: utf8);
  } on ProcessException catch (e) {
    return result('error: unable to run gh: ${e.message}', url: fallbackUrl);
  }
  if (view.exitCode != 0) {
    final err = view.stderr.toString().trim().split('\n').first;
    return result('error: ${err.isEmpty ? 'gh pr view failed' : err}', url: fallbackUrl);
  }

  final pr = jsonDecode(view.stdout.toString()) as Map<String, dynamic>;
  final login = await loginFor(repo.host);
  return result(_describePrStatus(pr),
      url: pr['url'] as String? ?? fallbackUrl,
      branch: pr['headRefName'] as String? ?? '',
      author: (pr['author'] as Map<String, dynamic>?)?['login'] as String? ?? '',
      finished: pr['state'] == 'MERGED' || pr['state'] == 'CLOSED',
      reviewRequested: login != null && isReviewRequestedFrom(pr, login));
}

Future<void> _prReviewCheckCommand(List<String> args) async {
  var prune = false;
  var forcePrune = false;
  var interactive = false;
  var requestedOnly = false;
  String? author;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '-h' || arg == '--help') {
      _printPrReviewCheckUsage();
      return;
    }
    if (arg == '--author') {
      if (i + 1 >= args.length || args[i + 1].isEmpty) {
        _fail("--author needs a name");
      }
      author = args[++i];
      continue;
    }
    if (arg == '--prune') {
      prune = true;
      continue;
    }
    if (arg == '--force-prune') {
      prune = true;
      forcePrune = true;
      continue;
    }
    if (arg == '-i') {
      interactive = true;
      continue;
    }
    if (arg == '--requested') {
      requestedOnly = true;
      continue;
    }
    print("\x1b[31mError: Unknown ${arg.startsWith('-') ? 'option' : 'argument'} '$arg'\x1b[0m");
    _printPrReviewCheckUsage();
    exit(1);
  }
  if (prune && interactive) {
    _fail("${forcePrune ? '--force-prune' : '--prune'} and -i cannot be used together");
  }

  final home = getHomePath();
  final root = Directory(_joinPath([home, 'review-repos']));
  if (!root.existsSync()) {
    _fail("'${root.path}' does not exist");
  }

  final folders = _findPrFolders(root)..sort((a, b) => a.path.compareTo(b.path));
  if (folders.isEmpty) {
    print("No PR-<number> folders found under '${root.path}'");
    return;
  }

  String display(String path) => path.startsWith('$home/') ? '~${path.substring(home.length)}' : path;

  // Ask GitHub about a few pull requests at a time.
  print("Checking ${folders.length} pull request${folders.length == 1 ? '' : 's'}...");
  const batchSize = 8;
  // One login lookup per host, shared by every pull request on it.
  final logins = <String, Future<String?>>{};
  Future<String?> loginFor(String host) => logins.putIfAbsent(host, () => _ghLogin(host));
  final results = <_ReviewedPr>[];
  for (var i = 0; i < folders.length; i += batchSize) {
    final batch = folders.skip(i).take(batchSize);
    results.addAll(await Future.wait(batch.map((d) => _checkPrFolder(d, display(d.path), loginFor))));
  }
  if (author != null) {
    final match = author.toLowerCase();
    results.retainWhere((pr) => pr.author.toLowerCase().contains(match));
    if (results.isEmpty) {
      print("No pull requests with an author matching '$author'");
      return;
    }
  }
  if (requestedOnly) {
    results.retainWhere((pr) => pr.reviewRequested);
    if (results.isEmpty) {
      print("No pull requests ${author != null ? "by '$author' " : ''}waiting on your review");
      return;
    }
  }

  final table = TableBuilder()
    ..addColumn('url', displayName: 'URL')
    ..addColumn('number', displayName: 'PR #')
    ..addColumn('branch', displayName: 'Branch')
    ..addColumn('author', displayName: 'Author')
    ..addColumn('status', displayName: 'Status')
    ..addColumn('review', displayName: 'Review')
    ..addColumn('folder', displayName: 'Folder');
  for (final pr in results) {
    table.addRow({
      'url': pr.url,
      'number': '${pr.number}',
      'branch': pr.branch,
      'author': pr.author,
      'status': pr.status,
      'review': pr.reviewRequested ? 'requested' : '',
      'folder': pr.folder,
    });
  }
  if (interactive) {
    await _pickPrToResume(results, table.build(), root);
    return;
  }
  print("\n${table.build()}");

  if (prune) {
    _prunePrFolders(results.where((pr) => pr.finished).toList(), root, force: forcePrune);
  }
}

/// The key named by the escape sequence `ESC [ <params> <finalByte>` (or
/// `ESC O ...`), as [_TerminalKeys.next] names keys, or null for others.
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
class _TerminalKeys {
  final RandomAccessFile _tty;
  final String _savedMode;

  _TerminalKeys._(this._tty, this._savedMode);

  /// Returns null when there is no terminal to read from.
  static _TerminalKeys? open() {
    final saved = _stty(['-g']);
    if (saved == null) return null;
    // -isig: Ctrl-C arrives as a key, so the terminal is always restored.
    if (_stty(['-icanon', '-echo', '-isig', 'min', '0', 'time', '1']) == null) return null;
    try {
      return _TerminalKeys._(File('/dev/tty').openSync(), saved);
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

/// What a key press in [_pickFromTable] leads to: a line to show under the
/// table, or an action to run once the terminal has been restored.
class _PickOutcome {
  final String message;
  final Future<void> Function()? then;

  /// Lines for a confirmation box; when set, [onConfirm] runs on y. What it
  /// returns may itself be another confirmation.
  final List<String>? confirm;
  final Future<_PickOutcome> Function()? onConfirm;

  /// Drops the selected row from the table.
  final bool removeRow;

  /// Replaces the whole table (header included) with this text, keeping the
  /// selected row number where it can.
  final String? table;

  const _PickOutcome.message(this.message, {this.removeRow = false, this.table})
      : then = null,
        confirm = null,
        onConfirm = null;
  const _PickOutcome.finish(Future<void> Function() this.then)
      : message = '',
        confirm = null,
        onConfirm = null,
        removeRow = false,
        table = null;

  /// Asks a yes/no question in a box over the picker; any key but y cancels.
  const _PickOutcome.confirm(List<String> this.confirm, Future<_PickOutcome> Function() this.onConfirm)
      : message = '',
        then = null,
        removeRow = false,
        table = null;
}

/// [text] as a hyperlink to [url], for terminals that support them (OSC 8);
/// others show just [text].
String terminalLink(String url, String text) => '\x1b]8;;$url\x1b\\$text\x1b]8;;\x1b\\';

/// Draws [lines] in a yellow box, followed by a y/n prompt.
List<String> _confirmBox(List<String> lines) {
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
Future<void> _pickFromTable(
  String tableText,
  String hint,
  Future<_PickOutcome?> Function(String key, int index) onKey, {
  String Function(int index)? hintFor,
  int initialIndex = 0,
}) async {
  final lines = tableText.split('\n').where((l) => l.isNotEmpty).toList();
  final header = lines.take(2).toList();
  final rows = lines.skip(2).toList();
  if (rows.isEmpty) return;

  final keys = _TerminalKeys.open();
  if (keys == null) {
    _fail("-i needs a terminal");
  }

  final screenLines = stdout.hasTerminal ? stdout.terminalLines : 24;
  var selected = initialIndex.clamp(0, rows.length - 1);
  var top = 0;
  var message = '';
  var drawn = 0;
  _PickOutcome? confirming;

  void draw() {
    final footer = confirming != null
        ? _confirmBox(confirming.confirm!)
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

  void apply(_PickOutcome outcome) {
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

/// The pull request picker for `pr-review-check -i`. Enter runs the pull
/// request's resume.sh, o opens it in the browser, b copies its branch name,
/// and Delete deletes its folder (under [root]) after confirmation.
Future<void> _pickPrToResume(List<_ReviewedPr> prs, String tableText, Directory root) {
  final remaining = [...prs];
  return _pickFromTable(
      tableText, '↑/↓ select, Enter resume, o open in browser, b copy branch, Delete delete folder, Esc exit',
      (key, index) async {
    final pr = remaining[index];
    switch (key) {
      case 'enter':
        return _resumeOutcome(pr.dir, pr.folder);
      case 'open':
        return _PickOutcome.message(_openInBrowser(pr.url));
      case 'copy-branch':
        return _PickOutcome.message(await _copyToClipboard(pr.branch, 'branch name'));
      case 'delete':
        if (!pr.dir.existsSync()) {
          return _PickOutcome.message('\x1b[33m${pr.folder} no longer exists\x1b[0m');
        }
        return _PickOutcome.confirm([
          'Delete ${pr.folder}?',
          if (_hasUncommittedChanges(pr.dir)) '\x1b[31mWarning: its clone has uncommitted changes\x1b[0m',
        ], () async {
          try {
            _deletePrFolder(pr.dir, root);
          } on FileSystemException catch (e) {
            return _PickOutcome.message('\x1b[31mUnable to delete ${pr.folder}: ${e.message}\x1b[0m');
          }
          remaining.removeAt(index);
          return _PickOutcome.message('\x1b[32mDeleted ${pr.folder}\x1b[0m', removeRow: true);
        });
    }
    return null;
  });
}

/// Runs the resume.sh in [dir] once the picker closes, or explains why not.
_PickOutcome _resumeOutcome(Directory dir, String folder) {
  if (File(_joinPath([dir.path, 'resume.sh'])).existsSync()) {
    return _PickOutcome.finish(() => _runResumeScript(dir, folder));
  }
  return _PickOutcome.message('\x1b[33mNo resume.sh in $folder\x1b[0m');
}

/// Opens [url] in the default browser, returning a line describing the result.
String _openInBrowser(String url) {
  if (url.isEmpty) {
    return '\x1b[33mNo URL for this pull request\x1b[0m';
  }
  final opener = Platform.isMacOS ? 'open' : 'xdg-open';
  try {
    final result = Process.runSync(opener, [url]);
    if (result.exitCode == 0) {
      return 'Opened $url';
    }
  } on ProcessException {
    // Reported below.
  }
  return '\x1b[31mUnable to open $url with $opener\x1b[0m';
}

/// Copies [text] to the clipboard, returning a line describing the result.
/// [what] names the text in that line.
Future<String> _copyToClipboard(String text, String what) async {
  if (text.isEmpty) {
    return '\x1b[33mNo $what for this pull request\x1b[0m';
  }
  final candidates = Platform.isMacOS
      ? [
          ['pbcopy'],
        ]
      : [
          ['wl-copy'],
          ['xclip', '-selection', 'clipboard'],
          ['xsel', '--clipboard', '--input'],
        ];
  for (final command in candidates) {
    try {
      final process = await Process.start(command.first, command.sublist(1));
      process.stdin.write(text);
      await process.stdin.close();
      if (await process.exitCode == 0) {
        return 'Copied $what: $text';
      }
    } on ProcessException {
      // Not installed; try the next one.
    }
  }
  return '\x1b[31mUnable to copy to the clipboard (tried ${candidates.map((c) => c.first).join(', ')})\x1b[0m';
}

/// Runs the resume.sh in [dir] attached to this terminal, then exits with its exit
/// code.
Future<void> _runResumeScript(Directory dir, String folder) async {
  final script = _joinPath([dir.path, 'resume.sh']);
  print("Running $folder/resume.sh...");
  final Process process;
  try {
    process = await Process.start(script, [], workingDirectory: dir.path, mode: ProcessStartMode.inheritStdio);
  } on ProcessException catch (e) {
    _fail("Unable to run '$script': ${e.message}");
  }
  // Ctrl-C belongs to the script (and claude); don't let it kill gitty.
  ProcessSignal.sigint.watch().listen((_) {});
  exit(await process.exitCode);
}

/// Deletes the folders of merged and closed pull requests after confirmation
/// (or without asking when [force] is set), keeping any whose clone has
/// uncommitted changes, then removes parent folders left empty below [root].
void _prunePrFolders(List<_ReviewedPr> finished, Directory root, {bool force = false}) {
  if (finished.isEmpty) {
    print("Nothing to prune: no merged or closed pull requests");
    return;
  }

  final toDelete = <_ReviewedPr>[];
  for (final pr in finished) {
    if (_hasUncommittedChanges(pr.dir)) {
      print("\x1b[33mKeeping ${pr.folder}: its clone has uncommitted changes\x1b[0m");
    } else {
      toDelete.add(pr);
    }
  }
  if (toDelete.isEmpty) {
    return;
  }

  print("\nFolders of merged or closed pull requests:");
  for (final pr in toDelete) {
    print("  ${pr.folder}  (${pr.status})");
  }
  if (!force && !promptYes(toDelete.length == 1 ? "Delete this folder" : "Delete these ${toDelete.length} folders")) {
    print("Nothing deleted");
    return;
  }

  for (final pr in toDelete) {
    _deletePrFolder(pr.dir, root);
  }
  print("\x1b[32mDeleted ${toDelete.length} folder${toDelete.length == 1 ? '' : 's'}\x1b[0m");
}

/// True if any clone in [prDir] has uncommitted changes, or git cannot tell.
bool _hasUncommittedChanges(Directory prDir) => prDir
        .listSync(followLinks: false)
        .whereType<Directory>()
        .where((d) => Directory(_joinPath([d.path, '.git'])).existsSync())
        .any((clone) {
      final status = Process.runSync('git', ['status', '--porcelain'], workingDirectory: clone.path, stdoutEncoding: utf8);
      return status.exitCode != 0 || status.stdout.toString().trim().isNotEmpty;
    });

/// Deletes [prDir], then any parent folders below [root] that it leaves empty.
void _deletePrFolder(Directory prDir, Directory root) {
  final rootPath = root.absolute.path;
  prDir.deleteSync(recursive: true);
  for (var parent = prDir.parent;
      parent.absolute.path.startsWith('$rootPath/') && parent.existsSync() && _isEmptyDir(parent);
      parent = parent.parent) {
    parent.deleteSync();
  }
}

void _printPrReviewCheckUsage() {
  print("Usage: gitty pr-review-check [--author <name>] [--requested] [--prune | --force-prune | -i]");
  print("");
  print("Finds the PR-<number> folders under ~/review-repos (as made by clone-pr) and");
  print("shows each pull request's URL, number, branch, author and current status, looked up with gh");
  print("from the repository cloned inside the folder. The Review column says");
  print("'requested' when the pull request is waiting on your review, such as after");
  print("the author re-requests it.");
  print("");
  print("Options:");
  print("  --author <name>");
  print("              Only show pull requests whose author contains <name>,");
  print("              ignoring case. With --prune or --force-prune, only those are pruned.");
  print("  --requested Only show pull requests whose Review column is 'requested'.");
  print("              With --prune or --force-prune, only those are pruned.");
  print("  --prune     After the table, offer to delete the folders of merged and");
  print("              closed pull requests (and any parent folders left empty).");
  print("              Folders whose clone has uncommitted changes are kept.");
  print("  --force-prune");
  print("              Like --prune, but deletes the folders without asking.");
  print("              Folders whose clone has uncommitted changes are still kept.");
  print("  -i          Pick a pull request with the arrow keys (or j/k) and press");
  print("              Enter to run its resume.sh, o to open it in the browser, or");
  print("              b to copy its branch name, or Delete to delete its folder");
  print("              (and any parent folders left empty) after confirming;");
  print("              Esc or q exits.");
}

/// A pull request waiting on the current user's review, as found by
/// `gh search prs`.
class RequestedPr {
  final String url;
  final String owner;
  final String repo;
  final int number;
  final String author;

  /// As in pr-review-check's Status column; see [_describePrStatus].
  final String status;

  const RequestedPr(this.url, this.owner, this.repo, this.number, this.author, this.status);

  /// Identifies the pull request regardless of case, matching [_prFolderKeys].
  String get key => '${owner.toLowerCase()}/${repo.toLowerCase()}#$number';
}

/// One page of [_prSearchQuery] results.
class RequestedPrPage {
  final List<RequestedPr> prs;

  /// The cursor for the next page, or null on the last one.
  final String? nextCursor;

  const RequestedPrPage(this.prs, this.nextCursor);
}

/// A GraphQL search for pull requests matching the search text `$q`, such
/// as [_reviewRequestedSearch]. Unlike `gh search prs --json`, it can return
/// reviewDecision.
const _prSearchQuery = r'''
query($q: String!, $after: String) {
  search(query: $q, type: ISSUE, first: 100, after: $after) {
    pageInfo { hasNextPage endCursor }
    nodes {
      ... on PullRequest {
        url number state isDraft reviewDecision
        author { login }
        repository { name owner { login } }
      }
    }
  }
}
''';

/// Open pull requests waiting on the current user's review.
const _reviewRequestedSearch = 'is:pr is:open archived:false review-requested:@me';

/// The current user's open draft pull requests.
const _myDraftsSearch = 'is:pr is:open is:draft archived:false author:@me';

/// All the current user's open pull requests, drafts included.
const _myPrsSearch = 'is:pr is:open archived:false author:@me';

/// Parses a response to [_prSearchQuery]. Entries without a usable
/// repository or number are skipped.
RequestedPrPage parseRequestedPrPage(String json) {
  final decoded = jsonDecode(json);
  final data = decoded is Map ? decoded['data'] : null;
  final search = data is Map ? data['search'] : null;
  if (search is! Map) return const RequestedPrPage([], null);
  final prs = <RequestedPr>[];
  for (final node in (search['nodes'] as List? ?? const []).whereType<Map<String, dynamic>>()) {
    final repository = node['repository'] as Map?;
    final owner = (repository?['owner'] as Map?)?['login'] as String? ?? '';
    final repo = repository?['name'] as String? ?? '';
    final number = node['number'];
    if (owner.isEmpty || repo.isEmpty || number is! int) continue;
    prs.add(RequestedPr(
      node['url'] as String? ?? 'https://github.com/$owner/$repo/pull/$number',
      owner,
      repo,
      number,
      (node['author'] as Map?)?['login'] as String? ?? '',
      _describePrStatus(node),
    ));
  }
  final pageInfo = search['pageInfo'] as Map?;
  final next = (pageInfo?['hasNextPage'] == true) ? (pageInfo!['endCursor'] as String?) : null;
  return RequestedPrPage(prs, next);
}

/// The keys ([RequestedPr.key]) of the pull request cloned in [prDir], laid
/// out by clone-pr as <owner>/PR-<number>/<repo>: one per clone inside it.
List<String> _prFolderKeys(Directory prDir) {
  final number = _prFolderPattern.firstMatch(getName(prDir))!.group(1)!;
  final owner = getName(prDir.parent).toLowerCase();
  return prDir
      .listSync(followLinks: false)
      .whereType<Directory>()
      .where((d) => Directory(_joinPath([d.path, '.git'])).existsSync())
      .map((d) => '$owner/${getName(d).toLowerCase()}#$number')
      .toList();
}

/// Where check-prs keeps the repositories it leaves out.
File _ignoredReposFile() => File(_joinPath([getHomePath(), '.gitty', 'ignored-repos.yaml']));

/// The `<organization>/<repo>` entries in an ignored-repos.yaml file, in file
/// order, without blanks or (case-insensitive) duplicates.
List<String> parseIgnoredRepos(String yamlContent) {
  final doc = loadYaml(yamlContent);
  final list = doc is Map ? doc['repos'] : doc;
  final repos = <String>[];
  final seen = <String>{};
  if (list is List) {
    for (final entry in list) {
      final repo = entry?.toString().trim() ?? '';
      if (repo.isNotEmpty && seen.add(repo.toLowerCase())) repos.add(repo);
    }
  }
  return repos;
}

/// The contents of an ignored-repos.yaml file holding [repos].
String ignoredReposToYaml(List<String> repos) {
  final buffer = StringBuffer()
    ..writeln('# Repositories that gitty check-prs leaves out, as <organization>/<repo>.')
    ..writeln('# Add them with the i key in check-prs -i; remove them with check-prs --show-ignored.');
  if (repos.isEmpty) {
    buffer.writeln('repos: []');
  } else {
    buffer.writeln('repos:');
    for (final repo in repos) {
      buffer.writeln('  - ${jsonEncode(repo)}');
    }
  }
  return buffer.toString();
}

List<String> _loadIgnoredRepos() {
  final file = _ignoredReposFile();
  if (!file.existsSync()) return [];
  try {
    return parseIgnoredRepos(file.readAsStringSync());
  } on YamlException catch (e) {
    _fail("Unable to read ${file.path}: ${e.message}");
  }
}

void _saveIgnoredRepos(List<String> repos) {
  final file = _ignoredReposFile();
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(ignoredReposToYaml(repos));
}

/// The ignored-repos entry for [owner]/[repo]; compare with [ignoredRepoKey].
String ignoredRepoName(String owner, String repo) => '$owner/$repo';

/// Matches ignored-repos entries regardless of case.
String ignoredRepoKey(String name) => name.toLowerCase();

/// `check-prs --show-ignored`: the ignored repositories, which Delete
/// takes off the list after confirmation.
Future<void> _showIgnoredRepos() async {
  final repos = _loadIgnoredRepos();
  if (repos.isEmpty) {
    print("No repositories are ignored. Press i on a pull request in 'gitty check-prs -i' to ignore its repository.");
    return;
  }
  String buildTable() {
    final table = TableBuilder()
      ..addColumn('org', displayName: 'Organization')
      ..addColumn('repo', displayName: 'Repo');
    for (final name in repos) {
      final slash = name.indexOf('/');
      table.addRow({
        'org': slash < 0 ? name : name.substring(0, slash),
        'repo': slash < 0 ? '' : name.substring(slash + 1),
      });
    }
    return table.build();
  }

  print("Ignored repositories (${_ignoredReposFile().path.replaceFirst(getHomePath(), '~')}):");
  if (!stdin.hasTerminal) {
    print("\n${buildTable()}");
    return;
  }
  await _pickFromTable(buildTable(), '↑/↓ select, Delete stop ignoring, o open in browser, Esc exit', (key, index) async {
    final name = repos[index];
    switch (key) {
      case 'open':
        return _PickOutcome.message(_openInBrowser('https://github.com/$name'));
      case 'delete':
        return _PickOutcome.confirm(['Stop ignoring \x1b[1m$name\x1b[0m?'], () async {
          // Re-read the file in case another gitty changed it meanwhile.
          final current = _loadIgnoredRepos()
            ..removeWhere((r) => ignoredRepoKey(r) == ignoredRepoKey(name));
          _saveIgnoredRepos(current);
          repos.removeAt(index);
          return _PickOutcome.message(
              repos.isEmpty ? "No repositories are ignored any more" : "\x1b[32m$name is no longer ignored\x1b[0m",
              removeRow: true);
        });
    }
    return null;
  });
}

/// Where clone-pr puts its clones.
Directory _reviewReposRoot() => Directory(_joinPath([getHomePath(), 'review-repos']));

/// The PR folders clone-pr made under [root], by [RequestedPr.key].
Map<String, Directory> _reviewFolders(Directory root) {
  final folders = <String, Directory>{};
  if (root.existsSync()) {
    for (final dir in _findPrFolders(root)..sort((a, b) => a.path.compareTo(b.path))) {
      for (final key in _prFolderKeys(dir)) {
        folders.putIfAbsent(key, () => dir);
      }
    }
  }
  return folders;
}

/// [path] with the home directory shown as ~.
String _displayPath(String path) {
  final home = getHomePath();
  return path.startsWith('$home/') ? '~${path.substring(home.length)}' : path;
}

/// Runs the review folder's resume.sh for the pull request at [url] (whose
/// [RequestedPr.key] is [key]) when there is one, and otherwise clones it
/// with `clone-pr --claude`.
_PickOutcome _resumeOrClonePr(String key, String url, Map<String, Directory> folders) {
  final dir = folders[key];
  if (dir != null) {
    return _resumeOutcome(dir, _displayPath(dir.path));
  }
  return _PickOutcome.finish(() => _clonePrCommand(['--claude', url]));
}

Future<void> _checkPrsCommand(List<String> args) async {
  var interactive = false;
  var drafts = false;
  var mine = false;
  var showIgnored = false;
  String? author;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '-h' || arg == '--help') {
      _printCheckPrsUsage();
      return;
    }
    if (arg == '-i') {
      interactive = true;
      continue;
    }
    if (arg == '--draft') {
      drafts = true;
      continue;
    }
    if (arg == '--mine') {
      mine = true;
      continue;
    }
    if (arg == '--show-ignored') {
      showIgnored = true;
      continue;
    }
    if (arg == '--author') {
      if (i + 1 >= args.length || args[i + 1].isEmpty) {
        _fail("--author needs a name");
      }
      author = args[++i];
      continue;
    }
    print("\x1b[31mError: Unknown ${arg.startsWith('-') ? 'option' : 'argument'} '$arg'\x1b[0m");
    _printCheckPrsUsage();
    exit(1);
  }
  if (showIgnored) {
    if (drafts || mine || author != null) {
      _fail("--show-ignored cannot be used with --author, --mine or --draft");
    }
    return _showIgnoredRepos();
  }
  if ((drafts || mine) && author != null) {
    _fail("--author cannot be used with ${drafts ? '--draft' : '--mine'}, which shows only your own pull requests");
  }
  // --draft narrows --mine, so both together are the same as --draft.
  final searchText = drafts ? _myDraftsSearch : (mine ? _myPrsSearch : _reviewRequestedSearch);
  final found = drafts ? 'your draft pull requests' : (mine ? 'your pull requests' : 'pull requests waiting on your review');

  print("Searching for $found...");
  final prs = <RequestedPr>[];
  String? cursor;
  do {
    final search = _runGh([
      'api',
      'graphql',
      '-f',
      'query=$_prSearchQuery',
      '-f',
      'q=$searchText',
      if (cursor != null) ...['-f', 'after=$cursor'],
    ]);
    final err = search.stderr.toString().trim();
    final RequestedPrPage page;
    try {
      page = parseRequestedPrPage(search.stdout.toString());
    } on FormatException {
      print("\x1b[31mError: Unable to search pull requests\x1b[0m");
      if (err.isNotEmpty) print(err);
      exit(1);
    }
    if (search.exitCode != 0) {
      // GraphQL can fail for some results (such as an org needing SSO) and
      // still return the rest.
      if (page.prs.isEmpty && page.nextCursor == null) {
        print("\x1b[31mError: Unable to search pull requests\x1b[0m");
        if (err.isNotEmpty) print(err);
        exit(1);
      }
      print("\x1b[33mWarning: some results may be missing${err.isEmpty ? '' : ': ${err.split('\n').first}'}\x1b[0m");
    }
    prs.addAll(page.prs);
    cursor = page.nextCursor;
  } while (cursor != null);
  prs.sort((a, b) {
      final byRepo = a.owner.toLowerCase().compareTo(b.owner.toLowerCase());
      if (byRepo != 0) return byRepo;
      final byName = a.repo.toLowerCase().compareTo(b.repo.toLowerCase());
      return byName != 0 ? byName : a.number.compareTo(b.number);
    });
  if (prs.isEmpty) {
    print(drafts
        ? "You have no open draft pull requests"
        : (mine ? "You have no open pull requests" : "No pull requests are waiting on your review"));
    return;
  }
  if (author != null) {
    final match = author.toLowerCase();
    prs.retainWhere((pr) => pr.author.toLowerCase().contains(match));
    if (prs.isEmpty) {
      print("No pull requests waiting on your review with an author matching '$author'");
      return;
    }
  }
  final ignored = _loadIgnoredRepos().map(ignoredRepoKey).toSet();
  final before = prs.length;
  prs.removeWhere((pr) => ignored.contains(ignoredRepoKey(ignoredRepoName(pr.owner, pr.repo))));
  final hidden = before - prs.length;
  if (hidden > 0) {
    print("\x1b[2m$hidden pull request${hidden == 1 ? '' : 's'} hidden in ignored repositories "
        "(see --show-ignored)\x1b[0m");
  }
  if (prs.isEmpty) {
    print("Every matching pull request is in an ignored repository");
    return;
  }

  // Match each pull request to a folder made by clone-pr, if there is one.
  final root = _reviewReposRoot();
  final folders = _reviewFolders(root);
  final display = _displayPath;

  String buildTable() {
    final table = TableBuilder()
      ..addColumn('url', displayName: 'URL')
      ..addColumn('org', displayName: 'Organization')
      ..addColumn('repo', displayName: 'Repo')
      ..addColumn('number', displayName: 'PR #')
      ..addColumn('author', displayName: 'Author')
      ..addColumn('status', displayName: 'Status')
      ..addColumn('reviewed', displayName: 'Reviewed');
    for (final pr in prs) {
      table.addRow({
        'url': pr.url,
        'org': pr.owner,
        'repo': pr.repo,
        'number': '${pr.number}',
        'author': pr.author,
        'status': pr.status,
        'reviewed': folders.containsKey(pr.key) ? 'yes' : '',
      });
    }
    return table.build();
  }

  if (!interactive) {
    print("\n${buildTable()}");
    return;
  }

  await _pickFromTable(
      buildTable(), '↑/↓ select, Enter clone or resume, o open in browser, i ignore repo, Delete delete folder, Esc exit',
      hintFor: (index) {
    final reviewed = folders.containsKey(prs[index].key);
    return [
      '↑/↓ select',
      reviewed ? 'Enter resume' : 'Enter clone',
      'o open in browser',
      'i ignore repo',
      if (reviewed) 'Delete delete folder',
      'Esc exit',
    ].join(', ');
  }, (key, index) async {
    final pr = prs[index];
    switch (key) {
      case 'open':
        return _PickOutcome.message(_openInBrowser(pr.url));
      case 'ignore':
        final name = ignoredRepoName(pr.owner, pr.repo);
        final repos = _loadIgnoredRepos();
        if (!repos.any((r) => ignoredRepoKey(r) == ignoredRepoKey(name))) {
          _saveIgnoredRepos(repos..add(name));
        }
        final before = prs.length;
        prs.removeWhere((p) => ignoredRepoKey(ignoredRepoName(p.owner, p.repo)) == ignoredRepoKey(name));
        final removed = before - prs.length;
        final message = "\x1b[32mIgnoring $name\x1b[0m (hid $removed pull request${removed == 1 ? '' : 's'}; "
            "undo with check-prs --show-ignored)";
        // With no pull requests left the picker ends, showing the message.
        return _PickOutcome.message(message, table: buildTable());
      case 'enter':
        return _resumeOrClonePr(pr.key, pr.url, folders);
      case 'delete':
        final dir = folders[pr.key];
        if (dir == null) {
          return _PickOutcome.message('\x1b[33mThis pull request has no review folder to delete\x1b[0m');
        }
        final folder = display(dir.path);
        // The pull request stays listed, just no longer reviewed.
        void forget() => folders.removeWhere((_, d) => d.path == dir.path);
        if (!dir.existsSync()) {
          forget();
          return _PickOutcome.message('\x1b[33m$folder no longer exists\x1b[0m', table: buildTable());
        }
        return _PickOutcome.confirm([
          'Delete $folder?',
          if (_hasUncommittedChanges(dir)) '\x1b[31mWarning: its clone has uncommitted changes\x1b[0m',
        ], () async {
          try {
            _deletePrFolder(dir, root);
          } on FileSystemException catch (e) {
            return _PickOutcome.message('\x1b[31mUnable to delete $folder: ${e.message}\x1b[0m');
          }
          forget();
          return _PickOutcome.message('\x1b[32mDeleted $folder\x1b[0m', table: buildTable());
        });
    }
    return null;
  });
}

void _printCheckPrsUsage() {
  print("Usage: gitty check-prs [--author <name> | --mine | --draft] [-i]");
  print("       gitty check-prs --show-ignored");
  print("");
  print("Lists the open pull requests, across every organization and repository gh");
  print("can see, that are waiting on your review (directly or through a team), or");
  print("with --mine, your own open pull requests, or with --draft, just your drafts.");
  print("The Reviewed column says 'yes' when clone-pr has already made a folder for");
  print("the pull request under ~/review-repos. Pull requests in the repositories");
  print("listed in ~/.gitty/ignored-repos.yaml are left out.");
  print("");
  print("Options:");
  print("  --author <name>");
  print("              Only show pull requests whose author contains <name>,");
  print("              ignoring case.");
  print("  --mine      Show your own open pull requests (drafts included) instead");
  print("              of the ones waiting on your review.");
  print("  --draft     Show only your own open draft pull requests.");
  print("  -i          Pick a pull request with the arrow keys (or j/k). Enter runs");
  print("              the folder's resume.sh when it has been reviewed before, and");
  print("              otherwise runs 'clone-pr --claude' on it; o opens it in the");
  print("              browser; i ignores its repository from now on (adding it to");
  print("              ~/.gitty/ignored-repos.yaml) and hides that repository's");
  print("              pull requests; Delete deletes the pull request's review");
  print("              folder (when Reviewed is 'yes') after confirmation, warning");
  print("              if its clone has uncommitted changes; Esc or q exits.");
  print("  --show-ignored");
  print("              List the ignored repositories. Delete stops ignoring the");
  print("              selected one (after confirmation), o opens it in the browser,");
  print("              Esc or q exits.");
}

/// A local branch, as listed by the `branches` command.
class LocalBranch {
  final String name;

  /// The remote-tracking ref it is compared with (`refs/remotes/origin/x`):
  /// its upstream, or else origin's branch of the same name. Empty for none.
  final String remoteRef;

  /// The remote's name (`origin`) and the branch's name there, for opening
  /// it in the browser. Empty for none.
  final String remoteName;
  final String remoteBranch;

  /// True when the upstream is set but its branch no longer exists.
  final bool gone;

  /// True for the branch that is checked out.
  final bool current;

  const LocalBranch(this.name,
      {this.remoteRef = '', this.remoteName = '', this.remoteBranch = '', this.gone = false, this.current = false});

  /// True when there is a remote branch to compare with.
  bool get onRemote => remoteRef.isNotEmpty && !gone;

  /// The remote branch for display, such as `origin/x`.
  String get remote => remoteName.isEmpty ? '' : '$remoteName/$remoteBranch';
}

/// A pull request from a branch, as found by [parsePrsByBranch].
class BranchPr {
  final int number;
  final String url;
  final String owner;
  final String repo;

  /// The commit the branch was at in the pull request (for a merged one,
  /// when it was merged). Empty when unknown.
  final String headOid;

  /// The branch it targets (for a merged one, the branch it was merged
  /// into). Empty when unknown.
  final String base;

  /// OPEN, MERGED or CLOSED, and how it is described in a Status column
  /// (see [_describePrStatus]).
  final String state;
  final String status;

  const BranchPr(this.number, this.url, this.owner, this.repo,
      {this.headOid = '', this.base = '', this.state = '', this.status = ''});

  /// Matches [RequestedPr.key].
  String get key => '${owner.toLowerCase()}/${repo.toLowerCase()}#$number';
}

/// The `gh pr list --json` fields [parsePrsByBranch] reads.
const branchPrFields = 'number,url,headRefName,headRefOid,baseRefName,isCrossRepository,state,isDraft,reviewDecision';

/// Parses `gh pr list --json <branchPrFields>` output into pull requests by
/// head branch name, keeping only those in [state] (OPEN, MERGED or CLOSED)
/// when it is given. Where a branch name has more than one, a pull request
/// from the repository itself wins over one from a fork, then the lowest
/// number, or with [newest] the highest.
Map<String, BranchPr> parsePrsByBranch(String json, {bool newest = false, String? state}) {
  final decoded = jsonDecode(json);
  final byBranch = <String, BranchPr>{};
  final fromFork = <String, bool>{};
  if (decoded is! List) return byBranch;
  final urlPattern = RegExp(r'^https?://[^/]+/([^/]+)/([^/]+)/pull/(\d+)');
  for (final pr in decoded.whereType<Map>()) {
    final branch = pr['headRefName'];
    final number = pr['number'];
    final url = pr['url'];
    if (branch is! String || number is! int || url is! String) continue;
    final prState = pr['state'] is String ? pr['state'] as String : '';
    if (state != null && prState != state) continue;
    final match = urlPattern.firstMatch(url);
    if (match == null) continue;
    final fork = pr['isCrossRepository'] == true;
    final existing = byBranch[branch];
    if (existing != null) {
      final existingFork = fromFork[branch]!;
      if (fork && !existingFork) continue;
      if (fork == existingFork && (newest ? existing.number > number : existing.number < number)) continue;
    }
    final oid = pr['headRefOid'];
    final base = pr['baseRefName'];
    byBranch[branch] = BranchPr(number, url, match.group(1)!, match.group(2)!,
        headOid: oid is String ? oid : '',
        base: base is String ? base : '',
        state: prState,
        status: _describePrStatus(Map<String, dynamic>.from(pr)));
    fromFork[branch] = fork;
  }
  return byBranch;
}

/// The `git for-each-ref` format [parseLocalBranches] reads.
const localBranchFormat = '%(HEAD)%09%(refname)%09%(upstream)%09%(upstream:remotename)%09'
    '%(upstream:remoteref)%09%(upstream:track,nobracket)';

/// Parses `git for-each-ref refs/heads --format=<localBranchFormat>` output,
/// marking the current branch. A branch without an upstream is matched
/// with origin's branch of the same name when [originRefs] (full
/// `refs/remotes/origin/...` names) has one.
List<LocalBranch> parseLocalBranches(String output, Set<String> originRefs) {
  const heads = 'refs/heads/';
  final branches = <LocalBranch>[];
  for (final line in output.split('\n')) {
    final fields = line.split('\t');
    if (fields.length < 6 || !fields[1].startsWith(heads)) continue;
    final name = fields[1].substring(heads.length);
    final current = fields[0] == '*';
    final upstream = fields[2];
    if (upstream.isNotEmpty) {
      final remoteRef = fields[4];
      branches.add(LocalBranch(name,
          remoteRef: upstream,
          remoteName: fields[3],
          remoteBranch: remoteRef.startsWith(heads) ? remoteRef.substring(heads.length) : remoteRef,
          gone: fields[5] == 'gone',
          current: current));
      continue;
    }
    final origin = 'refs/remotes/origin/$name';
    branches.add(originRefs.contains(origin)
        ? LocalBranch(name, remoteRef: origin, remoteName: 'origin', remoteBranch: name, current: current)
        : LocalBranch(name, current: current));
  }
  return branches;
}

/// [branch] as URL path segments, keeping its slashes.
String _branchUrlPath(String branch) => branch.split('/').map(Uri.encodeComponent).join('/');

/// The URL of [branch] on [remote] (`https://host/owner/repo/tree/<branch>`).
String branchWebUrl(RemoteRepo remote, String branch) =>
    'https://${remote.host}/${remote.owner}/${remote.repo}/tree/${_branchUrlPath(branch)}';

/// The URL of GitHub's page for opening a pull request from [branch] on
/// [remote] into the repository's default branch.
String pullRequestWebUrl(RemoteRepo remote, String branch) =>
    'https://${remote.host}/${remote.owner}/${remote.repo}/compare/${_branchUrlPath(branch)}?expand=1';

/// The `git push` arguments that push [branch]. A branch with a remote branch
/// is pushed to it; otherwise it is pushed to [defaultRemote] under its own
/// name (or, when its upstream is gone, under the upstream's name) and that
/// becomes its upstream. Branches matched to origin's branch of the same name
/// without an upstream get one too.
List<String> branchPushArgs(LocalBranch branch, String defaultRemote, {required bool hasUpstream}) {
  final remote = branch.remoteName.isEmpty ? defaultRemote : branch.remoteName;
  final target = branch.remoteBranch.isEmpty ? branch.name : branch.remoteBranch;
  final setUpstream = !hasUpstream || branch.gone;
  return [
    'push',
    if (setUpstream) '--set-upstream',
    remote,
    'refs/heads/${branch.name}:refs/heads/$target',
  ];
}

/// True if the working tree or index has changes to tracked files, or git
/// cannot tell.
bool _worktreeHasChanges() {
  final changes = _gitOutput(['status', '--porcelain', '--untracked-files=no']);
  return changes == null || changes.isNotEmpty;
}

/// True if the worktree at [path] has any uncommitted changes, staged,
/// unstaged or untracked, or git cannot tell.
bool _worktreeHasUncommittedFiles(String path) {
  final changes = _gitOutput(['-C', path, 'status', '--porcelain']);
  return changes == null || changes.isNotEmpty;
}

/// The worktree each checked-out branch is in, by branch name.
Map<String, String> _branchWorktrees() => {
      for (final line in (_gitOutput(['for-each-ref', 'refs/heads', '--format=%(refname:lstrip=2)%09%(worktreepath)']) ??
              '')
          .split('\n'))
        if (line.contains('\t') && line.split('\t')[1].isNotEmpty) line.split('\t')[0]: line.split('\t')[1],
    };

/// The first line of git's error output worth showing.
String _gitErrorLine(String stderr, String fallback) {
  final lines = stderr.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
  if (lines.isEmpty) return fallback;
  return lines.firstWhere((l) => l.contains('rejected') || l.startsWith('error') || l.startsWith('fatal'),
      orElse: () => lines.last);
}

Future<void> _branchesCommand(List<String> args) async {
  for (final arg in args) {
    if (arg == '-h' || arg == '--help') {
      _printBranchesUsage();
      return;
    }
    print("\x1b[31mError: Unknown ${arg.startsWith('-') ? 'option' : 'argument'} '$arg'\x1b[0m");
    _printBranchesUsage();
    exit(1);
  }
  if (_gitOutput(['rev-parse', '--git-dir']) == null) {
    _fail("Not in a git repository");
  }

  var branches = <LocalBranch>[];
  var ahead = <int?>[];
  // Whether the working tree had uncommitted changes at the last load, for
  // the legend; the keys themselves check again.
  var dirty = false;
  // The branches checked out in a worktree (this one or another) with
  // uncommitted changes, untracked files included, at the last load.
  var changedBranches = <String>{};
  // The worktree each checked-out branch is in, at the last load.
  var worktrees = <String, String>{};
  // The local tags on each branch's commit, by branch name.
  var branchTags = <String, List<String>>{};
  final upstreams = <String>{};

  // The repository's pull requests by head branch: open ones, and the
  // newest merged (into any branch) and closed ones. Without gh (or a
  // GitHub remote) the PR columns stay empty.
  var prs = <String, BranchPr>{};
  var mergedPrs = <String, BranchPr>{};
  var closedPrs = <String, BranchPr>{};
  // Looks the pull requests up again, returning why it couldn't, if it
  // couldn't (keeping what it had).
  String? loadPrs() {
    final prList = _runGh(['pr', 'list', '--state', 'all', '--limit', '1000', '--json', branchPrFields]);
    if (prList.exitCode != 0) {
      final err = prList.stderr.toString().trim().split('\n').first;
      return 'Unable to look up pull requests${err.isEmpty ? '' : ': $err'}';
    }
    final json = prList.stdout.toString();
    try {
      prs = parsePrsByBranch(json, state: 'OPEN');
      mergedPrs = parsePrsByBranch(json, state: 'MERGED', newest: true);
      closedPrs = parsePrsByBranch(json, state: 'CLOSED', newest: true);
    } on FormatException {
      return 'Unable to read the pull requests gh returned';
    }
    return null;
  }

  print("Looking up pull requests...");
  final prError = loadPrs();
  if (prError != null) print("\x1b[33m$prError\x1b[0m");
  String prBranch(LocalBranch b) => b.remoteBranch.isEmpty ? b.name : b.remoteBranch;
  BranchPr? prFor(LocalBranch b) => prs[prBranch(b)];
  // A branch with an open pull request isn't treated as merged, even if an
  // earlier one from it was.
  BranchPr? mergedPrFor(LocalBranch b) => prFor(b) == null ? mergedPrs[prBranch(b)] : null;
  // The pull request to show for [b]: its open one, or else its newest
  // merged or closed one.
  BranchPr? shownPrFor(LocalBranch b) {
    final open = prFor(b);
    if (open != null) return open;
    final merged = mergedPrs[prBranch(b)];
    final closed = closedPrs[prBranch(b)];
    if (merged == null || closed == null) return merged ?? closed;
    return closed.number > merged.number ? closed : merged;
  }
  // The repository's default branch (such as main), which m never deletes,
  // or empty when origin doesn't say.
  final defaultBranch = (_gitOutput(['symbolic-ref', '--short', 'refs/remotes/origin/HEAD']) ?? '')
      .trim()
      .replaceFirst(RegExp(r'^origin/'), '');
  // Whether m can clean up after [b]'s merged pull request.
  String? branchCommit(LocalBranch b) => _gitOutput(['rev-parse', '--verify', '--quiet', 'refs/heads/${b.name}']);

  bool canCleanUp(LocalBranch b) {
    final merged = mergedPrFor(b);
    return merged != null && merged.base.isNotEmpty && merged.base != b.name && b.name != defaultBranch;
  }

  // Reads the branches, and how many commits each has that its remote
  // branch doesn't, returning the table to show.
  String load() {
    final originRefs = (_gitOutput(['for-each-ref', 'refs/remotes/origin', '--format=%(refname)']) ?? '')
        .split('\n')
        .where((l) => l.isNotEmpty)
        .toSet();
    final output = _executeGit(['for-each-ref', 'refs/heads', '--format=$localBranchFormat']);
    branches = parseLocalBranches(output, originRefs);
    dirty = _worktreeHasChanges();
    worktrees = _branchWorktrees();
    changedBranches = {
      for (final e in worktrees.entries)
        if (_worktreeHasUncommittedFiles(e.value)) e.key,
    };
    final tagsByCommit = parseTagsByCommit(_gitOutput(['for-each-ref', 'refs/tags', '--format=$tagRefFormat']) ?? '');
    branchTags = {
      for (final line in (_gitOutput(['for-each-ref', 'refs/heads', '--format=%(refname:lstrip=2)%09%(objectname)']) ?? '')
          .split('\n'))
        if (line.contains('\t')) line.split('\t')[0]: tagsByCommit[line.split('\t')[1]] ?? const [],
    };
    upstreams
      ..clear()
      ..addAll((_gitOutput(['for-each-ref', 'refs/heads', '--format=%(refname:lstrip=2)%09%(upstream)']) ?? '')
          .split('\n')
          .map((l) => l.split('\t'))
          .where((f) => f.length == 2 && f[1].isNotEmpty)
          .map((f) => f[0]));
    ahead = [
      for (final b in branches)
        b.onRemote ? int.tryParse(_gitOutput(['rev-list', '--count', '${b.remoteRef}..refs/heads/${b.name}']) ?? '') : null
    ];
    final table = TableBuilder()
      ..addColumn('branch', displayName: 'Branch')
      ..addColumn('remote', displayName: 'Remote')
      ..addColumn('ahead', displayName: 'Ahead')
      ..addColumn('tags', displayName: 'Tags')
      ..addColumn('pr', displayName: 'PR')
      ..addColumn('prBase', displayName: 'PR Base')
      ..addColumn('prStatus', displayName: 'PR Status');
    for (var i = 0; i < branches.length; i++) {
      final b = branches[i];
      final pr = shownPrFor(b);
      table.addRow({
        'branch': b.current ? '${b.name} (current)' : b.name,
        'remote': b.gone ? '${b.remote} (gone)' : b.remote,
        'ahead': ahead[i]?.toString() ?? '',
        'tags': (branchTags[b.name] ?? const []).join(', '),
        'pr': pr == null ? '' : terminalLink(pr.url, '#${pr.number}'),
        'prBase': pr?.base ?? '',
        'prStatus': pr?.status ?? '',
      });
    }
    return table.build();
  }

  final initial = load();
  if (branches.isEmpty) {
    print("No local branches");
    return;
  }

  _PickOutcome warn(String text) => _PickOutcome.message('\x1b[33m$text\x1b[0m');
  _PickOutcome error(String text) => _PickOutcome.message('\x1b[31m$text\x1b[0m');
  String commits(int n) => '$n commit${n == 1 ? '' : 's'}';

  // The keys that do something for the branch at [index].
  String hintFor(int index) {
    final b = branches[index];
    final unpushed = ahead[index] ?? 0;
    final blockedByChanges = b.current && dirty;
    return [
      '↑/↓ select',
      if (!b.current && !dirty && !worktrees.containsKey(b.name)) 'Enter checkout',
      if (!changedBranches.contains(b.name) && (!b.onRemote || unpushed > 0)) 'p push',
      if (b.name != _tagBranch && b.onRemote && unpushed == 0 && !blockedByChanges && prFor(b) == null)
        'r open pull request',
      if (b.name == _tagBranch && b.onRemote && unpushed == 0 && !(branchTags[b.name] ?? []).any(isVersionTag))
        't tag ${todayTagName(DateTime.now())}',
      if (prFor(b) != null) 'Ctrl+R review PR with Claude',
      if (canCleanUp(b) && !dirty) 'm clean up merged',
      if (shownPrFor(b) != null)
        'o open PR #${shownPrFor(b)!.number}'
      else if (b.onRemote)
        'o open on GitHub',
      if (!b.current && b.name != _tagBranch && !worktrees.containsKey(b.name)) 'Delete delete',
      'F5 refresh',
      'Esc exit',
    ].join(', ');
  }

  await _pickFromTable(
      initial,
      '↑/↓ select, Enter checkout, p push, r open pull request, Ctrl+R review PR with Claude, '
          'm clean up merged, o open on GitHub, Delete delete, F5 refresh, Esc exit',
      hintFor: hintFor,
      initialIndex: max(0, branches.indexWhere((b) => b.current)),
      (key, index) async {
    final branch = branches[index];
    final unpushed = ahead[index];

    _PickOutcome deleted() => _PickOutcome.message('\x1b[32mDeleted branch ${branch.name}\x1b[0m', table: load());

    switch (key) {
      case 'f5':
        final err = loadPrs();
        final table = load();
        if (branches.isEmpty) return _PickOutcome.finish(() async => print("No local branches"));
        return err == null
            ? _PickOutcome.message('\x1b[32mRefreshed\x1b[0m', table: table)
            : _PickOutcome.message('\x1b[33m$err\x1b[0m', table: table);

      case 'ctrl-r':
        final pr = prFor(branch);
        if (pr == null) return warn('${branch.name} has no open pull request');
        return _resumeOrClonePr(pr.key, pr.url, _reviewFolders(_reviewReposRoot()));

      case 'merged':
        final merged = mergedPrFor(branch);
        if (merged == null) {
          return warn(prFor(branch) != null
              ? '${branch.name} has an open pull request'
              : '${branch.name} has no merged pull request');
        }
        if (!canCleanUp(branch)) {
          return warn(branch.name == defaultBranch
              ? "${branch.name} is the default branch; it can't be cleaned up"
              : "Unable to tell which branch pull request #${merged.number} was merged into");
        }
        final base = merged.base;
        if (_worktreeHasChanges()) {
          return warn('The current branch has uncommitted changes; commit or stash them first');
        }
        final tip = _gitOutput(['rev-parse', 'refs/heads/${branch.name}']) ?? '';
        final changedSince = merged.headOid.isNotEmpty && tip != merged.headOid;
        return _PickOutcome.confirm([
          '${branch.name} was merged into $base by pull request #${merged.number}.',
          'Check out $base, pull --rebase, and delete ${branch.name}?',
          if (changedSince)
            '\x1b[31mWarning: ${branch.name} is not at the commit that was merged; '
                'commits made since will be lost\x1b[0m',
        ], () async {
          stdout.write('\x1b[1A\r\x1b[2K\x1b[2mgit switch $base ...\x1b[0m\n');
          final switched = Process.runSync('git', ['switch', base], stderrEncoding: utf8);
          if (switched.exitCode != 0) {
            return error(_gitErrorLine(switched.stderr.toString(), 'Unable to check out $base'));
          }
          stdout.write('\x1b[1A\r\x1b[2K\x1b[2mgit pull --rebase ...\x1b[0m\n');
          final pulled = Process.runSync('git', ['pull', '--rebase'],
              stderrEncoding: utf8, environment: {'GIT_TERMINAL_PROMPT': '0'});
          if (pulled.exitCode != 0) {
            return _PickOutcome.message(
                '\x1b[31mOn $base, but pull --rebase failed (${branch.name} not deleted): '
                '${_gitErrorLine(pulled.stderr.toString(), 'git pull failed')}\x1b[0m',
                table: load());
          }
          // -D: a squash or rebase merge leaves the branch looking unmerged.
          final deleted = Process.runSync('git', ['branch', '-D', branch.name], stderrEncoding: utf8);
          if (deleted.exitCode != 0) {
            return _PickOutcome.message(
                '\x1b[31mOn an up-to-date $base, but unable to delete ${branch.name}: '
                '${_gitErrorLine(deleted.stderr.toString(), 'git branch -D failed')}\x1b[0m',
                table: load());
          }
          return _PickOutcome.message(
              '\x1b[32mOn an up-to-date $base; deleted ${branch.name}\x1b[0m', table: load());
        });

      case 'enter':
        if (branch.current) return warn('Already on ${branch.name}');
        final worktree = _branchWorktrees()[branch.name];
        if (worktree != null) return warn('${branch.name} is checked out in ${_displayPath(worktree)}');
        if (_worktreeHasChanges()) {
          return warn('The current branch has uncommitted changes; commit or stash them first');
        }
        return _PickOutcome.finish(() async {
          final result = await Process.start('git', ['switch', branch.name], mode: ProcessStartMode.inheritStdio);
          exit(await result.exitCode);
        });

      case 'open':
        // The PR column's pull request when there is one, else the branch.
        final shown = shownPrFor(branch);
        if (shown != null) return _PickOutcome.message(_openInBrowser(shown.url));
        if (!branch.onRemote) return warn('${branch.name} is not on a remote');
        final remote = parseRemoteUrl(_gitOutput(['remote', 'get-url', branch.remoteName]) ?? '');
        if (remote == null) return warn('Unable to work out the URL of ${branch.remoteName}');
        return _PickOutcome.message(_openInBrowser(branchWebUrl(remote, branch.remoteBranch)));

      case 'tag':
        if (branch.name != _tagBranch) return warn('Only $_tagBranch can be tagged');
        if (!branch.onRemote) return warn('${branch.name} is not on a remote; push it first (p)');
        if (unpushed == null || unpushed > 0) {
          return warn(unpushed == null
              ? 'Unable to tell whether ${branch.name} has unpushed commits'
              : '${branch.name} has ${commits(unpushed)} not pushed to ${branch.remote}; push first (p)');
        }
        final commit = branchCommit(branch);
        if (commit == null) return error('Unable to find the commit ${branch.name} is on');
        final tagName = todayTagName(DateTime.now());
        // What origin has, since that's where the tag is going.
        final remoteTags = Process.runSync('git', ['ls-remote', '--tags', branch.remoteName, 'refs/tags/v*'],
            stdoutEncoding: utf8, stderrEncoding: utf8, environment: {'GIT_TERMINAL_PROMPT': '0'});
        if (remoteTags.exitCode != 0) {
          return error('Unable to check ${branch.remoteName}\'s tags: '
              '${_gitErrorLine(remoteTags.stderr.toString(), 'git ls-remote failed')}');
        }
        final tags = parseRemoteTags(remoteTags.stdout.toString());
        final existing = versionTagsOn(tags, commit);
        if (existing.isNotEmpty) {
          return warn('${branch.name} (${commit.substring(0, 7)}) is already tagged ${existing.join(', ')} '
              'on ${branch.remoteName}');
        }
        final remoteTag = tags[tagName];
        final short = commit.substring(0, 7);
        return _PickOutcome.confirm([
          'Tag ${branch.name} ($short) as \x1b[1m$tagName\x1b[0m and push it to ${branch.remoteName}?',
          if (remoteTag != null)
            '\x1b[33m$tagName is on ${remoteTag.substring(0, 7)} on ${branch.remoteName}; it will be moved\x1b[0m',
        ], () async {
          final tagged = Process.runSync('git', ['tag', '-f', tagName, commit], stderrEncoding: utf8);
          if (tagged.exitCode != 0) {
            return error(_gitErrorLine(tagged.stderr.toString(), 'Unable to create $tagName'));
          }
          stdout.write('\x1b[1A\r\x1b[2K\x1b[2mgit push -f ${branch.remoteName} $tagName ...\x1b[0m\n');
          final pushed = Process.runSync('git', ['push', '-f', branch.remoteName, 'refs/tags/$tagName'],
              stderrEncoding: utf8, environment: {'GIT_TERMINAL_PROMPT': '0'});
          if (pushed.exitCode != 0) {
            return _PickOutcome.message(
                '\x1b[31mTagged $tagName locally, but the push failed: '
                '${_gitErrorLine(pushed.stderr.toString(), 'git push failed')}\x1b[0m',
                table: load());
          }
          return _PickOutcome.message(
              '\x1b[32mTagged ${branch.name} ($short) $tagName and pushed it to ${branch.remoteName}\x1b[0m',
              table: load());
        });

      case 'pull-request':
        if (branch.name == _tagBranch) return warn("Pull requests aren't opened from $_tagBranch");
        if (!branch.onRemote) return warn('${branch.name} is not on a remote; push it first (p)');
        if (branch.current && _worktreeHasChanges()) {
          return warn('${branch.name} has uncommitted changes; commit them and push first');
        }
        if (unpushed != null && unpushed > 0) {
          return warn('${branch.name} has ${commits(unpushed)} not pushed to ${branch.remote}; push first (p)');
        }
        final remote = parseRemoteUrl(_gitOutput(['remote', 'get-url', branch.remoteName]) ?? '');
        if (remote == null) return warn('Unable to work out the URL of ${branch.remoteName}');
        return _PickOutcome.message(_openInBrowser(pullRequestWebUrl(remote, branch.remoteBranch)));

      case 'push':
        final worktree = _branchWorktrees()[branch.name];
        if (worktree != null && _worktreeHasUncommittedFiles(worktree)) {
          return warn('${branch.name} has uncommitted changes'
              '${branch.current ? '' : ' in ${_displayPath(worktree)}'}; commit or stash them first');
        }
        if (branch.onRemote && (unpushed ?? 0) == 0) {
          return warn('${branch.name} has nothing to push to ${branch.remote}');
        }
        final remoteName = branch.remoteName.isEmpty ? 'origin' : branch.remoteName;
        if (_gitOutput(['remote', 'get-url', remoteName]) == null) {
          return warn("There is no '$remoteName' remote to push ${branch.name} to");
        }
        final pushArgs = branchPushArgs(branch, 'origin', hasUpstream: upstreams.contains(branch.name));
        // Say what's happening over the message line while git runs.
        stdout.write('\x1b[1A\r\x1b[2K\x1b[2mgit ${pushArgs.join(' ')} ...\x1b[0m\n');
        final result = Process.runSync('git', pushArgs,
            stderrEncoding: utf8,
            // Fail instead of prompting for credentials: the terminal is in
            // single-key mode.
            environment: {'GIT_TERMINAL_PROMPT': '0'});
        if (result.exitCode != 0) {
          return error('Push failed: ${_gitErrorLine(result.stderr.toString(), 'git push failed')}');
        }
        final target = branch.remoteBranch.isEmpty ? branch.name : branch.remoteBranch;
        return _PickOutcome.message('\x1b[32mPushed ${branch.name} to $remoteName/$target\x1b[0m', table: load());

      case 'delete':
        if (branch.name == _tagBranch) return warn("$_tagBranch can't be deleted here");
        if (branch.current) return warn("${branch.name} is the current branch; it can't be deleted");
        final worktree = _branchWorktrees()[branch.name];
        if (worktree != null) {
          return warn("${branch.name} is checked out in ${_displayPath(worktree)}; it can't be deleted");
        }
        return _PickOutcome.confirm([
          'Delete branch ${branch.name}?',
          if (branch.remoteRef.isEmpty)
            '\x1b[31mWarning: it is not on a remote\x1b[0m'
          else if (branch.gone)
            '\x1b[31mWarning: its remote branch ${branch.remote} is gone\x1b[0m'
          else if (unpushed != null && unpushed > 0)
            '\x1b[31mWarning: ${commits(unpushed)} not pushed to ${branch.remote}\x1b[0m',
        ], () async {
          final result = Process.runSync('git', ['branch', '-d', branch.name], stderrEncoding: utf8);
          if (result.exitCode == 0) return deleted();
          final err = result.stderr.toString();
          if (!err.contains('not fully merged')) {
            return error(_gitErrorLine(err, 'Unable to delete ${branch.name}'));
          }
          return _PickOutcome.confirm([
            '${branch.name} is not fully merged.',
            '\x1b[31mIts unmerged commits will be lost. Delete it anyway?\x1b[0m',
          ], () async {
            final force = Process.runSync('git', ['branch', '-D', branch.name], stderrEncoding: utf8);
            if (force.exitCode == 0) return deleted();
            return error(_gitErrorLine(force.stderr.toString(), 'Unable to delete ${branch.name}'));
          });
        });
    }
    return null;
  });
}

void _printBranchesUsage() {
  print("Usage: gitty branches");
  print("");
  print("Lists the local branches, the current one marked, with each one's remote");
  print("branch (its upstream, or else origin's branch of the same name), how many");
  print("commits it has that the remote branch doesn't, the tags on its latest commit,");
  print("and its pull request, if any, with the branch it targets (or was merged into)");
  print("and its status: its open one, or else its newest merged or closed one (looked");
  print("up with gh). Pick one with the arrow keys (or j/k):");
  print("");
  print("  Enter   Check it out; refused while the current branch has uncommitted changes,");
  print("          and for a branch checked out in another worktree");
  print("  p       Push it, when it has commits its remote branch doesn't or no remote");
  print("          branch at all (then it is pushed to origin and tracks it there);");
  print("          refused while the worktree it is checked out in (this one or another)");
  print("          has uncommitted changes, untracked files included");
  print("  t       On main: tag it with today's date (vYYYY-MM-DD, as tag-today does)");
  print("          and push the tag, after confirming; refused while main has unpushed");
  print("          commits or its commit already has a version tag (v followed by a");
  print("          digit) on origin");
  print("  r       Open GitHub's page for creating a pull request from it (not main); refused");
  print("          until it is pushed, with no unpushed commits (and, for the current");
  print("          branch, no uncommitted changes)");
  print("  Ctrl+R  Review its open pull request with Claude, as Enter does in");
  print("          check-prs -i: run resume.sh in its ~/review-repos folder, or else");
  print("          clone it there with 'clone-pr --claude'");
  print("  m       For a branch whose pull request was merged: check out the branch");
  print("          it was merged into, pull --rebase, and delete the branch, after");
  print("          confirming (warns if it has moved since it was merged); refused");
  print("          while the current branch has uncommitted changes, and never offered");
  print("          for the repository's default branch");
  print("  o       Open its pull request (the one in the PR column, which is also a");
  print("          link in terminals that support them) in the browser,");
  print("          or when it has none, the branch on GitHub, when it is on a remote");
  print("  Delete  Delete it (not main, nor a branch checked out in another worktree) after");
  print("          confirming (warns about unpushed commits); a branch that");
  print("          is not fully merged needs a second confirmation");
  print("  F5      Refresh: look up the pull requests and read the branches again");
  print("  Esc, q  Exit");
}

/// Options for the `merge-local` command.
class MergeLocalOptions {
  final String newBranch;
  final List<String> branches;

  /// The commit message given with `-m`, or null for the default.
  final String? message;

  /// Pick the branches from a list (`-i`); [branches] are then preselected
  /// and [newBranch] may be empty.
  final bool interactive;
  final bool help;

  /// Set when the arguments could not be parsed.
  final String? error;

  const MergeLocalOptions(
      {this.newBranch = '',
      this.branches = const [],
      this.message,
      this.interactive = false,
      this.help = false,
      this.error});
}

/// Parses `merge-local` arguments: `<new-branch> <branch> <branch2> ...` plus
/// `-m <message>`, `-i` (also `--i`) and `-h`/`--help`. At least two distinct
/// branches to merge are required, except with `-i`, where the new branch and
/// the branches are both optional.
MergeLocalOptions parseMergeLocalArgs(List<String> args) {
  final positional = <String>[];
  String? message;
  var interactive = false;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '-h' || arg == '--help') {
      return const MergeLocalOptions(help: true);
    }
    if (arg == '-i' || arg == '--i') {
      interactive = true;
      continue;
    }
    if (arg == '-m' || arg == '--message') {
      if (i + 1 >= args.length || args[i + 1].trim().isEmpty) {
        return MergeLocalOptions(error: "Option '$arg' requires a message");
      }
      message = args[++i].trim();
      continue;
    }
    if (arg.startsWith('-') && arg.length > 1) {
      return MergeLocalOptions(error: "Unknown option '$arg'");
    }
    positional.add(arg);
  }
  if (positional.isEmpty && !interactive) {
    return const MergeLocalOptions(error: 'Please specify the new branch name and the branches to merge');
  }
  final branches = positional.skip(1).toList();
  if (branches.length < 2 && !interactive) {
    return const MergeLocalOptions(error: 'At least two branches to merge must be supplied');
  }
  final seen = <String>{};
  for (final branch in branches) {
    if (!seen.add(branch)) {
      return MergeLocalOptions(error: "Branch '$branch' is listed more than once");
    }
  }
  return MergeLocalOptions(
      newBranch: positional.isEmpty ? '' : positional.first,
      branches: branches,
      message: message,
      interactive: interactive);
}

/// The default commit message for merging [others] into [first].
String defaultMergeLocalMessage(String first, List<String> others) => 'Merge ${others.join(', ')} into $first';

/// Merges branches into a new branch without touching the working tree, the
/// index or the current branch: `git merge-tree` works out each merge in the
/// object database, and `git commit-tree` records one commit whose parents
/// are all the merged branches.
Future<void> _mergeLocalCommand(List<String> args) async {
  final options = parseMergeLocalArgs(args);
  if (options.help) {
    _printMergeLocalUsage();
    return;
  }
  if (options.error != null) {
    print("\x1b[31mError: ${options.error}\x1b[0m");
    _printMergeLocalUsage();
    exit(1);
  }

  if (_gitOutput(['rev-parse', '--git-dir']) == null) {
    _fail("Not in a git repository");
  }
  var newBranch = options.newBranch;
  if (newBranch.isEmpty) {
    stdout.write("Name of the new branch: ");
    newBranch = stdin.readLineSync()?.trim() ?? '';
    if (newBranch.isEmpty) {
      _fail("No branch name given");
    }
  }
  if (Process.runSync('git', ['check-ref-format', '--branch', newBranch]).exitCode != 0) {
    _fail("'$newBranch' is not a valid branch name");
  }
  if (_refExists('refs/heads/$newBranch')) {
    _fail("Branch '$newBranch' already exists");
  }
  for (final branch in options.branches) {
    if (!_refExists(branch)) {
      _fail("'$branch' is not a branch or commit");
    }
  }

  if (options.interactive) {
    await _pickBranchesToMerge(newBranch, options.branches, options.message);
    return;
  }
  _mergeLocal(newBranch, options.branches, options.message);
}

/// Creates [newBranch] from the first of [branches] with the rest merged in,
/// or exits with an error. Uses [message], or else the default message.
void _mergeLocal(String newBranch, List<String> branches, String? message) {
  final commits = <String>[];
  for (final branch in branches) {
    final commit = _gitOutput(['rev-parse', '--verify', '--quiet', '$branch^{commit}']);
    if (commit == null || commit.isEmpty) {
      _fail("'$branch' is not a branch or commit");
    }
    commits.add(commit);
  }
  final first = branches.first;
  message ??= defaultMergeLocalMessage(first, branches.sublist(1));

  // Merge one branch at a time. Each step after the first needs the previous
  // result as a commit; those intermediate commits are never referenced and
  // git eventually garbage-collects them.
  var current = commits.first;
  var currentName = first;
  String tree = '';
  for (var i = 1; i < commits.length; i++) {
    final branch = branches[i];
    print("Merging $branch...");
    final result = Process.runSync(
        'git', ['merge-tree', '--write-tree', '--name-only', '--no-messages', current, commits[i]],
        stdoutEncoding: utf8, stderrEncoding: utf8);
    final lines = result.stdout.toString().split('\n').where((l) => l.isNotEmpty).toList();
    if (result.exitCode == 1) {
      print("\x1b[31mError: Merging $branch into $currentName conflicts in:\x1b[0m");
      for (final file in lines.skip(1).toSet()) {
        print("  $file");
      }
      print("Nothing was created.");
      exit(1);
    }
    if (result.exitCode != 0 || lines.isEmpty) {
      print("\x1b[31mError: Unable to merge $branch into $currentName\x1b[0m");
      final err = result.stderr.toString().trim();
      if (err.isNotEmpty) print(err);
      exit(1);
    }
    tree = lines.first;
    if (i < commits.length - 1) {
      current = _executeGit(['commit-tree', tree, '-p', current, '-p', commits[i], '-m', 'merge-local intermediate'])
          .trim();
      currentName = '$currentName + $branch';
    }
  }

  final commit = _executeGit([
    'commit-tree',
    tree,
    for (final c in commits) ...['-p', c],
    '-m',
    message,
  ]).trim();
  _executeGit(['branch', newBranch, commit]);

  print("\x1b[32mCreated branch '$newBranch' at ${commit.substring(0, min(12, commit.length))}\x1b[0m: $message");
  print("Your working tree and current branch are unchanged. To use it: git checkout $newBranch");
}

/// Moves the item at [index] in [items] by [delta] places, returning its new
/// index. It does not move past either end.
int moveListItem<T>(List<T> items, int index, int delta) {
  final target = index + delta;
  if (index < 0 || index >= items.length || target < 0 || target >= items.length) return index;
  final item = items.removeAt(index);
  items.insert(target, item);
  return target;
}

/// The picker for `merge-local -i`: a list of the local branches, where
/// space selects or deselects one, above a table of the selected branches in
/// merge order, which Shift+↑/↓ reorders. F10 asks to confirm, then creates
/// [newBranch]. [preselected] starts out selected.
Future<void> _pickBranchesToMerge(String newBranch, List<String> preselected, String? message) async {
  const heads = 'refs/heads/';
  final all = <String>[];
  var current = '';
  for (final line in _executeGit(['for-each-ref', 'refs/heads', '--format=%(HEAD)%09%(refname)']).split('\n')) {
    final fields = line.split('\t');
    if (fields.length < 2 || !fields[1].startsWith(heads)) continue;
    final name = fields[1].substring(heads.length);
    all.add(name);
    if (fields[0] == '*') current = name;
  }
  if (all.length < 2) {
    _fail("There must be at least two local branches to merge");
  }
  final selected = [...preselected];

  final keys = _TerminalKeys.open();
  if (keys == null) {
    _fail("-i needs a terminal");
  }

  final screenLines = stdout.hasTerminal ? stdout.terminalLines : 24;
  var inSelected = false; // Which table the cursor is in.
  var listIndex = 0;
  var selIndex = 0;
  var top = 0;
  var note = '';
  var confirming = false;
  var drawn = 0;

  List<String> tableLines(TableBuilder table) => table.build().split('\n').where((l) => l.isNotEmpty).toList();
  String highlight(String line, bool on) => on ? '\x1b[7m$line\x1b[0m' : line;

  void draw() {
    final list = TableBuilder()
      ..addColumn('order', displayName: '#')
      ..addColumn('branch', displayName: 'Branch');
    for (final name in all) {
      final order = selected.indexOf(name);
      list.addRow({
        'order': order < 0 ? '' : '${order + 1}',
        'branch': name == current ? '$name (current)' : name,
      });
    }
    final listLines = tableLines(list);

    final chosen = <String>['\x1b[1mSelected branches\x1b[0m (merge order)'];
    if (selected.isEmpty) {
      chosen.add('\x1b[2m  none yet: press space on a branch to select it\x1b[0m');
    } else {
      final table = TableBuilder()
        ..addColumn('order', displayName: '#')
        ..addColumn('branch', displayName: 'Branch')
        ..addColumn('role', displayName: 'Role');
      for (var i = 0; i < selected.length; i++) {
        table.addRow({
          'order': '${i + 1}',
          'branch': selected[i],
          'role': i == 0 ? "base: $newBranch starts from it" : 'merged in',
        });
      }
      final lines = tableLines(table);
      chosen.addAll(lines.take(2));
      for (var i = 0; i < selected.length; i++) {
        chosen.add(highlight(lines[i + 2], inSelected && i == selIndex));
      }
    }

    final footer = confirming
        ? _confirmBox([
            'Create branch \x1b[1m$newBranch\x1b[0m from ${selected.first}',
            'and merge into it, in this order:',
            for (var i = 1; i < selected.length; i++) '  ${i + 1}. ${selected[i]}',
            'Message: ${message ?? defaultMergeLocalMessage(selected.first, selected.sublist(1))}',
          ])
        : [
            '\x1b[2m↑/↓ move, Tab switch table, Space select/deselect, Shift+↑/↓ (or K/J) reorder, '
                'F10 create $newBranch, Esc exit\x1b[0m',
            note,
          ];

    final visible = min(all.length, max(1, screenLines - 2 - 1 - chosen.length - footer.length - 1));
    if (listIndex < top) top = listIndex;
    if (listIndex >= top + visible) top = listIndex - visible + 1;
    if (top + visible > all.length) top = max(0, all.length - visible);

    final out = StringBuffer();
    if (drawn > 0) out.write('\x1b[${drawn}A');
    out.write('\r\x1b[J');
    final lines = [
      ...listLines.take(2),
      for (var i = top; i < top + visible; i++) highlight(listLines[i + 2], !inSelected && i == listIndex),
      '',
      ...chosen,
      ...footer,
    ];
    for (final line in lines) {
      out.write('$line\n');
    }
    drawn = lines.length;
    stdout.write(out);
  }

  stdout.write('\n\x1b[?25l');
  var create = false;
  try {
    for (;;) {
      draw();
      final key = keys.next();
      if (key == null) continue;
      if (confirming) {
        confirming = false;
        if (key == 'yes') {
          create = true;
          return;
        }
        note = 'Not created';
        continue;
      }
      note = '';
      switch (key) {
        case 'escape':
        case 'quit':
          return;
        case 'up':
          if (inSelected) {
            if (selIndex > 0) {
              selIndex--;
            } else {
              inSelected = false;
              listIndex = all.length - 1;
            }
          } else if (listIndex > 0) {
            listIndex--;
          }
        case 'down':
          if (inSelected) {
            if (selIndex < selected.length - 1) selIndex++;
          } else if (listIndex < all.length - 1) {
            listIndex++;
          } else if (selected.isNotEmpty) {
            inSelected = true;
            selIndex = 0;
          }
        case 'tab':
          if (inSelected || selected.isNotEmpty) {
            inSelected = !inSelected;
            selIndex = min(selIndex, selected.length - 1);
          }
        case 'toggle':
        case 'enter':
          if (inSelected) {
            selected.removeAt(selIndex);
            if (selected.isEmpty) {
              inSelected = false;
            } else {
              selIndex = min(selIndex, selected.length - 1);
            }
          } else {
            final name = all[listIndex];
            if (!selected.remove(name)) selected.add(name);
          }
        case 'shift-up':
        case 'shift-down':
          if (inSelected) {
            selIndex = moveListItem(selected, selIndex, key == 'shift-up' ? -1 : 1);
          } else {
            note = '\x1b[33mTab to the selected branches to reorder them\x1b[0m';
          }
        case 'f10':
          if (selected.length < 2) {
            note = '\x1b[33mSelect at least two branches first\x1b[0m';
          } else {
            confirming = true;
          }
      }
    }
  } finally {
    keys.close();
    stdout.write('\x1b[?25h');
    if (create) {
      _mergeLocal(newBranch, selected, message);
    }
  }
}

void _printMergeLocalUsage() {
  print("Usage: gitty merge-local [-m <message>] <new-branch> <branch> <branch2> ...");
  print("       gitty merge-local -i [-m <message>] [<new-branch> [<branch> ...]]");
  print("");
  print("Creates <new-branch> from <branch> with each further branch merged into it,");
  print("as a single merge commit whose parents are all the branches. Your working");
  print("tree, index and current branch are not touched. At least two branches to");
  print("merge must be given. If any merge conflicts, it lists the conflicting files");
  print("and creates nothing.");
  print("");
  print("Options:");
  print("  -m <message>  Commit message (default: 'Merge <branch2>, ... into <branch>')");
  print("  -i, --i       Pick the branches from a list of local branches instead");
  print("                (any given are preselected; asks for <new-branch> if missing):");
  print("                  ↑/↓       move, flowing between the list and the selected table");
  print("                  Tab       switch between the list and the selected table");
  print("                  Space     select or deselect a branch (Enter does too)");
  print("                  Shift+↑/↓ in the selected table, move a branch up or down");
  print("                            the merge order (K/J do too); the first is the base");
  print("                  F10       with two or more selected, confirm and create");
  print("                  Esc, q    exit without creating anything");
}

/// Options for the `squash` command.
class SquashOptions {
  final String message;
  final String? base;
  final bool force;
  final bool help;

  /// Set when the arguments could not be parsed; [message] is then empty.
  final String? error;

  SquashOptions({this.message = '', this.base, this.force = false, this.help = false, this.error});
}

/// Parses `squash` arguments: any number of message words plus the options
/// `--base <branch>`, `-f`/`--force` and `-h`/`--help`. `-m`/`-am` are ignored
/// so that a `git commit`-style invocation also works.
SquashOptions parseSquashArgs(List<String> args) {
  final words = <String>[];
  String? base;
  var force = false;

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    switch (arg) {
      case '-h':
      case '--help':
        return SquashOptions(help: true);
      case '-f':
      case '--force':
        force = true;
        break;
      case '-m':
      case '-am':
        break;
      case '--base':
        if (i + 1 >= args.length) {
          return SquashOptions(error: "Option '--base' requires a branch name");
        }
        base = args[++i];
        break;
      default:
        if (arg.startsWith('--base=')) {
          base = arg.substring('--base='.length);
          if (base.isEmpty) {
            return SquashOptions(error: "Option '--base' requires a branch name");
          }
          break;
        }
        if (arg.startsWith('-') && arg.length > 1) {
          return SquashOptions(error: "Unknown option '$arg'");
        }
        words.add(arg);
    }
  }

  final message = words.join(' ').trim();
  if (message.isEmpty) {
    return SquashOptions(error: 'Please specify a commit message');
  }
  return SquashOptions(message: message, base: base, force: force);
}

/// Returns true if [ref] resolves to a commit in this repository.
bool _refExists(String ref) {
  final result = Process.runSync('git', ['rev-parse', '--verify', '--quiet', '$ref^{commit}']);
  return result.exitCode == 0;
}

/// Finds the branch the current branch was cut from: the upstream of the
/// current branch if it is a different branch, otherwise the first of
/// `main`/`master` that exists locally.
String? _findBaseBranch(String currentBranch) {
  final upstream = Process.runSync('git', ['rev-parse', '--abbrev-ref', '--symbolic-full-name', '@{upstream}'],
      stdoutEncoding: utf8);
  if (upstream.exitCode == 0) {
    final name = upstream.stdout.toString().trim();
    // The upstream of a pushed branch is itself; that is no help as a base.
    if (name.isNotEmpty && !name.endsWith('/$currentBranch')) {
      return name;
    }
  }

  for (final candidate in ['main', 'master']) {
    if (candidate != currentBranch && _refExists(candidate)) {
      return candidate;
    }
  }
  return null;
}

void _squashCommand(List<String> args) {
  final options = parseSquashArgs(args);
  if (options.help) {
    _printSquashUsage();
    return;
  }
  if (options.error != null) {
    print("\x1b[31mError: ${options.error}\x1b[0m");
    _printSquashUsage();
    exit(1);
  }

  final currentBranch = _executeGit(['branch', '--show-current']).trim();
  if (currentBranch.isEmpty) {
    print("\x1b[31mError: Not on any branch (detached HEAD)\x1b[0m");
    exit(1);
  }

  final base = options.base ?? _findBaseBranch(currentBranch);
  if (base == null) {
    print("\x1b[31mError: Unable to determine the base branch for '$currentBranch'\x1b[0m");
    print("Use 'gitty squash --base <branch> <message>' to specify it");
    exit(1);
  }
  if (base == currentBranch) {
    print("\x1b[31mError: Base branch and current branch are both '$currentBranch'\x1b[0m");
    exit(1);
  }
  if (!_refExists(base)) {
    print("\x1b[31mError: Base branch '$base' not found\x1b[0m");
    exit(1);
  }

  // Refuse to fold uncommitted work into the squashed commit.
  final dirty = _getGitStatus().where((s) => !s.isUntracked).toList();
  if (dirty.isNotEmpty) {
    print("\x1b[31mError: There are uncommitted changes:\x1b[0m");
    for (var status in dirty) {
      print("  \x1b[31m• ${status.path}\x1b[0m");
    }
    print("Commit or stash them before squashing");
    exit(1);
  }

  final mergeBase = _executeGit(['merge-base', base, 'HEAD']).trim();
  final commits = _executeGit(['log', '--format=%h %s', '$mergeBase..HEAD'])
      .split('\n')
      .where((l) => l.trim().isNotEmpty)
      .toList();

  if (commits.isEmpty) {
    print("\x1b[33mNo commits on '$currentBranch' since '$base' - nothing to squash\x1b[0m");
    return;
  }
  if (commits.length == 1) {
    print("\x1b[33mOnly one commit on '$currentBranch' since '$base' - nothing to squash\x1b[0m");
    print("  ${commits[0]}");
    return;
  }

  print("Squashing ${commits.length} commits on \x1b[32m$currentBranch\x1b[0m since \x1b[32m$base\x1b[0m:");
  for (var commit in commits) {
    print("  $commit");
  }
  print("Into: \x1b[32m${options.message}\x1b[0m");

  if (!options.force) {
    if (!promptYes("Squash these ${commits.length} commits")) {
      print("Squash cancelled");
      return;
    }
  }

  _executeGit(['reset', '--soft', mergeBase]);
  final result = Process.runSync('git', ['commit', '-m', options.message], stdoutEncoding: utf8);
  if (result.exitCode != 0) {
    print("\x1b[31mError: Git commit failed\x1b[0m");
    print(result.stderr);
    print("The branch has been soft reset to $mergeBase; your changes are staged.");
    exit(1);
  }

  print("\x1b[32mSquashed ${commits.length} commits into one\x1b[0m");
  print(result.stdout);
  print("Note: history was rewritten; a pushed branch needs 'git push --force-with-lease'");
}

void _printSquashUsage() {
  print("Usage: gitty squash <message> [--base <branch>] [-f]");
  print("");
  print("Squashes the commits the current branch has since its base branch into a");
  print("single commit with the given message. Does nothing if there is only one.");
  print("");
  print("Options:");
  print("  --base <branch>   Branch to squash against (default: upstream, else main/master)");
  print("  -f, --force       Skip the confirmation prompt");
}

void _printUsage() {
  print("Usage: gitty <command> [options]");
  print("");
  print("Commands:");
  print("  status                              Check staging status");
  print("  stage                               Stage changes");
  print("  add <file1> [file2] ...             Add files to project allowlist");
  print("  rm <file1> [file2] ...              Remove files from project allowlist");
  print("  commit <message>                    Commit staged changes");
  print("  tag-today                           Create/update tag for today (vYYYY-MM-DD). Pushes to origin.");
  print("  snapshot                            Create a snapshot branch (snapshots/YYYY-MM-DD). Pushes to origin.");
  print("  move-tag <tag-name>                 Move specified tag to current commit");
  print("  clone-pr <pr-url> [--dir <dir>]     Clone a PR into ~/review-repos/<author>/<owner>/PR-<num>/<repo> (requires gh)");
  print("           [--claude]                 ...then run claude in it (writes ../resume.sh)");
  print("  clone-branch [-d] [--claude]        Clone the current (pushed) branch into ~/review-repos/local/<owner>/<branch>/<repo>");
  print("  pr-review-check [--prune | -i]      Show the status of each PR cloned under ~/review-repos (requires gh)");
  print("                  [--author <name>]   ...only PRs whose author contains <name> (any case)");
  print("                  [--force-prune]     ...prune without asking");
  print("  check-prs [-i]                      List open PRs waiting on your review, across all orgs (requires gh)");
  print("            [--author <name>]         ...only PRs whose author contains <name> (any case)");
  print("            [--mine]                  ...your own open PRs instead");
  print("            [--draft]                 ...your own open draft PRs instead");
  print("            [--show-ignored]          ...list (and un-ignore) the repos hidden with 'i' in -i");
  print(
    "  branches                            Pick a local branch to check out, push, open a PR for, review, clean up, or delete",
  );
  print(
    "  merge-local <new> <b1> <b2> ...     Create branch <new> merging <b1>, <b2>, ... without touching the working tree",
  );
  print("              [-i]                   ...pick and order the branches from a list");
  print("  squash <message> [--base <branch>]  Squash the current branch's commits into one");
  print("  projects <action>                   Manage projects");
  print("");
  print("Project actions:");
  print("  projects add                        Add current directory as project");
  print("  projects list                       List all configured projects");
  print("  projects get                        Show current project allowlist");
  print("  projects rm [-f]                    Remove current project from tracking");
  print("");
}

void process(List<String> args) {
  if (args.isEmpty) {
    _printUsage();
    return;
  }

  final command = args[0];
  final commandArgs = args.skip(1).toList();

  switch (command) {
    case 'stage':
      _stageCommand(true, commandArgs);
      break;

    case 'status':
      _stageCommand(false, commandArgs);
      break;

    case 'add':
      _addCommand(commandArgs);
      break;
    case 'rm':
      _rmCommand(commandArgs);
      break;
    case 'commit':
      _commitCommand(commandArgs);
      break;
    case 'projects':
      _projectsCommand(commandArgs);
      break;
    case 'move-tag':
      _moveTagCommand(commandArgs);
      break;
    case 'tag-today':
      tagTodayCommand(commandArgs);
      break;
    case 'snapshot':
      snapshotCommand(commandArgs);
      break;
    case 'clone-pr':
      _clonePrCommand(commandArgs);
      break;
    case 'clone-branch':
      _cloneBranchCommand(commandArgs);
      break;
    case 'pr-review-check':
      _prReviewCheckCommand(commandArgs);
      break;
    case 'check-prs':
      _checkPrsCommand(commandArgs);
      break;
    case 'branches':
      _branchesCommand(commandArgs);
      break;
    case 'merge-local':
      _mergeLocalCommand(commandArgs);
      break;
    case 'squash':
      _squashCommand(commandArgs);
      break;

    default:
      print("\x1b[31mError: Unknown command '$command'\x1b[0m");
      _printUsage();
      exit(1);
  }
}
