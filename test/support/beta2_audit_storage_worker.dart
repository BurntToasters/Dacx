import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:dacx/services/storage_file_lock.dart';

const _workerFlag = 'DACX_BETA2_AUDIT_WORKER';
const _scratchEnv = 'DACX_BETA2_AUDIT_SCRATCH';
const _scratchRootEnv = 'DACX_BETA2_AUDIT_SCRATCH_ROOT';
const _scratchTokenEnv = 'DACX_BETA2_AUDIT_SCRATCH_TOKEN';
const _scenarioEnv = 'DACX_BETA2_AUDIT_SCENARIO';
const _targetEnv = 'DACX_BETA2_AUDIT_TARGET';
const _lockDirEnv = 'DACX_BETA2_AUDIT_LOCK_DIR';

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
      'beta2 audit storage worker requires $_workerFlag, $_scratchEnv, '
      '$_scratchRootEnv, $_scenarioEnv, and $_scratchTokenEnv.',
    );
    exit(64);
  }

  final scratch = Directory(scratchPath).absolute;
  if (!_isExplicitScratch(scratch, Directory(scratchRoot), token)) {
    stderr.writeln(
      'beta2 audit storage worker refuses to run outside an explicit test '
      'scratch.',
    );
    exit(65);
  }

  try {
    final details = await _dispatch(scenario);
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
  final marker = File(p.join(scratch.path, '.dacx-beta2-audit-scratch'));
  return marker.existsSync() && marker.readAsStringSync().trim() == token;
}

Future<Map<String, Object?>> _dispatch(String scenario) async {
  switch (scenario) {
    case 'clear-recents':
      return _clearRecents();
    default:
      throw StateError('Unknown beta2 audit storage scenario: $scenario');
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

Future<Map<String, Object?>> _clearRecents() async {
  final target = _target();
  final map = await AtomicJsonFile(target, lockDirectory: _lockDirectory())
      .mutate((current) {
        current.remove('flutter.recent_files');
      });
  return <String, Object?>{'keys': map.keys.toList()..sort()};
}

void _writeResult(
  Directory scratch,
  String scenario,
  Map<String, Object?> result,
) {
  final file = File(p.join(scratch.path, 'result-beta2-audit-$scenario.json'));
  file.writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(result)}\n',
    flush: true,
  );
}
