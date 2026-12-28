import 'dart:convert';

const credentialEncryptionPrefix = 'enc:v1:';

const _v10Header = <int>[0x76, 0x31, 0x30]; // "v10"
const _v11Header = <int>[0x76, 0x31, 0x31]; // "v11"

// Windows DPAPI blob prefix: Version (4) + provider GUID
// {df9d8cd0-1501-11d1-8c7a-00c04fc297eb} (16).
const _dpapiBlobPrefix = <int>[
  0x01,
  0x00,
  0x00,
  0x00,
  0xd0,
  0x8c,
  0x9d,
  0xdf,
  0x01,
  0x15,
  0xd1,
  0x11,
  0x8c,
  0x7a,
  0x00,
  0xc0,
  0x4f,
  0xc2,
  0x97,
  0xeb,
];

const _minV10V11CiphertextBytes = 19; // CBC: header(3) + one AES block(16)
const _minV10V11GcmCiphertextBytes = 31; // GCM: header(3) + nonce(12) + tag(16)
const _minDpapiCiphertextBytes = 21; // prefix(20) + at least 1 byte

bool _isBase64Pattern(String s) {
  if (s.isEmpty) return false;
  var seenPad = false;
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (c == 0x3d) {
      // '='
      seenPad = true;
    } else if (seenPad) {
      return false;
    } else {
      final isAlphaNum = (c >= 0x41 && c <= 0x5a) ||
          (c >= 0x61 && c <= 0x7a) ||
          (c >= 0x30 && c <= 0x39);
      if (!isAlphaNum && c != 0x2b && c != 0x2f) {
        return false;
      }
    }
  }
  return true;
}

bool _startsWithBytes(List<int> data, List<int> prefix) {
  if (data.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (data[i] != prefix[i]) return false;
  }
  return true;
}

bool _isValidV10V11CiphertextLength(int byteLength) {
  if (byteLength >= _minV10V11GcmCiphertextBytes) return true;
  return byteLength >= _minV10V11CiphertextBytes && (byteLength - 3) % 16 == 0;
}

/// Detects device-bound Chromium/Electron `safeStorage` `enc:v1:` ciphertext
/// placeholders matching upstream `credentials/identity_and_ssh.rs`.
bool isEncryptedCredentialPlaceholder(String? value) {
  if (value == null || !value.startsWith(credentialEncryptionPrefix)) {
    return false;
  }
  final payload = value.substring(credentialEncryptionPrefix.length);
  if (!_isBase64Pattern(payload)) return false;
  List<int> decoded;
  try {
    decoded = base64Decode(payload);
  } on FormatException {
    return false;
  }
  if (_startsWithBytes(decoded, _v10Header) ||
      _startsWithBytes(decoded, _v11Header)) {
    return _isValidV10V11CiphertextLength(decoded.length);
  }
  if (_startsWithBytes(decoded, _dpapiBlobPrefix)) {
    return decoded.length >= _minDpapiCiphertextBytes;
  }
  return false;
}

/// Strips poisoned `enc:v1:` placeholders at authentication/connection
/// boundaries so they are treated as missing instead of sent as literal text.
String? sanitizeCredentialValue(String? value) {
  if (isEncryptedCredentialPlaceholder(value)) return null;
  return value;
}
