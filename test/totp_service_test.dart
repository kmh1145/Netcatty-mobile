import 'package:flutter_test/flutter_test.dart';
import 'package:netcatty_mobile/domain/services/totp_service.dart';

void main() {
  test('generates RFC 6238 SHA1/SHA256/SHA512 reference vectors', () {
    final sha1 = TotpEngine.parseInput(
      'otpauth://totp/Test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&algorithm=SHA1&digits=8&period=30',
    );
    final sha256 = TotpEngine.parseInput(
      'otpauth://totp/Test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA&algorithm=SHA256&digits=8&period=30',
    );
    final sha512 = TotpEngine.parseInput(
      'otpauth://totp/Test?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNA&algorithm=SHA512&digits=8&period=30',
    );

    expect(TotpEngine.generateAt(sha1, 59 * 1000).code, '94287082');
    expect(TotpEngine.generateAt(sha256, 59 * 1000).code, '46119246');
    expect(TotpEngine.generateAt(sha512, 59 * 1000).code, '90693936');
  });

  test('round-trips otpauth URI and rejects unsupported schemes', () {
    final parsed = TotpEngine.parseInput(
      'otpauth://totp/Company%3AAlicesBox?secret=GEZDGNBVGY3TQOJQ&issuer=Company&digits=6&period=30',
    );
    expect(parsed.issuer, 'Company');
    expect(parsed.label, 'AlicesBox');
    expect(TotpEngine.generateAt(parsed, 59 * 1000).code, '263420');
    expect(TotpEngine.generateAt(parsed, 59 * 1000).secondsRemaining, 1);
    expect(TotpEngine.generateAt(parsed, 60 * 1000).secondsRemaining, 30);

    expect(
      () =>
          TotpEngine.parseInput('otpauth://hotp/Test?secret=GEZDGNBVGY3TQOJQ'),
      throwsFormatException,
    );
    expect(
      () => TotpEngine.parseInput('otpauth-migration://offline?data=abc'),
      throwsFormatException,
    );
  });

  test('plans rollover delay when <2s remain and guards non-OTP prompts', () {
    final parsed = TotpEngine.parseInput('GEZDGNBVGY3TQOJQ');
    final plan = TotpEngine.planSubmission(parsed, 59 * 1000);
    expect(plan.delayMs, 1000);
    expect(plan.code, TotpEngine.generateAt(parsed, 60 * 1000).code);

    expect(
      TotpEngine.isAutoSubmittablePrompt(prompts: const ['Verification code:']),
      isTrue,
    );
    expect(
      TotpEngine.isAutoSubmittablePrompt(prompts: const ['[OTP Code]: ']),
      isTrue,
    );
    expect(
      TotpEngine.isAutoSubmittablePrompt(
        prompts: const ['SMS verification code:'],
      ),
      isFalse,
    );
    expect(
      TotpEngine.isAutoSubmittablePrompt(prompts: const ['Password:']),
      isFalse,
    );
    expect(
      TotpEngine.isAutoSubmittablePrompt(
        prompts: const ['Code 1:', 'Code 2:'],
      ),
      isFalse,
    );
  });
}
