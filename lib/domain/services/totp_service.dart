import 'dart:typed_data';

import 'package:pointycastle/export.dart';

const _minSecretBytes = 10;
const _maxSecretBytes = 128;
const _maxPromptPatternLength = 200;
const _maxPromptSubjectLength = 1024;
const _nearExpiryRolloverMs = 2000;

enum TotpAlgorithm {
  sha1('SHA1', 64),
  sha256('SHA256', 64),
  sha512('SHA512', 128);

  const TotpAlgorithm(this.wireName, this.blockLength);
  final String wireName;
  final int blockLength;
}

class ParsedTotp {
  const ParsedTotp({
    required this.secret,
    required this.algorithm,
    required this.digits,
    required this.period,
    required this.issuer,
    required this.label,
    required this.canonicalUri,
  });

  final Uint8List secret;
  final TotpAlgorithm algorithm;
  final int digits;
  final int period;
  final String issuer;
  final String label;
  final String canonicalUri;
}

class TotpCode {
  const TotpCode({
    required this.code,
    required this.secondsRemaining,
    required this.period,
  });

  final String code;
  final int secondsRemaining;
  final int period;
}

class TotpSubmissionPlan {
  const TotpSubmissionPlan({required this.code, required this.delayMs});

  final String code;
  final int delayMs;
}

enum TotpDecisionKind { skip, fail, submit }

class TotpAutoSubmitDecision {
  const TotpAutoSubmitDecision.skip()
      : kind = TotpDecisionKind.skip,
        plan = null;
  const TotpAutoSubmitDecision.fail()
      : kind = TotpDecisionKind.fail,
        plan = null;
  const TotpAutoSubmitDecision.submit(TotpSubmissionPlan this.plan)
      : kind = TotpDecisionKind.submit;

  final TotpDecisionKind kind;
  final TotpSubmissionPlan? plan;
}

/// Pure-Dart RFC 6238 TOTP parser, generator, and safe SSH
/// keyboard-interactive auto-submit planner matching upstream `totp.rs`.
class TotpEngine {
  const TotpEngine._();

  static ParsedTotp parseInput(String input) {
    final text = input.trim();
    if (text.isEmpty) {
      throw const FormatException('TOTP 密钥不能为空');
    }
    final lower = text.toLowerCase();
    if (lower.startsWith('otpauth-migration:')) {
      throw const FormatException('不支持 otpauth-migration 批量导出格式');
    }
    if (lower.startsWith('otpauth:')) {
      return parseOtpauthUri(text);
    }
    return parseRawSecret(text);
  }

  static ParsedTotp parseRawSecret(String secretBase32) {
    final secret = _decodeBase32(secretBase32);
    _validateSecretLen(secret);
    return ParsedTotp(
      secret: secret,
      algorithm: TotpAlgorithm.sha1,
      digits: 6,
      period: 30,
      issuer: '',
      label: '',
      canonicalUri: _buildOtpauthUri(secret, TotpAlgorithm.sha1, 6, 30, '', ''),
    );
  }

  static ParsedTotp parseOtpauthUri(String rawUri) {
    final uri = Uri.tryParse(rawUri);
    if (uri == null || uri.scheme.toLowerCase() != 'otpauth') {
      throw const FormatException('无效的 otpauth:// URI');
    }
    final kind = uri.host.toLowerCase();
    if (kind == 'hotp') {
      throw const FormatException('不支持 HOTP，请使用 TOTP');
    }
    if (kind != 'totp') {
      throw FormatException('不支持的 otpauth 类型：$kind');
    }
    // Use the first occurrence for repeated query parameters (matching
    // URLSearchParams.get in Electron / totp.rs).
    String? first(String key) {
      final list = uri.queryParametersAll[key];
      return (list == null || list.isEmpty) ? null : list.first;
    }

    final secret = _decodeBase32(first('secret') ?? '');
    _validateSecretLen(secret);

    final rawAlgo =
        (first('algorithm') ?? '').replaceAll('-', '').toUpperCase();
    final algorithm = switch (rawAlgo.isEmpty ? 'SHA1' : rawAlgo) {
      'SHA1' => TotpAlgorithm.sha1,
      'SHA256' => TotpAlgorithm.sha256,
      'SHA512' => TotpAlgorithm.sha512,
      final other => throw FormatException('不支持的 TOTP 算法：$other'),
    };

    final rawDigits = first('digits')?.trim() ?? '';
    final digits = rawDigits.isEmpty ? 6 : int.tryParse(rawDigits);
    if (digits == null || digits < 6 || digits > 8) {
      throw FormatException('TOTP 位数必须在 6 到 8 之间：$rawDigits');
    }

    final rawPeriod = first('period')?.trim() ?? '';
    final period = rawPeriod.isEmpty ? 30 : int.tryParse(rawPeriod);
    if (period == null || period < 1 || period > 300) {
      throw FormatException('TOTP 周期必须在 1 到 300 秒之间：$rawPeriod');
    }

    final rawPath = uri.path.startsWith('/') ? uri.path.substring(1) : uri.path;
    final decodedPath = Uri.decodeComponent(rawPath).trim();
    var issuer = (first('issuer') ?? '').trim();
    var label = decodedPath;
    if (issuer.isEmpty) {
      final colon = label.indexOf(':');
      if (colon >= 0) {
        issuer = label.substring(0, colon).trim();
        label = label.substring(colon + 1).trim();
      }
    } else {
      final lowerIssuer = issuer.toLowerCase();
      final lowerLabel = label.toLowerCase();
      if (lowerLabel.startsWith('$lowerIssuer:')) {
        label = label.substring(issuer.length + 1).trim();
      }
    }

    return ParsedTotp(
      secret: secret,
      algorithm: algorithm,
      digits: digits,
      period: period,
      issuer: issuer,
      label: label,
      canonicalUri:
          _buildOtpauthUri(secret, algorithm, digits, period, issuer, label),
    );
  }

