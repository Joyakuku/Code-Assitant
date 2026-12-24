import 'dart:convert';
import 'gateway.dart';
import 'transport.dart';

class ResponseDraft {
  final choices = <String, Set<String>>{}, custom = <String, String>{};
  bool restore(Json prior, Json next, String removed) {
    final retained = rows(
      prior['questions'],
    ).where((q) => q['id'] != removed).toList();
    if (prior['method'] != asyncQuestionMethod ||
        next['method'] != asyncQuestionMethod ||
        prior['id'] != next['id'] ||
        prior['scope'] != next['scope'] ||
        retained.length == rows(prior['questions']).length ||
        jsonEncode(retained) != jsonEncode(next['questions'])) {
      return false;
    }
    choices.remove(removed);
    custom.remove(removed);
    return true;
  }
}

/// In-memory only. A request can keep its id when its questions or owner change.
/// DeepSeek does not always supply a version, so compare the full form as well.
class QuestionForms {
  String? _owner;
  final _drafts = <String, ResponseDraft>{};
  final _submitted = <String>{};
  bool presenting = false;
  final _manual = <String>{};
  // A warm handoff retains only the prior version tags, never the form,
  // answers or grants. A cold start has no baseline and stays manual.
  static Set<String>? versions(List<Json>? cards) =>
      cards == null ? null : {for (final card in cards) str(card['version'])};
  void hold(List<Json> cards, {Set<String>? previous}) {
    for (final card in cards) {
      final version = str(card['version']);
      if (previous == null ||
          version.isEmpty ||
          previous.contains(version) ||
          rows(card['questions']).isEmpty) {
        _manual.add(_key(card));
      }
    }
  }

  bool manual(Json card) => _manual.contains(_key(card));
  bool compact(List<Json> cards) => cards.any(manual) && !cards.any(waiting);

  String _key(Json card) => jsonEncode([
    card['id'],
    card['method'],
    card['version'],
    card['scope'],
    card['tool'],
    card['params'],
    card['questions'],
  ]);

  void sync(Snapshot? snapshot, List<Json> cards) {
    final owner = snapshot == null
        ? null
        : jsonEncode([snapshot.binding, snapshot.turn]);
    if (_owner != owner) {
      _owner = owner;
      _drafts.clear();
      _submitted.clear();
      _manual.clear();
    }
    if (_drafts.isEmpty && _submitted.isEmpty && _manual.isEmpty) return;
    final active = cards.map(_key).toSet();
    _drafts.removeWhere((key, _) => !active.contains(key));
    _manual.removeWhere((key) => !active.contains(key));
    _submitted.removeWhere((key) => !active.contains(key));
  }

  bool owns(Json card, ResponseDraft draft) =>
      rows(card['questions']).isEmpty || identical(_drafts[_key(card)], draft);
  bool available(Json card) =>
      _submitted.isEmpty || !_submitted.contains(_key(card));
  bool waiting(Json card) =>
      rows(card['questions']).isNotEmpty &&
      !manual(card) &&
      available(card) &&
      !_drafts.containsKey(_key(card));
  bool deferred(Json card) =>
      rows(card['questions']).isNotEmpty && _drafts.containsKey(_key(card));
  ResponseDraft open(Json card) => rows(card['questions']).isEmpty
      ? ResponseDraft()
      : _drafts.putIfAbsent(_key(card), ResponseDraft.new);

  void accepted(Json card) {
    if (rows(card['questions']).isEmpty) return;
    final key = _key(card);
    if (_drafts.remove(key) != null) _submitted.add(key);
  }

  void carry(Json card, ResponseDraft draft) => _drafts[_key(card)] = draft;
}
