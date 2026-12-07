import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:netcatty_mobile/infrastructure/update_check_service.dart';

void main() {
  test('matching app and v-prefixed release versions are latest', () async {
    late http.Request captured;
    final service = UpdateCheckService(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode({
            'tag_name': 'v1.2.2',
            'html_url':
                'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v1.2.2',
            'body': '  Bug fixes and improvements  ',
          }),
          200,
        );
      }),
    );

    final result = await service.check('1.2.2');

    expect(captured.url, UpdateCheckService.latestReleaseApi);
    expect(captured.headers['accept'], 'application/vnd.github+json');
    expect(result.currentVersion, '1.2.2');
    expect(result.latestVersion, '1.2.2');
    expect(result.isLatest, isTrue);
    expect(result.updateAvailable, isFalse);
    expect(result.isDevelopmentVersion, isFalse);
    expect(result.releaseUri.path, endsWith('/releases/tag/v1.2.2'));
    expect(result.releaseNotes, 'Bug fixes and improvements');
  });

  test('newer GitHub release is reported as an available update', () async {
    final service = UpdateCheckService(
      client: MockClient((_) async => http.Response(
            jsonEncode({
              'tag_name': 'v1.3.0',
              'html_url':
                  'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v1.3.0',
            }),
            200,
          )),
    );

    final result = await service.check('1.2.2');

    expect(result.isLatest, isFalse);
    expect(result.updateAvailable, isTrue);
    expect(result.isDevelopmentVersion, isFalse);
  });

  test('version newer than public release is treated as development', () async {
    final service = UpdateCheckService(
      client: MockClient((_) async => http.Response(
            jsonEncode({
              'tag_name': 'v1.2.2',
              'html_url': 'https://example.com/untrusted-release',
            }),
            200,
          )),
    );

    final result = await service.check('1.3.0');

    expect(result.isLatest, isFalse);
    expect(result.updateAvailable, isFalse);
    expect(result.isDevelopmentVersion, isTrue);
    expect(result.releaseUri, UpdateCheckService.latestReleasePage);
  });

  test('invalid release response produces a readable error', () async {
    final service = UpdateCheckService(
      client: MockClient((_) async => http.Response('{}', 200)),
    );

    await expectLater(
      service.check('1.2.2'),
      throwsA(
        isA<UpdateCheckException>().having(
          (error) => error.message,
          'message',
          contains('缺少版本号'),
        ),
      ),
    );
  });

  test('prerelease builds are never offered on the stable update channel',
      () async {
    final service = UpdateCheckService(
      client: MockClient((_) async => http.Response(
            jsonEncode({
              'tag_name': 'v9.0.0-beta.1',
              'html_url':
                  'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v9.0.0-beta.1',
              'draft': false,
              'prerelease': true,
            }),
            200,
          )),
    );

    await expectLater(
      service.check('1.3.4'),
      throwsA(
        isA<UpdateCheckException>().having(
          (error) => error.message,
          'message',
          contains('不是正式 Release'),
        ),
      ),
    );
  });

  test('network failure produces a retryable error', () async {
    final service = UpdateCheckService(
      client: MockClient((_) async {
        throw http.ClientException('connection aborted');
      }),
    );

    await expectLater(
      service.check('1.2.2'),
      throwsA(
        isA<UpdateCheckException>().having(
          (error) => error.message,
          'message',
          contains('无法连接 GitHub'),
        ),
      ),
    );
  });

  test('release version comparison follows semantic ordering', () {
    expect(compareReleaseVersions('v1.2.2', '1.2.2'), 0);
    expect(compareReleaseVersions('1.10.0', '1.9.9'), greaterThan(0));
    expect(compareReleaseVersions('2.0', '1.99.99'), greaterThan(0));
    expect(compareReleaseVersions('1.2.2', '1.2.2-beta.1'), greaterThan(0));
    expect(
      compareReleaseVersions('1.2.2-beta.2', '1.2.2-beta.10'),
      lessThan(0),
    );
    expect(
      compareReleaseVersions('1.6.0-beta.1', '1.6.0-beta.2'),
      lessThan(0),
    );
    expect(
      compareReleaseVersions('1.6.0-beta1', '1.6.0-beta2'),
      lessThan(0),
    );
    expect(
      compareReleaseVersions('1.6.0-beta2', '1.6.0-beta10'),
      lessThan(0),
    );
    expect(
      compareReleaseVersions('1.6.0beta1', '1.6.0beta2'),
      lessThan(0),
    );
    expect(compareReleaseVersions('1.6.0-beta.1', '1.6.0beta1'), 0);
    expect(compareReleaseVersions('1.6.0', '1.6.0-beta10'), greaterThan(0));
    expect(compareReleaseVersions('1.2.2+4', '1.2.2+30'), 0);
    expect(
      () => compareReleaseVersions('1.6.0-.', '1.6.0'),
      throwsFormatException,
    );
    expect(
      () => compareReleaseVersions('1.6.0-', '1.6.0'),
      throwsFormatException,
    );
  });

  test('includePrerelease fetches releases list and selects highest beta',
      () async {
    late http.Request captured;
    final service = UpdateCheckService(
      client: MockClient((request) async {
        captured = request;
        return http.Response(
          jsonEncode([
            {
              'tag_name': 'v1.6.0-beta.3',
              'html_url':
                  'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v1.6.0-beta.3',
              'draft': true,
              'prerelease': true,
            },
            {
              'tag_name': 'v1.6.0-beta.1',
              'html_url':
                  'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v1.6.0-beta.1',
              'draft': false,
              'prerelease': true,
            },
            {
              'tag_name': 'v1.6.0-beta.2',
              'html_url':
                  'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v1.6.0-beta.2',
              'body': 'Beta 2 release notes',
              'draft': false,
              'prerelease': true,
            },
            {
              'tag_name': 'v1.5.0',
              'html_url':
                  'https://github.com/kmh1145/Netcatty-mobile/releases/tag/v1.5.0',
              'draft': false,
              'prerelease': false,
            },
          ]),
          200,
        );
      }),
    );

    final result = await service.check('1.6.0-beta.1', includePrerelease: true);

    expect(captured.url, UpdateCheckService.releasesListApi);
    expect(result.latestVersion, '1.6.0-beta.2');
    expect(result.isPrerelease, isTrue);
    expect(result.updateAvailable, isTrue);
    expect(result.releaseNotes, 'Beta 2 release notes');
  });

  test('includePrerelease reports error when no published release exists',
      () async {
    final emptyService = UpdateCheckService(
      client: MockClient((_) async => http.Response(jsonEncode([]), 200)),
    );
    await expectLater(
      emptyService.check('1.6.0-beta.1', includePrerelease: true),
      throwsA(
        isA<UpdateCheckException>().having(
          (error) => error.message,
          'message',
          contains('未找到可用的 GitHub Release'),
        ),
      ),
    );

    final invalidService = UpdateCheckService(
      client: MockClient((_) async => http.Response('{}', 200)),
    );
    await expectLater(
      invalidService.check('1.6.0-beta.1', includePrerelease: true),
      throwsA(isA<UpdateCheckException>()),
    );
  });

  test('shouldPromptForUpdate respects autoCheck and skipped version', () {
    final newer = UpdateCheckResult(
      currentVersion: '1.6.0',
      latestVersion: '1.6.1',
      releaseUri: UpdateCheckService.latestReleasePage,
    );
    final same = UpdateCheckResult(
      currentVersion: '1.6.1',
      latestVersion: '1.6.1',
      releaseUri: UpdateCheckService.latestReleasePage,
    );
    final dev = UpdateCheckResult(
      currentVersion: '1.7.0',
      latestVersion: '1.6.1',
      releaseUri: UpdateCheckService.latestReleasePage,
    );

    expect(
      shouldPromptForUpdate(
        newer,
        autoCheckUpdates: false,
        skippedVersion: '',
      ),
      isFalse,
    );
    expect(
      shouldPromptForUpdate(
        same,
        autoCheckUpdates: true,
        skippedVersion: '',
      ),
      isFalse,
    );
    expect(
      shouldPromptForUpdate(
        dev,
        autoCheckUpdates: true,
        skippedVersion: '',
      ),
      isFalse,
    );
    expect(
      shouldPromptForUpdate(
        newer,
        autoCheckUpdates: true,
        skippedVersion: '',
      ),
      isTrue,
    );
    expect(
      shouldPromptForUpdate(
        newer,
        autoCheckUpdates: true,
        skippedVersion: '1.6.1',
      ),
      isFalse,
    );
    expect(
      shouldPromptForUpdate(
        newer,
        autoCheckUpdates: true,
        skippedVersion: 'v1.6.1',
      ),
      isFalse,
    );
    expect(
      shouldPromptForUpdate(
        UpdateCheckResult(
          currentVersion: '1.6.0',
          latestVersion: '1.6.2',
          releaseUri: UpdateCheckService.latestReleasePage,
        ),
        autoCheckUpdates: true,
        skippedVersion: '1.6.1',
      ),
      isTrue,
    );
    expect(
      shouldPromptForUpdate(
        newer,
        autoCheckUpdates: true,
        skippedVersion: 'not-a-semver',
      ),
      isTrue,
    );
    expect(
      shouldPromptForUpdate(
        UpdateCheckResult(
          currentVersion: '1.6.0-beta.1',
          latestVersion: '1.6.0-beta.2',
          releaseUri: UpdateCheckService.releasesPage,
          isPrerelease: true,
        ),
        autoCheckUpdates: true,
        skippedVersion: '',
      ),
      isTrue,
    );
    expect(
      shouldPromptForUpdate(
        UpdateCheckResult(
          currentVersion: '1.6.0-beta.1',
          latestVersion: '1.6.0-beta.2',
          releaseUri: UpdateCheckService.releasesPage,
          isPrerelease: true,
        ),
        autoCheckUpdates: true,
        skippedVersion: '1.6.0-beta.2',
      ),
      isFalse,
    );
    expect(
      shouldPromptForUpdate(
        UpdateCheckResult(
          currentVersion: '1.6.0-beta.1',
          latestVersion: '1.6.0',
          releaseUri: UpdateCheckService.latestReleasePage,
        ),
        autoCheckUpdates: true,
        skippedVersion: '1.6.0-beta.2',
      ),
      isTrue,
    );
  });
}
