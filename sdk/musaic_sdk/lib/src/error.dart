final class MusicSdkException implements Exception {
  const MusicSdkException(this.code, this.message, {this.platformCode});

  final String code;
  final String message;
  final int? platformCode;

  @override
  String toString() => 'MusicSdkException($code): $message';
}
