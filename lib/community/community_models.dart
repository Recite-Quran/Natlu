enum CommunityFeedTab {
  recent,
  mine;

  String get param => this == CommunityFeedTab.mine ? 'mine' : 'recent';
}

class CommunityPost {
  final String id;
  final String authorName;
  final String authorTag;
  final String body;
  final int commentCount;
  final int createdAt;
  final bool isMine;

  const CommunityPost({
    required this.id,
    required this.authorName,
    this.authorTag = '',
    required this.body,
    required this.commentCount,
    required this.createdAt,
    this.isMine = false,
  });

  factory CommunityPost.fromJson(Map<String, dynamic> json) {
    return CommunityPost(
      id: json['id'] as String? ?? '',
      authorName: json['authorName'] as String? ?? '',
      authorTag: json['authorTag'] as String? ?? '',
      body: json['body'] as String? ?? '',
      commentCount: (json['commentCount'] as num?)?.toInt() ?? 0,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      isMine: json['isMine'] == true,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'authorName': authorName,
      'authorTag': authorTag,
      'body': body,
      'commentCount': commentCount,
      'createdAt': createdAt,
      'isMine': isMine,
    };
  }

  CommunityPost copyWith({
    int? commentCount,
    bool? isMine,
  }) {
    return CommunityPost(
      id: id,
      authorName: authorName,
      authorTag: authorTag,
      body: body,
      commentCount: commentCount ?? this.commentCount,
      createdAt: createdAt,
      isMine: isMine ?? this.isMine,
    );
  }
}

/// Reply on a post.
class CommunityComment {
  final String id;
  final String postId;
  final String authorName;
  final String authorTag;
  final String body;
  final int createdAt;
  final bool isMine;

  const CommunityComment({
    required this.id,
    required this.postId,
    required this.authorName,
    this.authorTag = '',
    required this.body,
    required this.createdAt,
    this.isMine = false,
  });

  factory CommunityComment.fromJson(Map<String, dynamic> json) {
    return CommunityComment(
      id: json['id'] as String? ?? '',
      postId: json['postId'] as String? ?? '',
      authorName: json['authorName'] as String? ?? '',
      authorTag: json['authorTag'] as String? ?? '',
      body: json['body'] as String? ?? '',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      isMine: json['isMine'] == true,
    );
  }
}

class CommunityFeedPage {
  final List<CommunityPost> posts;
  final String? nextCursor;

  const CommunityFeedPage({
    required this.posts,
    required this.nextCursor,
  });
}

class CommunityCommentPage {
  final List<CommunityComment> comments;
  final String? nextCursor;

  const CommunityCommentPage({
    required this.comments,
    required this.nextCursor,
  });
}

class CommunityCommentCreated {
  final CommunityComment comment;
  final int commentCount;

  const CommunityCommentCreated({
    required this.comment,
    required this.commentCount,
  });
}

class CommunityCommentDeleted {
  final String commentId;
  final String? postId;
  final int? commentCount;

  const CommunityCommentDeleted({
    required this.commentId,
    this.postId,
    this.commentCount,
  });
}

class CommunityException implements Exception {
  final String code;
  final int statusCode;
  final int? retryAfter;

  const CommunityException(
    this.code, {
    required this.statusCode,
    this.retryAfter,
  });

  @override
  String toString() => 'CommunityException($statusCode: $code)';
}

/// Formats a timestamp in Facebook style:
/// - `< 1 min`: [justNow]
/// - `1–59 min`: [minutesAgo]
/// - same calendar day: [hoursAgo]
/// - calendar yesterday: [yesterdayAt]
/// - same calendar year: [dateAt] with [formatMonthDay]
/// - earlier year: [dateAt] with [formatMonthDayYear]
String formatFacebookTimestamp({
  required DateTime createdAt,
  required DateTime now,
  required String justNow,
  required String Function(int minutes) minutesAgo,
  required String Function(int hours) hoursAgo,
  required String Function(String time) yesterdayAt,
  required String Function(String date, String time) dateAt,
  required String Function(DateTime date) formatTime,
  required String Function(DateTime date) formatMonthDay,
  required String Function(DateTime date) formatMonthDayYear,
}) {
  final dt = createdAt.toLocal();
  final ref = now.toLocal();
  final diff = ref.difference(dt);

  if (diff.isNegative || diff.inMinutes < 1) return justNow;
  if (diff.inMinutes < 60) return minutesAgo(diff.inMinutes);

  final dtDay = DateTime(dt.year, dt.month, dt.day);
  final refDay = DateTime(ref.year, ref.month, ref.day);
  if (dtDay == refDay) return hoursAgo(diff.inHours);

  final yesterday = DateTime(ref.year, ref.month, ref.day - 1);
  final timeText = formatTime(dt);
  if (dtDay == yesterday) return yesterdayAt(timeText);

  if (dt.year == ref.year) return dateAt(formatMonthDay(dt), timeText);
  return dateAt(formatMonthDayYear(dt), timeText);
}
