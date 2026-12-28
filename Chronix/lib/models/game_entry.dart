class GameEntry {
  const GameEntry({
    required this.appId,
    this.steamName,
    this.customName,
  });

  final String appId;
  final String? steamName;
  final String? customName;

  String get displayName {
    final custom = customName?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    final fromSteam = steamName?.trim();
    if (fromSteam != null && fromSteam.isNotEmpty) return fromSteam;
    return 'Steam AppID $appId';
  }

  Map<String, Object?> toJson() => {
        'appId': appId,
        if (steamName != null && steamName!.trim().isNotEmpty)
          'steamName': steamName!.trim(),
        if (customName != null && customName!.trim().isNotEmpty)
          'customName': customName!.trim(),
      };

  factory GameEntry.fromJson(Map<String, dynamic> json) {
    return GameEntry(
      appId: json['appId'] as String,
      steamName: json['steamName'] as String?,
      customName: json['customName'] as String?,
    );
  }
}