  static TotpCode generateAt(ParsedTotp parsed, int timestampMs) {
    final periodMs = parsed.period * 1000;
    final safeTs = timestampMs < 0 ? 0 : timestampMs;
    final counter = safeTs ~/ periodMs;
    final elapsedMs = safeTs % periodMs;
    final remainingMs = periodMs - elapsedMs;
    final secondsRemaining =
        (remainingMs / 1000).ceil().clamp(1, parsed.period);

    final counterBytes = Uint8List(8);
    var value = counter;
    for (var i = 7; i >= 0; i--) {
      counterBytes[i] = value & 0xff;
      value >>= 8;
    }

    final mac = _hmac(parsed.algorithm, parsed.secret, counterBytes);
    final offset = mac[mac.length - 1] & 0x0f;
    final binary = ((mac[offset] & 0x7f) << 24) |
        ((mac[offset + 1] & 0xff) << 16) |
        ((mac[offset + 2] & 0xff) << 8) |
        (mac[offset + 3] & 0xff);
    var modulus = 1;
    for (var i = 0; i < parsed.digits; i++) {
      modulus *= 10;
    }
    final code = (binary % modulus).toString().padLeft(parsed.digits, '0');
    return TotpCode(
      code: code,
      secondsRemaining: secondsRemaining,
      period: parsed.period,
    );
  }

  static TotpCode generateNow(ParsedTotp parsed) =>
      generateAt(parsed, DateTime.now().millisecondsSinceEpoch);

  static String? currentCodeFromInput(String? input) {
    if (input == null || input.trim().isEmpty) return null;
    try {
      return generateNow(parseInput(input)).code;
    } on FormatException {
      return null;
    }
  }

  static TotpSubmissionPlan planSubmission(
    ParsedTotp parsed,
    int timestampMs,
  ) {
    final periodMs = parsed.period * 1000;
    final remainingMs = periodMs - (timestampMs % periodMs);
    if (remainingMs < _nearExpiryRolloverMs &&
        periodMs > _nearExpiryRolloverMs) {
      final next = generateAt(parsed, timestampMs + remainingMs);
      return TotpSubmissionPlan(code: next.code, delayMs: remainingMs);
    }
    final current = generateAt(parsed, timestampMs);
    return TotpSubmissionPlan(code: current.code, delayMs: 0);
  }

  static final _excludedPromptRe = RegExp(
    r'\b(sms|text\s+message|email|e-?mail|radius|push|approve|approval|confirm|duo|password|passphrase|pin|recovery|backup\s+code|scratch\s+code)\b',
    caseSensitive: false,
  );

  static bool isAutoSubmittablePrompt({
    required List<String> prompts,
    String name = '',
    String instructions = '',
    String? customPattern,
  }) {
    if (prompts.length != 1) return false;
    final promptText = prompts.first;
    final context = '$name\n$instructions\n$promptText';
    if (_excludedPromptRe.hasMatch(promptText) ||
        _excludedPromptRe.hasMatch(context)) {
      return false;
    }
    final trimmedPattern = customPattern?.trim() ?? '';
    if (trimmedPattern.isNotEmpty &&
        trimmedPattern.length <= _maxPromptPatternLength &&
        promptText.length <= _maxPromptSubjectLength) {
      try {
        if (RegExp(trimmedPattern).hasMatch(promptText)) return true;
      } on FormatException {
        // Ignore invalid custom regex and fall back to built-in prompts.
      }
    }
    final trimmed = promptText.replaceFirst(RegExp(r'[\t\n\f\r ]+$'), '');
    return trimmed == '[OTP Code]:' ||
        trimmed == '[MFA auth]:' ||
        trimmed == 'Verification code:';
  }

