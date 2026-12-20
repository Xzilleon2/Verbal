/// The signed-in user, as the app sees it.
///
/// The app reads this object (through [AppData]) instead of asking Firebase
/// each time. It is filled from the Firestore document `users/{uid}`.
class User {
  final String? uid;
  final String? email;
  final String? displayName;
  final DateTime? createdAt;
  final DateTime? lastLoginAt;
  final String? termsVersion;

  User({
    this.uid,
    this.email,
    this.displayName,
    this.createdAt,
    this.lastLoginAt,
    this.termsVersion,
  });

  /// Name to show on screen: the display name, else the part of the email
  /// before the @.
  String get name {
    final n = displayName?.trim() ?? '';
    if (n.isNotEmpty) return n;
    final e = email ?? '';
    return e.contains('@') ? e.split('@').first : 'User';
  }

  /// Up to two initials for the avatar, e.g. "Joseph Mejos" -> "JM".
  String get initials {
    final parts = name.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return (parts.first[0] + parts.last[0]).toUpperCase();
  }

  factory User.fromMap(Map<String, dynamic> m) => User(
        uid: m['uid'] as String?,
        email: m['email'] as String?,
        displayName: m['displayName'] as String?,
        createdAt: _date(m['createdAt']),
        lastLoginAt: _date(m['lastLoginAt']),
        termsVersion: m['termsVersion'] as String?,
      );

  Map<String, dynamic> toMap() => {
        'uid': uid,
        'email': email,
        'displayName': displayName,
        'createdAt': createdAt?.millisecondsSinceEpoch,
        'lastLoginAt': lastLoginAt?.millisecondsSinceEpoch,
        'termsVersion': termsVersion,
      };

  User copyWith({String? displayName}) => User(
        uid: uid,
        email: email,
        displayName: displayName ?? this.displayName,
        createdAt: createdAt,
        lastLoginAt: lastLoginAt,
        termsVersion: termsVersion,
      );
}

/// Reads a date that may be a Firestore Timestamp, milliseconds or a DateTime.
DateTime? _date(dynamic v) {
  if (v == null) return null;
  if (v is DateTime) return v;
  if (v is num) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
  try {
    return (v as dynamic).toDate() as DateTime; // Firestore Timestamp
  } catch (_) {
    return null;
  }
}