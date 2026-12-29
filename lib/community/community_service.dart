import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'community_models.dart';

class CommunityService {
  CommunityService({
    http.Client? client,
    String baseUrl = defaultBaseUrl,
  })  : _client = client ?? http.Client(),
        _baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), '');

  static const String defaultBaseUrl =
      'https://quran-maglis.recitequrankarem.workers.dev/community';

  static const int maxNameLength = 32;
  static const int maxPostLength = 1000;
  static const int maxCommentLength = 600;
  static const int maxReasonLength = 200;

  static const String _deviceIdKey = 'community_device_id';
  static const String _displayNameKey = 'community_display_name';
  static const String _hiddenPostsKey = 'community_hidden_posts';
  static const String _hiddenCommentsKey = 'community_hidden_comments';
  static const String _feedCachePrefix = 'community_feed_cache_';

  static const int maxCommentsCacheEntries = 40;
  static const Duration _timeout = Duration(seconds: 12);
  static const Duration feedCacheTtl = Duration(minutes: 5);
  static const Duration commentsCacheTtl = Duration(minutes: 2);
  static const Duration refreshCooldown = Duration(seconds: 10);

  static final CommunityService instance = CommunityService();

  final http.Client _client;
  final String _baseUrl;

  String _deviceId = '';
  String _displayName = '';
  final Set<String> _hiddenPostIds = <String>{};
  final Set<String> _hiddenCommentIds = <String>{};
  final Map<CommunityFeedTab, _PagedCacheEntry<CommunityFeedPage>> _feedCache =
      {};
  final Map<String, _PagedCacheEntry<CommunityCommentPage>> _commentsCache = {};
  bool _loaded = false;
  Future<void>? _loading;

  _PagedCacheEntry<CommunityCommentPage>? _getCachedComments(String postId) {
    final entry = _commentsCache.remove(postId);
    if (entry != null) _commentsCache[postId] = entry;
    return entry;
  }

  void _putCachedComments(
    String postId,
    _PagedCacheEntry<CommunityCommentPage> entry,
  ) {
    _commentsCache.remove(postId);
    _commentsCache[postId] = entry;
    while (_commentsCache.length > maxCommentsCacheEntries) {
      _commentsCache.remove(_commentsCache.keys.first);
    }
  }

  Future<void> clearCache() async {
    _feedCache.clear();
    _commentsCache.clear();
    final prefs = await SharedPreferences.getInstance();
    for (final tab in CommunityFeedTab.values) {
      await prefs.remove(_feedCacheKey(tab));
    }
  }

  static String _feedCacheKey(CommunityFeedTab tab) =>
      '$_feedCachePrefix${tab.param}';

  static bool _isFresh(DateTime at, Duration ttl) {
    final age = DateTime.now().difference(at);
    return !age.isNegative && age < ttl;
  }

  Future<void> _loadFeedCachesFromPrefs(SharedPreferences prefs) async {
    _feedCache.clear();
    for (final tab in CommunityFeedTab.values) {
      final key = _feedCacheKey(tab);
      final raw = prefs.getString(key);
      if (raw == null || raw.isEmpty) continue;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) {
          await prefs.remove(key);
          continue;
        }
        final atMs = (decoded['at'] as num?)?.toInt();
        final limit = (decoded['limit'] as num?)?.toInt();
        final rawPosts = decoded['posts'];
        if (atMs == null || limit == null || rawPosts is! List<dynamic>) {
          await prefs.remove(key);
          continue;
        }
        final at = DateTime.fromMillisecondsSinceEpoch(atMs);
        if (!_isFresh(at, feedCacheTtl)) {
          await prefs.remove(key);
          continue;
        }
        final posts = rawPosts
            .whereType<Map<String, dynamic>>()
            .map(CommunityPost.fromJson)
            .toList();
        _feedCache[tab] = _PagedCacheEntry(
          CommunityFeedPage(
            posts: posts,
            nextCursor: decoded['nextCursor'] as String?,
          ),
          at,
          limit,
        );
      } catch (_) {
        await prefs.remove(key);
      }
    }
  }

  Future<void> _persistFeedCache(
    CommunityFeedTab tab,
    _PagedCacheEntry<CommunityFeedPage> entry,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _feedCacheKey(tab),
      jsonEncode({
        'at': entry.at.millisecondsSinceEpoch,
        'limit': entry.limit,
        'nextCursor': entry.value.nextCursor,
        'posts': [for (final p in entry.value.posts) p.toJson()],
      }),
    );
  }

  String get deviceId => _deviceId;
  String get displayName => _displayName;
  Set<String> get hiddenPostIds => Set.unmodifiable(_hiddenPostIds);
  Set<String> get hiddenCommentIds => Set.unmodifiable(_hiddenCommentIds);

  Future<void> loadLocal() async {
    if (_loaded) return;
    await (_loading ??= _loadLocalImpl().whenComplete(() => _loading = null));
  }

  Future<void> _loadLocalImpl() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString(_deviceIdKey) ?? '';
    if (id.length < 8) {
      id = _generateDeviceId();
      await prefs.setString(_deviceIdKey, id);
    }
    _deviceId = id;
    _displayName = (prefs.getString(_displayNameKey) ?? '').trim();
    _hiddenPostIds
      ..clear()
      ..addAll(prefs.getStringList(_hiddenPostsKey) ?? const []);
    _hiddenCommentIds
      ..clear()
      ..addAll(prefs.getStringList(_hiddenCommentsKey) ?? const []);
    await _loadFeedCachesFromPrefs(prefs);
    _loaded = true;
  }

  Future<String> saveDisplayName(String raw) async {
    await loadLocal();
    final trimmed = raw.trim();
    final clean = trimmed.length > maxNameLength
        ? trimmed.substring(0, maxNameLength)
        : trimmed;
    if (clean.isEmpty) return _displayName;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_displayNameKey, clean);
    _displayName = clean;
    return clean;
  }

  Future<void> hidePost(String postId) async {
    await loadLocal();
    if (!_hiddenPostIds.add(postId)) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_hiddenPostsKey, _hiddenPostIds.toList());
  }

  Future<void> hideComment(String commentId) async {
    await loadLocal();
    if (!_hiddenCommentIds.add(commentId)) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_hiddenCommentsKey, _hiddenCommentIds.toList());
  }

  Future<CommunityFeedPage> fetchPosts({
    CommunityFeedTab tab = CommunityFeedTab.recent,
    String? cursor,
    int limit = 20,
    bool forceRefresh = false,
  }) async {
    await loadLocal();
    final isFirstPage = cursor == null || cursor.isEmpty;
    if (!forceRefresh && isFirstPage) {
      final cached = _feedCache[tab];
      if (cached != null &&
          cached.limit == limit &&
          _isFresh(cached.at, feedCacheTtl)) {
        return cached.value;
      }
    }
    final params = <String, String>{
      if (tab == CommunityFeedTab.mine) 'mine': '1',
      'limit': '$limit',
      if (!isFirstPage) 'cursor': cursor,
    };
    final uri = Uri.parse('$_baseUrl/posts').replace(queryParameters: params);
    final res = await _client
        .get(uri, headers: {'X-Device-Id': _deviceId})
        .timeout(_timeout);
    final data = _decode(res);
    final rawPosts = data['posts'];
    if (rawPosts is! List<dynamic>) {
      throw CommunityException('invalid_response', statusCode: res.statusCode);
    }
    final posts = rawPosts
        .whereType<Map<String, dynamic>>()
        .map(CommunityPost.fromJson)
        .toList();
    final page = CommunityFeedPage(
      posts: posts,
      nextCursor: data['nextCursor'] as String?,
    );
    if (isFirstPage) {
      final entry = _PagedCacheEntry(page, DateTime.now(), limit);
      _feedCache[tab] = entry;
      await _persistFeedCache(tab, entry);
    }
    return page;
  }

  Future<CommunityPost> createPost(String body) async {
    await loadLocal();
    final res = await _client
        .post(
          Uri.parse('$_baseUrl/posts'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({
            'authorName': _displayName,
            'deviceId': _deviceId,
            'body': body.trim(),
          }),
        )
        .timeout(_timeout);
    final data = _decode(res);
    final postMap = data['post'];
    if (postMap is! Map<String, dynamic>) {
      throw CommunityException('invalid_response', statusCode: res.statusCode);
    }
    final created = CommunityPost.fromJson(postMap);
    for (final tab in CommunityFeedTab.values) {
      final cached = _feedCache[tab];
      if (cached == null) continue;
      final updated = [
        created,
        ...cached.value.posts.where((p) => p.id != created.id),
      ];
      final entry = _PagedCacheEntry(
        CommunityFeedPage(posts: updated, nextCursor: cached.value.nextCursor),
        cached.at,
        cached.limit,
      );
      _feedCache[tab] = entry;
      await _persistFeedCache(tab, entry);
    }
    return created;
  }

  Future<CommunityCommentPage> fetchComments(
    String postId, {
    String? cursor,
    int limit = 50,
    bool forceRefresh = false,
  }) async {
    await loadLocal();
    final isFirstPage = cursor == null || cursor.isEmpty;
    if (!forceRefresh && isFirstPage) {
      final cached = _getCachedComments(postId);
      if (cached != null &&
          cached.limit == limit &&
          _isFresh(cached.at, commentsCacheTtl)) {
        return cached.value;
      }
    }
    final params = <String, String>{
      'limit': '$limit',
      if (!isFirstPage) 'cursor': cursor,
    };
    final uri = Uri.parse(
      '$_baseUrl/posts/${Uri.encodeComponent(postId)}/comments',
    ).replace(queryParameters: params);
    final res = await _client
        .get(uri, headers: {'X-Device-Id': _deviceId})
        .timeout(_timeout);
    final data = _decode(res);
    final raw = data['comments'];
    if (raw is! List<dynamic>) {
      throw CommunityException('invalid_response', statusCode: res.statusCode);
    }
    final page = CommunityCommentPage(
      comments: raw
          .whereType<Map<String, dynamic>>()
          .map(CommunityComment.fromJson)
          .toList(),
      nextCursor: data['nextCursor'] as String?,
    );
    if (isFirstPage) {
      _putCachedComments(
        postId,
        _PagedCacheEntry(page, DateTime.now(), limit),
      );
    }
    return page;
  }

  Future<CommunityCommentCreated> createComment(
    String postId,
    String body,
  ) async {
    await loadLocal();
    final res = await _client
        .post(
          Uri.parse('$_baseUrl/posts/${Uri.encodeComponent(postId)}/comments'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({
            'authorName': _displayName,
            'deviceId': _deviceId,
            'body': body.trim(),
          }),
        )
        .timeout(_timeout);
    final data = _decode(res);
    final commentMap = data['comment'];
    if (commentMap is! Map<String, dynamic>) {
      throw CommunityException('invalid_response', statusCode: res.statusCode);
    }
    final comment = CommunityComment.fromJson(commentMap);
    final commentCount = (data['commentCount'] as num?)?.toInt() ?? 0;
    final cachedComments = _getCachedComments(postId);
    if (cachedComments != null && cachedComments.value.nextCursor == null) {
      final seen = cachedComments.value.comments.any((c) => c.id == comment.id);
      if (!seen) {
        _putCachedComments(
          postId,
          _PagedCacheEntry(
            CommunityCommentPage(
              comments: [...cachedComments.value.comments, comment],
              nextCursor: null,
            ),
            cachedComments.at,
            cachedComments.limit,
          ),
        );
      }
    }
    await _updateCachedPost(
      postId,
      (p) => p.copyWith(commentCount: commentCount),
    );
    return CommunityCommentCreated(
      comment: comment,
      commentCount: commentCount,
    );
  }

  Future<void> deletePost(String postId) async {
    await loadLocal();
    final res = await _client
        .delete(
          Uri.parse('$_baseUrl/posts/${Uri.encodeComponent(postId)}'),
          headers: {'X-Device-Id': _deviceId},
        )
        .timeout(_timeout);
    _decode(res);
    _commentsCache.remove(postId);
    for (final entry in _feedCache.entries.toList()) {
      final filtered =
          entry.value.value.posts.where((p) => p.id != postId).toList();
      if (filtered.length == entry.value.value.posts.length) continue;
      final updated = _PagedCacheEntry(
        CommunityFeedPage(
          posts: filtered,
          nextCursor: entry.value.value.nextCursor,
        ),
        entry.value.at,
        entry.value.limit,
      );
      _feedCache[entry.key] = updated;
      await _persistFeedCache(entry.key, updated);
    }
  }

  Future<CommunityCommentDeleted> deleteComment(String commentId) async {
    await loadLocal();
    final res = await _client
        .delete(
          Uri.parse('$_baseUrl/comments/${Uri.encodeComponent(commentId)}'),
          headers: {'X-Device-Id': _deviceId},
        )
        .timeout(_timeout);
    final data = _decode(res);
    final postId = data['postId'] as String?;
    final commentCount = (data['commentCount'] as num?)?.toInt();
    if (postId != null) {
      final cachedComments = _getCachedComments(postId);
      if (cachedComments != null) {
        _putCachedComments(
          postId,
          _PagedCacheEntry(
            CommunityCommentPage(
              comments: cachedComments.value.comments
                  .where((c) => c.id != commentId)
                  .toList(),
              nextCursor: cachedComments.value.nextCursor,
            ),
            cachedComments.at,
            cachedComments.limit,
          ),
        );
      }
      if (commentCount != null) {
        await _updateCachedPost(
          postId,
          (p) => p.copyWith(commentCount: commentCount),
        );
      }
    }
    return CommunityCommentDeleted(
      commentId: commentId,
      postId: postId,
      commentCount: commentCount,
    );
  }

  Future<void> _updateCachedPost(
    String postId,
    CommunityPost Function(CommunityPost current) transform,
  ) async {
    for (final entry in _feedCache.entries.toList()) {
      final posts = entry.value.value.posts;
      final idx = posts.indexWhere((p) => p.id == postId);
      if (idx == -1) continue;
      final updatedPosts = List<CommunityPost>.of(posts);
      updatedPosts[idx] = transform(posts[idx]);
      final updated = _PagedCacheEntry(
        CommunityFeedPage(
          posts: updatedPosts,
          nextCursor: entry.value.value.nextCursor,
        ),
        entry.value.at,
        entry.value.limit,
      );
      _feedCache[entry.key] = updated;
      await _persistFeedCache(entry.key, updated);
    }
  }

  Future<void> report({
    required String targetType,
    required String targetId,
    String reason = '',
  }) async {
    await loadLocal();
    final res = await _client
        .post(
          Uri.parse('$_baseUrl/report'),
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({
            'targetType': targetType,
            'targetId': targetId,
            'deviceId': _deviceId,
            'reason': reason.trim(),
          }),
        )
        .timeout(_timeout);
    _decode(res);
  }

  Map<String, dynamic> _decode(http.Response res) {
    final bool ok = res.statusCode >= 200 && res.statusCode < 300;
    Map<String, dynamic>? data;
    if (res.body.isNotEmpty) {
      try {
        final decoded = jsonDecode(res.body);
        if (decoded is Map<String, dynamic>) {
          data = decoded;
        }
      } catch (_) {
        if (ok) {
          throw CommunityException('invalid_response', statusCode: res.statusCode);
        }
      }
    }
    if (!ok) {
      throw CommunityException(
        data?['error'] as String? ?? 'request_failed',
        statusCode: res.statusCode,
        retryAfter: (data?['retryAfter'] as num?)?.toInt(),
      );
    }
    if (data == null && res.body.isNotEmpty) {
      throw CommunityException('invalid_response', statusCode: res.statusCode);
    }
    return data ?? const {};
  }

  static String _generateDeviceId() {
    final rng = Random.secure();
    final bytes = List<int>.generate(12, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

class _PagedCacheEntry<T> {
  final T value;
  final DateTime at;
  final int limit;

  const _PagedCacheEntry(this.value, this.at, this.limit);
}
