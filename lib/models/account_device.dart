/// A device Bask is signed in on, as Bask Media Server lists it.
class AccountDevice {
  const AccountDevice({
    required this.id,
    required this.name,
    required this.platform,
    required this.version,
    required this.canUpdate,
    required this.seenAt,
    this.note = '',
    this.wanted = '',
  });

  factory AccountDevice.fromJson(Map<String, dynamic> json) => AccountDevice(
    id: json['id'] as String,
    name: json['name'] as String? ?? '',
    platform: json['platform'] as String? ?? '',
    version: json['version'] as String? ?? '',
    canUpdate: json['updatable'] as bool? ?? false,
    seenAt: DateTime.parse(json['seenAt'] as String).toLocal(),
    note: json['note'] as String? ?? '',
    wanted: json['wanted'] as String? ?? '',
  );

  final String id;
  final String name;
  final String platform;
  final String version;

  /// Whether it can install a new version by itself.
  final bool canUpdate;
  final DateTime seenAt;

  /// What it said about its last attempt, empty when all is well.
  final String note;

  /// The version it has been asked to move to and has not reached.
  final String wanted;
}
