import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show TextEditingValue;
import 'project.dart';
import 'gateway.dart';
import 'transport.dart';

// Navigation hints only. Never retain page data, Git versions, access
// decisions, pending writes or mutation targets.
class TabPosition {
  const TabPosition(
    this.request,
    this.search,
    this.pixels,
    this.lastPage,
    this.anchor, {
    this.trail = const [],
    this.document,
  });
  final List<ProjectHop> trail;
  final DocumentPosition? document;

  TabPosition withTrail(List<ProjectHop> parents) => TabPosition(
    request,
    search,
    pixels,
    lastPage,
    anchor,
    document: document,
    trail: List.unmodifiable(parents),
  );
  final ProjectQuery request;
  final TextEditingValue search;
  final double pixels;
  final int lastPage;
  final ({int index, String name, String? section, String? revision, double y})?
  anchor;
}

// Keep the source digest and coordinates, never a document, response or
// selection. A different revision starts with a fresh reader.
String documentDigest(String text) =>
    sha256.convert(utf8.encode(text)).toString();
typedef DocumentPosition = ({
  String digest,
  bool source,
  String filter,
  double rendered,
  double plain,
  double filtered,
});

class ProjectHop {
  const ProjectHop(this.parent, {this.jump = false, this.link, this.branch});
  final TabPosition parent;
  final bool jump;
  final String? link;
  final String? branch;

  ProjectQuery? resolve(ProjectResult fresh, ProjectQuery hint) {
    final from = fresh.query;
    if (jump) {
      if (from.tool != ProjectTool.files ||
          hint.tool != ProjectTool.files ||
          hint.path.isNotEmpty && !projectPath(hint.path)) {
        return null;
      }
      return hint;
    }
    if (link != null) {
      if (from.tool != ProjectTool.preview ||
          fresh.source.isEmpty ||
          parent.document?.digest != documentDigest(fresh.source)) {
        return null;
      }
      final next = projectLink(from.path, link!);
      if (next == null ||
          next.path != hint.path ||
          next.line != hint.line ||
          hint.tool != ProjectTool.preview) {
        return null;
      }
      return next;
    }
    // Resolve against the new list. Only the new response may supply the
    // offset and workspace version for a working-tree diff.
    ProjectQuery? found;
    for (final item in fresh.items) {
      final target = item.target;
      if (target == null ||
          target.tool != hint.tool ||
          target.path != hint.path ||
          target.revision != hint.revision ||
          target.section != hint.section ||
          from.tool == ProjectTool.branches && item.name != branch) {
        continue;
      }
      if (found != null) return null;
      found = target;
    }
    return found?.tool == ProjectTool.files ? hint : found;
  }
}

typedef _Key = ({String scope, String chat, String binding, String cwd});

class ProjectPositions {
  final _saved = <_Key, Map<ProjectTool, TabPosition>>{};
  _Key _key(String scope, Snapshot s) => (
    scope: scope,
    chat: s.chat.key,
    binding: s.binding,
    cwd: str(s.meta['cwd'] ?? s.chat.row['cwd']),
  );

  void clear() => _saved.clear();

  void reconcile(String scope, Snapshot s) {
    final current = _key(scope, s);
    _saved.removeWhere(
      (key, _) =>
          key.scope != scope ||
          key.chat == current.chat &&
              (key != current ||
                  s.caps['workspace'] == false ||
                  s.access['canReadWorkspace'] == false),
    );
    if (s.caps['git'] == false) {
      _saved[current]?.removeWhere((tool, _) => tool != ProjectTool.files);
    }
  }

  Map<ProjectTool, TabPosition> read(String scope, Snapshot s) {
    reconcile(scope, s);
    final key = _key(scope, s);
    final positions = _saved.remove(key);
    if (positions == null) return {};
    _saved[key] = positions;
    return Map.of(positions);
  }

  void save(String scope, Snapshot s, Map<ProjectTool, TabPosition> positions) {
    if (s.account.isEmpty || positions.isEmpty) return;
    final key = _key(scope, s);
    _saved.remove(key);
    _saved[key] = Map.of(positions);
    reconcile(scope, s);
    if (_saved.length > 12) _saved.remove(_saved.keys.first);
  }
}
