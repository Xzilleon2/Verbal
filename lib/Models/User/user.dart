import 'package:flutter/foundation.dart' show protected;
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

/// The signed-in user: the data and the SQL for the `profiles` table, in one
/// class.
///
/// Every query is `@protected`: only a subclass of [User] (the controller) may
/// call it. Screens and other services go through the controller and never
/// query the database themselves. (Dart has no `protected` keyword; the
/// annotation makes the analyzer warn about any use outside a subclass.)
///
/// The queries throw when they fail. The caller decides what to do.
/// Table, policies and triggers: 20261221181500_create_profiles.sql
/// Account deletion: 20261221181700_delete_my_account.sql
class User {
  static const String _table = 'profiles';

  final String? uid; // = profiles.id = the Supabase auth user id
  final String? email;
  final String? displayName;
  final DateTime? createdAt;
  final DateTime? lastLoginAt;
  final String? termsVersion;

  const User({
    this.uid,
    this.email,
    this.displayName,
    this.createdAt,
    this.lastLoginAt,
    this.termsVersion,
  });

  // ---------- data ----------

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

  /// From a `profiles` row (snake_case column names).
  factory User.fromMap(Map<String, dynamic> m) => User(
        uid: m['id'] as String?,
        email: m['email'] as String?,
        displayName: m['display_name'] as String?,
        createdAt: _date(m['created_at']),
        lastLoginAt: _date(m['last_login_at']),
        termsVersion: m['terms_version'] as String?,
      );

  /// The columns the app writes. `created_at` and `last_login_at` are set by
  /// the database.
  Map<String, dynamic> toMap() => {
        'id': uid,
        'email': email,
        'display_name': displayName,
        'terms_version': termsVersion,
      };

  User copyWith({String? displayName, String? termsVersion}) => User(
        uid: uid,
        email: email,
        displayName: displayName ?? this.displayName,
        createdAt: createdAt,
        lastLoginAt: lastLoginAt,
        termsVersion: termsVersion ?? this.termsVersion,
      );

  /// Reads a date that may be an ISO string (Postgres), milliseconds or a
  /// DateTime.
  static DateTime? _date(dynamic v) {
    if (v == null) return null;
    if (v is DateTime) return v;
    if (v is num) return DateTime.fromMillisecondsSinceEpoch(v.toInt());
    if (v is String) return DateTime.tryParse(v)?.toLocal();
    return null;
  }

  // ---------- SQL (protected) ----------

  sb.SupabaseClient get _db => sb.Supabase.instance.client;

  /// The profile row of [uid], or null when there is no row yet.
  @protected
  Future<User?> selectProfile(String uid) async {
    final row = await _db.from(_table).select().eq('id', uid).maybeSingle();
    return row == null ? null : User.fromMap(row);
  }

  /// Creates the row. Fails if it already exists.
  @protected
  Future<void> insertProfile(User user) async {
    await _db.from(_table).insert(user.toMap());
  }

  /// Creates the row or updates the columns in [toMap].
  @protected
  Future<void> upsertProfile(User user) async {
    await _db.from(_table).upsert(user.toMap());
  }

  @protected
  Future<void> updateLastLogin(String uid) async {
    await _db
        .from(_table)
        .update({'last_login_at': DateTime.now().toUtc().toIso8601String()})
        .eq('id', uid);
  }

  @protected
  Future<void> updateDisplayName(String uid, String name) async {
    await _db.from(_table).update({'display_name': name}).eq('id', uid);
  }

  /// Deletes the auth user and, by cascade, the profile and all their data.
  /// Calls the `delete_my_account` function.
  @protected
  Future<void> deleteAccountAndData() async {
    await _db.rpc('delete_my_account');
  }
}