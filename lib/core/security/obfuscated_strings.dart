class SecurityStrings {
  static String decodeXor(List<int> bytes, int baseKey, {int step = 7}) {
    final out = List<int>.generate(
      bytes.length,
      (i) => bytes[i] ^ ((baseKey + i * step) & 0xFF),
      growable: false,
    );
    return String.fromCharCodes(out);
  }

  static String get integrityChannel => decodeXor(
        const [56, 2, 7, 11, 19, 83, 237, 229, 230, 252, 199, 213, 199, 193, 197],
        0x5A,
      );

  static String get packageId => decodeXor(
        const [94, 43, 38, 124, 50, 18, 14, 23, 20, 82, 230, 238, 248, 236, 240, 212],
        0x3D,
      );

  static String get methodSigning => decodeXor(
        const [
          2, 17, 24, 232, 228, 250, 252, 225, 204, 194, 195, 215, 163, 165, 176,
          187, 149, 141, 156,
        ],
        0x71,
      );

  static String get methodDeviceId => decodeXor(
        const [79, 87, 79, 41, 36, 43, 28, 56],
        0x2B,
      );

  static String get methodDeviceMemory => decodeXor(
        const [42, 48, 42, 10, 9, 20, 53, 26, 235, 226, 230, 226],
        0x4E,
      );

  static String get defaultBotUrl => decodeXor(
        const [
          11, 30, 5, 8, 12, 188, 162, 187, 249, 193, 198, 212, 210, 147, 181,
          190, 188, 247, 149, 141, 131, 147, 154, 118, 106, 127, 52, 66, 72, 90,
          24, 86, 58, 50, 99, 118, 48, 8, 31, 17, 21, 230, 236, 226, 185, 253,
          202, 193,
        ],
        0x63,
      );
}
