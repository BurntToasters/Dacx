import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:dacx/services/resume_position_file_store.dart';
import 'package:dacx/services/storage_file_lock.dart';

const _workerFlag = 'DACX_BETA2_WORKER';
const _scratchEnv = 'DACX_BETA2_SCRATCH';
const _scratchRootEnv = 'DACX_BETA2_SCRATCH_ROOT';
const _scratchTokenEnv = 'DACX_BETA2_SCRATCH_TOKEN';
const _scenarioEnv = 'DACX_BETA2_SCENARIO';
const _targetEnv = 'DACX_BETA2_TARGET';
const _lockDirEnv = 'DACX_BETA2_LOCK_DIR';

Future<void> main() async {
  final scratchPath = Platform.environment[_scratchEnv];
  final scratchRoot = Platform.environment[_scratchRootEnv];
  final scenario = Platform.environment[_scenarioEnv];
  final token = Platform.environment[_scratchTokenEnv];
  if (Platform.environment[_workerFlag] != '1' ||
      scratchPath == null ||
      scratchRoot == null ||
      scenario == null ||
      token == null) {
    stderr.writeln(
      'beta2 storage worker requires $_workerFlag, $_scratchEnv, '
      '$_scratchRootEnv, $_scenarioEnv, and $_scratchTokenEnv.',
    );
    exit(64);
  }

  final scratch = Directory(scratchPath).absolute;
  if (!_isExplicitScratch(scratch, Directory(scratchRoot), token)) {
    stderr.writeln(
      'beta2 storage worker refuses to run outside an explicit test scratch.',
    );
    exit(65);
  }

  try {
    final details = await _dispatch(scenario, scratch);
    _writeResult(scratch, scenario, {'ok': true, ...details});
  } catch (error, stack) {
    _writeResult(scratch, scenario, {
      'ok': false,
      'error': error.toString(),
      'stack': stack.toString(),
    });
    exit(1);
  }
}

// Validate against the parent-supplied test root, not the child's
// Directory.systemTemp: S1 intentionally points TMPDIR inside the shared
// scratch to prove sidecar placement is independent of temp directories.
bool _isExplicitScratch(
  Directory scratch,
  Directory scratchRoot,
  String token,
) {
  String canonical(Directory directory) {
    try {
      return p.normalize(directory.resolveSymbolicLinksSync());
    } catch (_) {
      return p.normalize(directory.absolute.path);
    }
  }

  final root = canonical(scratchRoot);
  final path = canonical(scratch);
  final underRoot =
      path == root || path.startsWith('$root${Platform.pathSeparator}');
  if (!underRoot) return false;
  final marker = File(p.join(scratch.path, '.dacx-beta2-scratch'));
  return marker.existsSync() && marker.readAsStringSync().trim() == token;
}

Future<Map<String, Object?>> _dispatch(
  String scenario,
  Directory scratch,
) async {
  switch (scenario) {
    case 'prefs-holder':
      return _prefsHolder(scratch);
    case 'prefs-writer':
      return _prefsWriter(scratch);
    case 'prefs-bulk-writer':
      return _prefsBulkWriter(scratch);
    case 'resume-writer':
      return _resumeWriter(scratch);
    case 'resume-stale':
      return _resumeStale(scratch);
    case 'resume-clear-during-save':
      return _resumeClearDuringSave(scratch);
    default:
      throw StateError('Unknown beta2 storage scenario: $scenario');
  }
}

String? _lockDirectory() {
  final fromEnv = Platform.environment[_lockDirEnv];
  if (fromEnv == null || fromEnv.isEmpty) return null;
  return fromEnv;
}

File _target() {
  final target = Platform.environment[_targetEnv];
  if (target == null || target.isEmpty) {
    throw StateError('$_targetEnv is required.');
  }
  return File(target);
}

Future<Map<String, Object?>> _prefsHolder(Directory scratch) async {
  final target = _target();
  final json = AtomicJsonFile(target, lockDirectory: _lockDirectory());
  await json.withLock(() async {
    final map = AtomicJsonFile.decode(target);
    map['flutter.a'] = 'a';
    _signal(scratch, 'a-held');
    await _waitFor(scratch, 'b-started');
    // Keep the lock long enough for a writer that ignores the sidecar to
    // read the pre-holder file and race its rename.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    AtomicJsonFile.writeAtomically(target, map);
  });
  return <String, Object?>{
    'keys': AtomicJsonFile.decode(target).keys.toList()..sort(),
  };
}

