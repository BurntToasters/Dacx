/// Removes private parts from log text. A path keeps its file name, a web
/// address keeps its server and path. Where the end of a path is unclear, more
/// is removed, never less.
abstract final class LogRedactor {
  /// Addresses that name files, so they are cut like paths.
  static const _pathSchemes = {'file', 'smb', 'afp', 'nfs', 'ftp', 'sftp'};

  static const _pathStart = r'(?:[A-Za-z]:[\\/]|\\\\|~?/(?![/\s]))';

  /// Group 1 is an address, the rest is the start of a path. A path does not
  /// start inside a word, so `3/4` and `package:dacx/a.dart` stay. Only a drive
  /// with a backslash is always one.
  static final _start = RegExp(
    r'([a-z][a-z0-9+.-]*://)|[a-z]:\\'
    '|(?<![\\w/\\\\.~%-])$_pathStart',
    caseSensitive: false,
  );

  /// Where a path ends because the next path or address begins.
  static final _nextStart = RegExp(
    r'(?:[a-z][a-z0-9+.-]*://)'
    '|(?<=[\\s,;|(\\[{<=][\'"]?)$_pathStart',
    caseSensitive: false,
  );

  /// An address ends at a space or quote, or where a list has the next one.
  static final _address = RegExp(
    r'''[a-z][a-z0-9+.-]*://(?:(?![,;|'")\]]+[a-z][a-z0-9+.-]*://)[^\s"<>])*''',
    caseSensitive: false,
  );
  static final _addressTail = RegExp(r'''[,;:.)\]}'|]+$''');

  /// These never belong to a path, or end it in an error message.
  static final _pathEnd = RegExp(r'["<>|\n]|:\s');

  /// These may belong to a folder name, but end the file name.
  static final _nameEnd = RegExp(r"[,;'()]");
  static final _separator = RegExp(r'[\\/]');
  static final _wordStart = RegExp(r'\w');

  static bool isAddress(String value) =>
      _address.matchAsPrefix(value.trimLeft()) != null;

  static final _onePath = RegExp('^\\s*$_pathStart[^\\n]*\$');

  /// True for one line that starts as a path.
  static bool isPath(String value) => _onePath.hasMatch(value);

  static String text(String value) {
    final out = StringBuffer();
    var at = 0;
    while (true) {
      final start = _start.allMatches(value, at).firstOrNull;
      if (start == null) break;
      out.write(value.substring(at, start.start));
      final scheme = start.group(1);
      if (scheme != null &&
          !_pathSchemes.contains(
            scheme.substring(0, scheme.length - 3).toLowerCase(),
          )) {
        final match = _address.matchAsPrefix(value, start.start)!.group(0)!;
        final found = match.replaceFirst(_addressTail, '');
        out.write(address(found));
        at = start.start + found.length;
      } else {
        at = _endOfPath(value, start.start, start.end);
        out.write(path(value.substring(start.start, at)));
      }
    }
    out.write(value.substring(at));
    return out.toString();
  }

  /// [value] as a whole is one path.
  static String path(String value) {
    final segments = value
        .trim()
        .split(_separator)
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) return '<path:path>';
    final parent = segments.length < 2
        ? ''
        : segments[segments.length - 2].toLowerCase();
    // The name of a home folder is the name of the user.
    final isHome = parent == 'users' || parent == 'home';
    final name = isHome ? '~' : segments.last.split('@').last;
    return '<path:$name>';
  }

  /// [value] as a whole is one address.
  static String address(String value) {
    final trimmed = value.trim();
    final hostStart = trimmed.indexOf('://') + 3;
    if (hostStart < 3) return trimmed;
    final scheme = trimmed.substring(0, hostStart);
    if (_pathSchemes.contains(
      scheme.substring(0, scheme.length - 3).toLowerCase(),
    )) {
      return path(trimmed);
    }
    var rest = trimmed.substring(hostStart);
    var server = rest.split(RegExp('[/?#]')).first;
    // `name:pass/word@server`: the password was not encoded.
    if (!server.contains('@') &&
        server.contains(':') &&
        !RegExp(r'^(?:\[[^\]]*\]|[^:]*)(?::\d*)?$').hasMatch(server)) {
      server = rest;
    }
    rest = rest.substring(server.lastIndexOf('@') + 1);
    // An address inside this one, as in `https://proxy/https://name:pass@host`.
    final inner = _address.allMatches(rest).firstOrNull;
    if (inner != null) {
      return '$scheme${address('x://${rest.substring(0, inner.start)}').substring(4)}'
          '${address(rest.substring(inner.start))}';
    }
    final cut = rest.indexOf(RegExp('[?#;]'));
    if (cut >= 0) rest = '${rest.substring(0, cut + 1)}<redacted>';
    return '$scheme$rest';
  }

  static int _endOfPath(String value, int start, int bodyStart) {
    final quote = start == 0 ? '' : value[start - 1];
    if (quote == "'" || quote == '"') {
      final end = _endOfQuoted(value, bodyStart, quote);
      if (end != null) return end;
    }
    var end = value.length;
    for (final stop in [_pathEnd, _nextStart]) {
      final match = stop.allMatches(value, bodyStart).firstOrNull;
      if (match != null && match.start < end) end = match.start;
    }
    // The last separator is still part of the path, whatever stands before it.
    var name = bodyStart;
    for (final match in _separator.allMatches(
      value.substring(bodyStart, end),
    )) {
      name = bodyStart + match.end;
    }
    final nameEnd = value.substring(name, end).indexOf(_nameEnd);
    if (nameEnd >= 0) end = name + nameEnd;
    while (end > bodyStart && _isOutside(value, name, end)) {
      end--;
    }
    return end;
  }

  /// True when the character before [end] is a space, or closes a bracket that
  /// was not opened in the file name.
  static bool _isOutside(String value, int name, int end) {
    final last = value[end - 1];
    if (last.trim().isEmpty) return true;
    final open = switch (last) {
      ']' => '[',
      '}' => '{',
      _ => null,
    };
    return open != null &&
        (name >= end || !value.substring(name, end).contains(open));
  }

  /// The closing quote, or null when no quote clearly closes the path. A quote
  /// inside a word, or with more of the path after it, is an apostrophe.
  static int? _endOfQuoted(String value, int from, String quote) {
    final newLine = value.indexOf('\n', from);
    final line = value.substring(0, newLine < 0 ? value.length : newLine);
    for (
      var at = line.indexOf(quote, from);
      at >= 0;
      at = line.indexOf(quote, at + 1)
    ) {
      if (_wordStart.matchAsPrefix(line, at + 1) != null) continue;
      final separator = line.indexOf(_separator, at + 1);
      if (separator < 0) return at;
      final nextQuote = line.indexOf(quote, at + 1);
      if (nextQuote >= 0 && nextQuote < separator) return at;
      final next = _nextStart.allMatches(line, at + 1).firstOrNull;
      if (next != null && next.start <= separator) return at;
    }
    return null;
  }
}