  static TotpAutoSubmitDecision planAutoSubmit({
    required String? uri,
    required List<String> prompts,
    String name = '',
    String instructions = '',
    String? customPattern,
    bool autoSubmit = true,
    int? timestampMs,
  }) {
    if (!autoSubmit || uri == null || uri.trim().isEmpty) {
      return const TotpAutoSubmitDecision.skip();
    }
    if (uri.startsWith('enc:v1:')) {
      return const TotpAutoSubmitDecision.skip();
    }
    if (!isAutoSubmittablePrompt(
      prompts: prompts,
      name: name,
      instructions: instructions,
      customPattern: customPattern,
    )) {
      return const TotpAutoSubmitDecision.skip();
    }
    try {
      final parsed = parseInput(uri);
      final plan = planSubmission(
        parsed,
        timestampMs ?? DateTime.now().millisecondsSinceEpoch,
      );
      return TotpAutoSubmitDecision.submit(plan);
    } on FormatException {
      return const TotpAutoSubmitDecision.fail();
    }
  }
}

void _validateSecretLen(Uint8List secret) {
  if (secret.length < _minSecretBytes || secret.length > _maxSecretBytes) {
    throw const FormatException('TOTP 密钥长度无效');
  }
}

Uint8List _hmac(TotpAlgorithm algo, Uint8List key, Uint8List message) {
  final Digest digest = switch (algo) {
    TotpAlgorithm.sha1 => SHA1Digest(),
    TotpAlgorithm.sha256 => SHA256Digest(),
    TotpAlgorithm.sha512 => SHA512Digest(),
  };
  final hmac = HMac(digest, algo.blockLength)..init(KeyParameter(key));
  return hmac.process(message);
}

const _base32Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

Uint8List _decodeBase32(String input) {
  final cleaned = input
      .toUpperCase()
      .replaceAll(RegExp(r'[\s-]'), '')
      .replaceAll(RegExp(r'=+$'), '');
  if (cleaned.isEmpty) {
    throw const FormatException('TOTP Base32 密钥为空');
  }
  var buffer = 0;
  var bitsLeft = 0;
  final out = <int>[];
  for (var i = 0; i < cleaned.length; i++) {
    final val = _base32Alphabet.indexOf(cleaned[i]);
    if (val < 0) {
      throw const FormatException('TOTP 密钥包含无效的 Base32 字符');
    }
    buffer = (buffer << 5) | val;
    bitsLeft += 5;
    if (bitsLeft >= 8) {
      bitsLeft -= 8;
      out.add((buffer >> bitsLeft) & 0xff);
    }
  }
  return Uint8List.fromList(out);
}

String _encodeBase32(Uint8List bytes) {
  var buffer = 0;
  var bitsLeft = 0;
  final out = StringBuffer();
  for (final byte in bytes) {
    buffer = (buffer << 8) | (byte & 0xff);
    bitsLeft += 8;
    while (bitsLeft >= 5) {
      bitsLeft -= 5;
      out.write(_base32Alphabet[(buffer >> bitsLeft) & 0x1f]);
    }
  }
  if (bitsLeft > 0) {
    out.write(_base32Alphabet[(buffer << (5 - bitsLeft)) & 0x1f]);
  }
  return out.toString();
}

String _encodeComponent(String value) => Uri.encodeComponent(value)
    .replaceAll('%21', '!')
    .replaceAll('%7E', '~')
    .replaceAll('%2A', '*')
    .replaceAll('%27', "'")
    .replaceAll('%28', '(')
    .replaceAll('%29', ')');

String _buildOtpauthUri(
  Uint8List secret,
  TotpAlgorithm algorithm,
  int digits,
  int period,
  String issuer,
  String label,
) {
  final account = label.isEmpty ? 'TOTP' : label;
  final pathLabel = issuer.isNotEmpty &&
          !account.toLowerCase().startsWith('${issuer.toLowerCase()}:')
      ? '$issuer:$account'
      : account;
  final query = <String>[
    'secret=${_encodeBase32(secret)}',
    'algorithm=${algorithm.wireName}',
    'digits=$digits',
    'period=$period',
    if (issuer.isNotEmpty) 'issuer=${Uri.encodeQueryComponent(issuer)}',
  ].join('&');
  return 'otpauth://totp/${_encodeComponent(pathLabel)}?$query';
}