Future<Map<String, Object?>> _prefsWriter(Directory scratch) async {
  final target = _target();
  _signal(scratch, 'b-started');
  final json = AtomicJsonFile(target, lockDirectory: _lockDirectory());
  final map = await json.mutate((current) {
    current['flutter.b'] = 'b';
  });
  return <String, Object?>{'keys': map.keys.toList()..sort()};
}

Future<Map<String, Object?>> _prefsBulkWriter(Directory scratch) async {
  final prefix = Platform.environment['DACX_BETA2_PREFIX'] ?? 'c';
  final count =
      int.tryParse(Platform.environment['DACX_BETA2_COUNT'] ?? '') ?? 10;
  await _waitFor(scratch, 'bulk-start');
  final json = AtomicJsonFile(_target(), lockDirectory: _lockDirectory());
  final map = await json.mutate((current) {
    for (var i = 0; i < count; i++) {
      current['flutter.$prefix$i'] = '$prefix$i';
    }
  });
  return <String, Object?>{'keys': map.keys.toList()..sort()};
}

Future<Map<String, Object?>> _resumeWriter(Directory scratch) async {
  final store = FileResumePositionStore(
    _target().path,
    lockDirectory: _lockDirectory(),
  );
  final prefix = Platform.environment['DACX_BETA2_PREFIX'] ?? 'a';
  final count =
      int.tryParse(Platform.environment['DACX_BETA2_COUNT'] ?? '') ?? 20;
  await _waitFor(scratch, 'start');
  final base = DateTime.now().millisecondsSinceEpoch;
  final entries = <String, ResumeEntry>{
    for (var i = 0; i < count; i++)
      '/m/$prefix$i.mp3': ResumeEntry(
        positionMs: (i + 1) * 1000,
        lastAccessMs: base + i,
      ),
  };
  await store.save(entries);
  return <String, Object?>{'keys': store.load().keys.toList()..sort()};
}

Future<Map<String, Object?>> _resumeStale(Directory scratch) async {
  final store = FileResumePositionStore(
    _target().path,
    lockDirectory: _lockDirectory(),
  );
  final staleKey = Platform.environment['DACX_BETA2_STALE_KEY'];
  final freshKey = Platform.environment['DACX_BETA2_FRESH_KEY'];
  if (staleKey == null || freshKey == null) {
    throw StateError('stale and fresh resume keys are required.');
  }
  final loaded = store.load();
  _signal(scratch, 'stale-loaded');
  await _waitFor(scratch, 'clear-done');
  final now = DateTime.now().millisecondsSinceEpoch;
  await store.touch({
    staleKey: ResumeEntry(positionMs: 12345, lastAccessMs: now),
  });
  await store.save({
    freshKey: ResumeEntry(positionMs: 67890, lastAccessMs: now + 1),
  });
  return <String, Object?>{
    'loaded': loaded.keys.toList()..sort(),
    'keys': store.load().keys.toList()..sort(),
  };
}

Future<Map<String, Object?>> _resumeClearDuringSave(Directory scratch) async {
  final store = FileResumePositionStore(
    _target().path,
    lockDirectory: _lockDirectory(),
  );
  final now = DateTime.now().millisecondsSinceEpoch;
  _signal(scratch, 'save-started');
  final save = store.save({
    '/m/inflight.mp3': ResumeEntry(positionMs: 45000, lastAccessMs: now),
  });
  // Register the clear after the save in the same-process lock queue while
  // the parent still holds the cross-process sidecar lock.
  await Future<void>.delayed(Duration.zero);
  final clear = store.clear();
  await save;
  await clear;
  return <String, Object?>{'keys': store.load().keys.toList()..sort()};
}

void _signal(Directory scratch, String name) {
  File(p.join(scratch.path, name)).writeAsStringSync('1');
}

Future<void> _waitFor(
  Directory scratch,
  String name, {
  Duration timeout = const Duration(seconds: 60),
}) async {
  final marker = File(p.join(scratch.path, name));
  final deadline = DateTime.now().add(timeout);
  while (!marker.existsSync()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Timed out waiting for $name', timeout);
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void _writeResult(
  Directory scratch,
  String scenario,
  Map<String, Object?> result,
) {
  final role = Platform.environment['DACX_BETA2_ROLE'];
  final name = role == null || role.isEmpty ? scenario : '$scenario-$role';
  final file = File(p.join(scratch.path, 'result-$name.json'));
  file.writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(result)}\n',
    flush: true,
  );
}
