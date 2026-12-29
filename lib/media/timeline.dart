/// The films and episodes of one universe in one order, which a Bask Media
/// Server offers to make a playlist of.
class Timeline {
  const Timeline({required this.id, required this.title, required this.story, required this.held, required this.taken});

  factory Timeline.fromJson(Map<String, dynamic> json) => Timeline(
    id: json['id'] as String,
    title: json['title'] as String,
    story: json['story'] == true,
    held: (json['held'] as num?)?.toInt() ?? 0,
    taken: (json['playlist'] as String? ?? '').isNotEmpty,
  );

  final String id;
  final String title;

  /// In the order it happens, and not the order it came out.
  final bool story;

  /// How many of it the library has.
  final int held;

  /// Whether this account already has a playlist of it.
  final bool taken;
}
