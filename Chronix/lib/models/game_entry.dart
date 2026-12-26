class GameEntry {
  const GameEntry({required this.appId, this.customName});

  final String appId;
  final String? customName;

  String get displayName {
    final value = customName?.trim();
    return value == null || value.isEmpty ? 'Steam AppID $appId' : value;
  }

  Map<String, Object?> toJson() => {
        'appId': appId,
        if (customName != null && customName!.trim().isNotEmpty)
          'customName': customName!.trim(),
      };

  factory GameEntry.fromJson(Map<String, dynamic> json) {
    return GameEntry(
      appId: json['appId'] as String,
      customName: json['customName'] as String?,
    );
  }
}
