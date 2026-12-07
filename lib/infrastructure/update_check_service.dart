import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

class UpdateCheckException implements Exception {
  const UpdateCheckException(this.message);

  final String message;

  @override
  String toString() => message;
}

class UpdateCheckResult {
  const UpdateCheckResult({
    required this.currentVersion,
    required this.latestVersion,
    required this.releaseUri,
    this.releaseNotes = '',
    this.isPrerelease = false,
  });

  final String currentVersion;
  final String latestVersion;
  final Uri releaseUri;
  final String releaseNotes;
  final bool isPrerelease;

  bool get isLatest =>
      compareReleaseVersions(currentVersion, latestVersion) == 0;

  bool get updateAvailable =>
      compareReleaseVersions(latestVersion, currentVersion) > 0;

  bool get isDevelopmentVersion =>
      compareReleaseVersions(currentVersion, latestVersion) > 0;
}

class UpdateCheckService {
  UpdateCheckService({
    http.Client? client,
    this.requestTimeout = const Duration(seconds: 15),
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null;

  /// GitHub's `latest` endpoint excludes draft and prerelease releases, so the
  /// normal update channel never advertises beta builds.
  static final latestReleaseApi = Uri.parse(
    'https://api.github.com/repos/kmh1145/Netcatty-mobile/releases/latest',
  );
  static final latestReleasePage = Uri.parse(
    'https://github.com/kmh1145/Netcatty-mobile/releases/latest',
  );
  static final releasesListApi = Uri.parse(
    'https://api.github.com/repos/kmh1145/Netcatty-mobile/releases?per_page=20',
  );
  static final releasesPage = Uri.parse(
    'https://github.com/kmh1145/Netcatty-mobile/releases',
  );

  final http.Client _client;
  final bool _ownsClient;
  final Duration requestTimeout;

  Future<UpdateCheckResult> check(
    String currentVersion, {
    bool includePrerelease = false,
  }) async {
    final requestUri = includePrerelease ? releasesListApi : latestReleaseApi;
    late final http.Response response;
    try {
      response = await _client.get(
        requestUri,
        headers: const {
          'accept': 'application/vnd.github+json',
          'x-github-api-version': '2022-11-28',
          'user-agent': 'Netcatty-Mobile',
        },
      ).timeout(requestTimeout);
    } on TimeoutException {
      throw const UpdateCheckException('检查更新超时，请稍后重试');
    } on http.ClientException {
      throw const UpdateCheckException('无法连接 GitHub，请检查网络后重试');
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw UpdateCheckException(
        '检查更新失败（HTTP ${response.statusCode}）',
      );
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw const UpdateCheckException('GitHub 返回了无法识别的版本信息');
    }
    if (includePrerelease) {
      return _parseReleasesList(decoded, currentVersion);
    }
    if (decoded is! Map) {
      throw const UpdateCheckException('GitHub 返回了无法识别的版本信息');
    }
    if (decoded['draft'] == true || decoded['prerelease'] == true) {
      throw const UpdateCheckException('GitHub 返回的不是正式 Release');
    }

    final tagName = decoded['tag_name']?.toString().trim() ?? '';
    if (tagName.isEmpty) {
      throw const UpdateCheckException('最新 Release 缺少版本号');
    }
    final latestVersion = tagName.replaceFirst(RegExp(r'^[vV]'), '');
    try {
      compareReleaseVersions(currentVersion, latestVersion);
    } on FormatException {
      throw const UpdateCheckException('最新 Release 版本号格式无效');
    }

    final releaseNotes = (decoded['body']?.toString() ?? '').trim();
    return UpdateCheckResult(
      currentVersion: currentVersion,
      latestVersion: latestVersion,
      releaseUri: _resolveReleaseUri(
        decoded['html_url']?.toString(),
        fallback: latestReleasePage,
      ),
      releaseNotes: releaseNotes,
      isPrerelease: false,
    );
  }

  UpdateCheckResult _parseReleasesList(
    Object? decoded,
    String currentVersion,
  ) {
    if (decoded is! List) {
      throw const UpdateCheckException('GitHub 返回了无法识别的版本信息');
    }
    try {
      _ReleaseVersion.parse(currentVersion);
    } on FormatException {
      throw const UpdateCheckException('最新 Release 版本号格式无效');
    }

    UpdateCheckResult? best;
    for (final entry in decoded) {
      if (entry is! Map) continue;
      if (entry['draft'] == true) continue;
      final tagName = entry['tag_name']?.toString().trim() ?? '';
      if (tagName.isEmpty) continue;
      final candidateVersion = tagName.replaceFirst(RegExp(r'^[vV]'), '');
      try {
        _ReleaseVersion.parse(candidateVersion);
      } on FormatException {
        continue;
      }
      if (best != null &&
          compareReleaseVersions(candidateVersion, best.latestVersion) <= 0) {
        continue;
      }
      best = UpdateCheckResult(
        currentVersion: currentVersion,
        latestVersion: candidateVersion,
        releaseUri: _resolveReleaseUri(
          entry['html_url']?.toString(),
          fallback: releasesPage,
        ),
        releaseNotes: (entry['body']?.toString() ?? '').trim(),
        isPrerelease: entry['prerelease'] == true,
      );
    }
    if (best == null) {
      throw const UpdateCheckException('未找到可用的 GitHub Release');
    }
    return best;
  }

  static Uri _resolveReleaseUri(String? rawUrl, {required Uri fallback}) {
    final candidate = Uri.tryParse(rawUrl ?? '');
    return candidate != null &&
            candidate.scheme == 'https' &&
            candidate.host == 'github.com'
        ? candidate
        : fallback;
  }

  void close() {
    if (_ownsClient) _client.close();
  }
}

bool shouldPromptForUpdate(
  UpdateCheckResult result, {
  required bool autoCheckUpdates,
  required String skippedVersion,
}) {
  if (!autoCheckUpdates || !result.updateAvailable) {
    return false;
  }
  final skipped = skippedVersion.trim();
  if (skipped.isEmpty) {
    return true;
  }
  try {
    return compareReleaseVersions(result.latestVersion, skipped) > 0;
  } on FormatException {
    return result.latestVersion.trim() != skipped;
  }
}

int compareReleaseVersions(String left, String right) {
  final leftVersion = _ReleaseVersion.parse(left);
  final rightVersion = _ReleaseVersion.parse(right);
  for (var index = 0; index < 3; index++) {
    final compared = leftVersion.numbers[index].compareTo(
      rightVersion.numbers[index],
    );
    if (compared != 0) return compared;
  }

  final leftPre = leftVersion.preRelease;
  final rightPre = rightVersion.preRelease;
  if (leftPre == null && rightPre == null) return 0;
  if (leftPre == null) return 1;
  if (rightPre == null) return -1;
  final length =
      leftPre.length > rightPre.length ? leftPre.length : rightPre.length;
  for (var index = 0; index < length; index++) {
    if (index >= leftPre.length) return -1;
    if (index >= rightPre.length) return 1;
    final leftPart = leftPre[index];
    final rightPart = rightPre[index];
    final leftNumber = int.tryParse(leftPart);
    final rightNumber = int.tryParse(rightPart);
    if (leftNumber != null && rightNumber != null) {
      final compared = leftNumber.compareTo(rightNumber);
      if (compared != 0) return compared;
    } else if (leftNumber != null) {
      return -1;
    } else if (rightNumber != null) {
      return 1;
    } else {
      final compared = leftPart.compareTo(rightPart);
      if (compared != 0) return compared;
    }
  }
  return 0;
}

class _ReleaseVersion {
  const _ReleaseVersion(this.numbers, this.preRelease);

  final List<int> numbers;
  final List<String>? preRelease;

  factory _ReleaseVersion.parse(String value) {
    final withoutPrefix = value.trim().replaceFirst(RegExp(r'^[vV]'), '');
    final withoutBuild = withoutPrefix.split('+').first;
    final match = RegExp(
      r'^(\d+(?:\.\d+){0,2})(?:-([0-9A-Za-z._-]+)|([A-Za-z][0-9A-Za-z._-]*))?$',
    ).firstMatch(withoutBuild);
    if (match == null) {
      throw FormatException('Invalid release version: $value');
    }
    final core = match.group(1)!;
    final rawPre = match.group(2) ?? match.group(3);
    final parts = core.split('.');
    if (parts.isEmpty || parts.length > 3) {
      throw FormatException('Invalid release version: $value');
    }
    final numbers = <int>[];
    for (final part in parts) {
      final parsed = int.tryParse(part);
      if (parsed == null || parsed < 0) {
        throw FormatException('Invalid release version: $value');
      }
      numbers.add(parsed);
    }
    while (numbers.length < 3) {
      numbers.add(0);
    }
    List<String>? preRelease;
    if (rawPre != null) {
      final tokens = <String>[];
      for (final segment in rawPre.split(RegExp(r'[._-]+'))) {
        if (segment.isEmpty) continue;
        for (final token in RegExp(r'\d+|[^\d]+').allMatches(segment)) {
          tokens.add(token.group(0)!.toLowerCase());
        }
      }
      if (tokens.isEmpty) {
        throw FormatException('Invalid release version: $value');
      }
      preRelease = List<String>.unmodifiable(tokens);
    }
    return _ReleaseVersion(numbers, preRelease);
  }
}
