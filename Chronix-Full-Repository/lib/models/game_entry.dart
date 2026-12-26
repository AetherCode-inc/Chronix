class GameEntry {
  const GameEntry({required this.appId});

  final String appId;

  Map<String, Object> toJson() => {'appId': appId};

  factory GameEntry.fromJson(Map<String, dynamic> json) {
    return GameEntry(appId: json['appId'] as String);
  }
}
