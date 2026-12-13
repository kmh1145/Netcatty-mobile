import '../../domain/models/host.dart';
import 'completion_engine.dart';

const int _snippetBaseScore = 2000;
const int _snippetPrefixBonus = 100;

bool _snippetAvailableForAutocomplete(
  CommandSnippet snippet, {
  String? hostId,
  String? hostGroup,
}) {
  if (snippet.data['targetsAllHosts'] == true) return true;
  final rawTargets = snippet.data['targets'];
  final rawTargetGroups = snippet.data['targetGroups'];
  final hasTargets = rawTargets is List && rawTargets.isNotEmpty;
  final hasGroups = rawTargetGroups != null;
  if (!hasTargets && !hasGroups) return true;
  if (hostId == null || hostId.isEmpty) return false;
  if (hasTargets && rawTargets.map((e) => e.toString()).contains(hostId)) {
    return true;
  }
  if (rawTargetGroups is List &&
      hostGroup != null &&
      hostGroup.isNotEmpty &&
      rawTargetGroups.map((e) => e.toString()).contains(hostGroup)) {
    return true;
  }
  return false;
}

bool _matchesWordPrefix(String needle, String candidate) {
  final lower = candidate.toLowerCase();
  if (lower.startsWith(needle)) return true;
  for (final token in lower.split(RegExp(r'[\s\-_/.,:]+'))) {
    if (token.startsWith(needle)) return true;
  }
  return false;
}

List<CompletionSuggestion> getSnippetSuggestions(
  String input,
  List<CommandSnippet> snippets, {
  String? hostId,
  String? hostGroup,
  bool prefixOnly = false,
}) {
  final needle = input.trim().toLowerCase();
  if (needle.isEmpty || snippets.isEmpty) return const [];

  final out = <CompletionSuggestion>[];
  for (final snippet in snippets) {
    if (!_snippetAvailableForAutocomplete(
      snippet,
      hostId: hostId,
      hostGroup: hostGroup,
    )) {
      continue;
    }
    final label = snippet.label.toLowerCase();
    final firstLine = snippet.command.split('\n').first.trim().toLowerCase();

    final labelPrefix = label.startsWith(needle);
    final matches = prefixOnly
        ? labelPrefix ||
            firstLine.startsWith(needle) ||
            _matchesWordPrefix(needle, snippet.label) ||
            _matchesWordPrefix(needle, firstLine)
        : labelPrefix ||
            label.contains(needle) ||
            firstLine.startsWith(needle) ||
            firstLine.contains(needle);
    if (!matches) continue;

    out.add(
      CompletionSuggestion(
        text: snippet.label,
        displayText: snippet.label,
        description: snippet.command,
        source: SuggestionSource.snippet,
        score: _snippetBaseScore + (labelPrefix ? _snippetPrefixBonus : 0),
        snippet: snippet,
      ),
    );
  }

  out.sort((a, b) => b.score.compareTo(a.score));
  return out;
}
