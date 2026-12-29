import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:the_great_quran/community/community_models.dart';
import 'package:the_great_quran/community/community_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('loadLocal generates persistent deviceId and stores display name', () async {
    final service = CommunityService(client: MockClient((_) async => http.Response('{}', 200)));
    await service.loadLocal();
    final firstId = service.deviceId;
    expect(firstId.length, greaterThanOrEqualTo(8));
    expect(service.displayName, isEmpty);

    await service.saveDisplayName('  Ahmad  ');
    expect(service.displayName, 'Ahmad');

    await service.hidePost('post_1');
    await service.hideComment('comment_1');
    expect(service.hiddenPostIds, contains('post_1'));
    expect(service.hiddenCommentIds, contains('comment_1'));

    final reloaded = CommunityService(client: MockClient((_) async => http.Response('{}', 200)));
    await reloaded.loadLocal();
    expect(reloaded.deviceId, firstId);
    expect(reloaded.displayName, 'Ahmad');
    expect(reloaded.hiddenPostIds, contains('post_1'));
    expect(reloaded.hiddenCommentIds, contains('comment_1'));
  });

  test('fetchPosts sends X-Device-Id header (not query), caches first page, and parses authorTag/isMine', () async {
    Uri? captured;
    String? deviceHeader;
    int hitCount = 0;
    final service = CommunityService(
      baseUrl: 'https://example.test/community',
      client: MockClient((req) async {
        hitCount++;
        captured = req.url;
        deviceHeader = req.headers['X-Device-Id'];
        return http.Response(
          jsonEncode({
            'posts': [
              {
                'id': 'p1234567',
                'authorName': 'Ali',
                'authorTag': 'a3f9',
                'body': 'Salam',
                'commentCount': 2,
                'createdAt': 1000,
                'isMine': true,
              },
            ],
            'nextCursor': '1000_p1234567',
          }),
          200,
        );
      }),
    );

    final page = await service.fetchPosts(tab: CommunityFeedTab.mine, limit: 15);
    // Second call within TTL must hit in-memory cache (0 extra requests).
    final cached = await service.fetchPosts(tab: CommunityFeedTab.mine, limit: 15);
    // forceRefresh bypasses cache.
    await service.fetchPosts(
      tab: CommunityFeedTab.mine,
      limit: 15,
      forceRefresh: true,
    );

    expect(hitCount, 2);
    expect(cached.posts.first.id, 'p1234567');
    expect(captured?.queryParameters['mine'], '1');
    expect(captured?.queryParameters.containsKey('sort'), isFalse);
    expect(captured?.queryParameters['limit'], '15');
    expect(captured?.queryParameters.containsKey('deviceId'), isFalse);
    expect(deviceHeader, service.deviceId);
    expect(page.posts.length, 1);
    expect(page.posts.first.authorName, 'Ali');
    expect(page.posts.first.authorTag, 'a3f9');
    expect(page.posts.first.isMine, isTrue);
    expect(page.posts.first.copyWith(commentCount: 3).authorTag, 'a3f9');
    expect(page.posts.first.copyWith(commentCount: 3).isMine, isTrue);
    expect(page.nextCursor, '1000_p1234567');
  });

  test('deletePost and deleteComment send X-Device-Id header and update caches', () async {
    final deletedHeaders = <String?>[];
    final service = CommunityService(
      baseUrl: 'https://example.test/community',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path.endsWith('/posts')) {
          return http.Response(
            jsonEncode({
              'posts': [
                {
                  'id': 'p1234567',
                  'authorName': 'Me',
                  'authorTag': 'aaaa',
                  'body': 'Hi',
                  'commentCount': 1,
                  'createdAt': 1000,
                  'isMine': true,
                },
              ],
              'nextCursor': null,
            }),
            200,
          );
        }
        if (req.method == 'GET' && req.url.path.endsWith('/comments')) {
          return http.Response(
            jsonEncode({
              'comments': [
                {
                  'id': 'c1234567',
                  'postId': 'p1234567',
                  'authorName': 'Me',
                  'authorTag': 'aaaa',
                  'body': 'Reply',
                  'createdAt': 1001,
                  'isMine': true,
                },
              ],
              'nextCursor': null,
            }),
            200,
          );
        }
        if (req.method == 'DELETE' && req.url.path.endsWith('/comments/c1234567')) {
          deletedHeaders.add(req.headers['X-Device-Id']);
          return http.Response(
            jsonEncode({
              'ok': true,
              'deletedCommentId': 'c1234567',
              'postId': 'p1234567',
              'commentCount': 0,
            }),
            200,
          );
        }
        if (req.method == 'DELETE' && req.url.path.endsWith('/posts/p1234567')) {
          deletedHeaders.add(req.headers['X-Device-Id']);
          return http.Response(
            jsonEncode({'ok': true, 'deletedPostId': 'p1234567'}),
            200,
          );
        }
        return http.Response('{}', 200);
      }),
    );

    await service.fetchPosts();
    await service.fetchComments('p1234567');

    final delC = await service.deleteComment('c1234567');
    expect(delC.commentCount, 0);
    expect((await service.fetchComments('p1234567')).comments, isEmpty);
    expect((await service.fetchPosts()).posts.first.commentCount, 0);

    await service.deletePost('p1234567');
    expect((await service.fetchPosts()).posts, isEmpty);
    expect(deletedHeaders, [service.deviceId, service.deviceId]);
  });

  test('fetchComments sends cursor and parses CommunityCommentPage', () async {
    Uri? captured;
    final service = CommunityService(
      baseUrl: 'https://example.test/community',
      client: MockClient((req) async {
        captured = req.url;
        return http.Response(
          jsonEncode({
            'comments': [
              {
                'id': 'c1234567',
                'postId': 'p1234567',
                'authorName': 'Ali',
                'authorTag': 'b4e1',
                'body': 'Reply',
                'createdAt': 2000,
              },
            ],
            'nextCursor': '2000_c1234567',
          }),
          200,
        );
      }),
    );

    final page = await service.fetchComments(
      'p1234567',
      cursor: '1999_c0000000',
      limit: 25,
    );

    expect(captured?.queryParameters['cursor'], '1999_c0000000');
    expect(captured?.queryParameters['limit'], '25');
    expect(page.comments.length, 1);
    expect(page.comments.first.authorTag, 'b4e1');
    expect(page.nextCursor, '2000_c1234567');
  });

  test('concurrent loadLocal calls share one generated deviceId', () async {
    final service = CommunityService(
      baseUrl: 'https://example.test/community',
      client: MockClient((_) async => http.Response('{}', 200)),
    );
    await Future.wait([service.loadLocal(), service.loadLocal(), service.loadLocal()]);
    final prefs = await SharedPreferences.getInstance();
    expect(service.deviceId.length, greaterThanOrEqualTo(8));
    expect(prefs.getString('community_device_id'), service.deviceId);
  });

  test('fetchComments cache checks limit before returning cached page', () async {
    int hits = 0;
    final service = CommunityService(
      baseUrl: 'https://example.test/community',
      client: MockClient((req) async {
        hits++;
        return http.Response(
          jsonEncode({'comments': [], 'nextCursor': null}),
          200,
        );
      }),
    );
    await service.fetchComments('p1234567', limit: 5);
    await service.fetchComments('p1234567', limit: 5);
    await service.fetchComments('p1234567', limit: 50);
    expect(hits, 2);
  });

  test('createPost, createComment, and report send expected payloads', () async {
    final calls = <Map<String, dynamic>>[];
    final service = CommunityService(
      baseUrl: 'https://example.test/community',
      client: MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        calls.add({'path': req.url.path, 'body': body});
        if (req.url.path.endsWith('/posts')) {
          return http.Response(
            jsonEncode({
              'post': {
                'id': 'p1234567',
                'authorName': 'Noor',
                'authorTag': '11aa',
                'body': 'Hello',
                'commentCount': 0,
                'createdAt': 2000,
              },
            }),
            201,
          );
        }
        if (req.url.path.endsWith('/comments')) {
          return http.Response(
            jsonEncode({
              'comment': {
                'id': 'c1234567',
                'postId': 'p1234567',
                'authorName': 'Noor',
                'authorTag': '11aa',
                'body': 'Reply',
                'createdAt': 2001,
              },
              'commentCount': 1,
            }),
            201,
          );
        }
        return http.Response(jsonEncode({'ok': true}), 201);
      }),
    );

    await service.saveDisplayName('Noor');
    final post = await service.createPost('Hello');
    expect(post.id, 'p1234567');
    expect(post.authorTag, '11aa');

    final comment = await service.createComment(post.id, 'Reply');
    expect(comment.commentCount, 1);
    expect(comment.comment.postId, post.id);
    expect(comment.comment.authorTag, '11aa');

    await service.report(targetType: 'comment', targetId: 'c1234567', reason: 'spam');
    expect(calls[2]['body']['targetType'], 'comment');
  });

  test('non-2xx responses throw CommunityException with retryAfter', () async {
    final service = CommunityService(
      baseUrl: 'https://example.test/community',
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({'error': 'rate_limited', 'retryAfter': 10}),
          429,
        ),
      ),
    );

    await expectLater(
      service.createPost('hi'),
      throwsA(
        isA<CommunityException>()
            .having((e) => e.statusCode, 'statusCode', 429)
            .having((e) => e.code, 'code', 'rate_limited')
            .having((e) => e.retryAfter, 'retryAfter', 10),
      ),
    );
  });

  test('malformed or invalid 2xx responses throw CommunityException', () async {
    final htmlService = CommunityService(
      baseUrl: 'https://example.test/community',
      client: MockClient((_) async => http.Response('<html>portal</html>', 200)),
    );
    await expectLater(
      htmlService.fetchPosts(),
      throwsA(
        isA<CommunityException>()
            .having((e) => e.statusCode, 'statusCode', 200)
            .having((e) => e.code, 'code', 'invalid_response'),
      ),
    );

    final missingFieldService = CommunityService(
      baseUrl: 'https://example.test/community',
      client: MockClient((_) async => http.Response(jsonEncode({'ok': true}), 201)),
    );
    await expectLater(
      missingFieldService.createPost('hello'),
      throwsA(
        isA<CommunityException>()
            .having((e) => e.statusCode, 'statusCode', 201)
            .having((e) => e.code, 'code', 'invalid_response'),
      ),
    );
  });

  test('formatFacebookTimestamp follows Facebook relative and absolute rules', () {
    final now = DateTime(2026, 5, 12, 16, 30);

    String fmt(DateTime createdAt) => formatFacebookTimestamp(
          createdAt: createdAt,
          now: now,
          justNow: 'Just now',
          minutesAgo: (m) => '${m}m',
          hoursAgo: (h) => '${h}h',
          yesterdayAt: (time) => 'Yesterday at $time',
          dateAt: (date, time) => '$date at $time',
          formatTime: (d) {
            final hour12 = d.hour == 0 ? 12 : (d.hour > 12 ? d.hour - 12 : d.hour);
            final suffix = d.hour >= 12 ? 'PM' : 'AM';
            final min = d.minute.toString().padLeft(2, '0');
            return '$hour12:$min $suffix';
          },
          formatMonthDay: (d) => '${d.month}/${d.day}',
          formatMonthDayYear: (d) => '${d.month}/${d.day}/${d.year}',
        );

    expect(fmt(DateTime(2026, 5, 12, 16, 35)), 'Just now');
    expect(fmt(DateTime(2026, 5, 12, 16, 29, 30)), 'Just now');
    expect(fmt(DateTime(2026, 5, 12, 16, 25)), '5m');
    expect(fmt(DateTime(2026, 5, 12, 13, 30)), '3h');
    expect(fmt(DateTime(2026, 5, 11, 21, 15)), 'Yesterday at 9:15 PM');
    expect(fmt(DateTime(2026, 5, 2, 8, 5)), '5/2 at 8:05 AM');
    expect(fmt(DateTime(2025, 12, 31, 23, 59)), '12/31/2025 at 11:59 PM');
  });

  test('persistent SharedPreferences feed cache survives fresh CommunityService instances and mutations', () async {
    int getHits = 0;
    MockClient makeClient() => MockClient((req) async {
          if (req.method == 'GET' && req.url.path.endsWith('/posts')) {
            getHits++;
            final isMine = req.url.queryParameters['mine'] == '1';
            return http.Response(
              jsonEncode({
                'posts': isMine
                    ? []
                    : [
                        {
                          'id': 'p_cached_1',
                          'authorName': 'Ali',
                          'authorTag': 'a3f9c2',
                          'body': 'Cached post',
                          'commentCount': 0,
                          'createdAt': 1000,
                          'isMine': false,
                        },
                      ],
                'nextCursor': isMine ? null : '1000_p_cached_1',
              }),
              200,
            );
          }
          if (req.method == 'POST' && req.url.path.endsWith('/posts')) {
            return http.Response(
              jsonEncode({
                'post': {
                  'id': 'p_new_2',
                  'authorName': 'Me',
                  'authorTag': 'b4e1d0',
                  'body': 'New post',
                  'commentCount': 0,
                  'createdAt': 2000,
                  'isMine': true,
                },
              }),
              201,
            );
          }
          if (req.method == 'DELETE' && req.url.path.endsWith('/posts/p_new_2')) {
            return http.Response(
              jsonEncode({'ok': true, 'deletedPostId': 'p_new_2'}),
              200,
            );
          }
          return http.Response('{}', 200);
        });

    // Instance 1 fetches from network and populates persistent cache.
    final first = CommunityService(
      baseUrl: 'https://example.test/community',
      client: makeClient(),
    );
    await first.saveDisplayName('Me');
    final initial = await first.fetchPosts();
    expect(initial.posts.length, 1);
    expect(getHits, 1);
    final initialMine = await first.fetchPosts(tab: CommunityFeedTab.mine);
    expect(initialMine.posts, isEmpty);
    expect(getHits, 2);

    // Instance 2 (simulating app restart) serves from SharedPreferences with 0 HTTP GETs.
    final restarted = CommunityService(
      baseUrl: 'https://example.test/community',
      client: makeClient(),
    );
    final fromDisk = await restarted.fetchPosts();
    expect(getHits, 2);
    expect(fromDisk.posts.first.id, 'p_cached_1');
    expect(fromDisk.posts.first.authorTag, 'a3f9c2');
    expect(fromDisk.nextCursor, '1000_p_cached_1');

    // Different limit bypasses mismatched cached page.
    await restarted.fetchPosts(limit: 5);
    expect(getHits, 3);

    // Reset back to limit 20 so mutations below persist on default page.
    await restarted.fetchPosts();
    expect(getHits, 4);

    // Mutations update both Recent and My Posts persisted caches in place.
    await restarted.createPost('New post');

    final afterMutate = CommunityService(
      baseUrl: 'https://example.test/community',
      client: makeClient(),
    );
    final mutatedFeed = await afterMutate.fetchPosts();
    final mutatedMine = await afterMutate.fetchPosts(tab: CommunityFeedTab.mine);
    expect(getHits, 4);
    expect(mutatedFeed.posts.map((p) => p.id), ['p_new_2', 'p_cached_1']);
    expect(mutatedMine.posts.map((p) => p.id), ['p_new_2']);

    // Delete updates both persisted caches in place.
    await afterMutate.deletePost('p_new_2');
    final afterDelete = CommunityService(
      baseUrl: 'https://example.test/community',
      client: makeClient(),
    );
    final deletedFeed = await afterDelete.fetchPosts();
    final deletedMine = await afterDelete.fetchPosts(tab: CommunityFeedTab.mine);
    expect(getHits, 4);
    expect(deletedFeed.posts.map((p) => p.id), ['p_cached_1']);
    expect(deletedMine.posts, isEmpty);

    // clearCache wipes memory and disk so next fetch hits the network.
    await afterDelete.clearCache();
    await afterDelete.fetchPosts();
    expect(getHits, 5);
  });

  test('corrupt or expired persisted feed cache falls back cleanly to network', () async {
    int getHits = 0;
    final expiredAt = DateTime.now()
        .subtract(CommunityService.feedCacheTtl + const Duration(seconds: 5))
        .millisecondsSinceEpoch;
    SharedPreferences.setMockInitialValues({
      'community_feed_cache_recent': '{not valid json',
      'community_feed_cache_mine': jsonEncode({
        'at': expiredAt,
        'limit': 20,
        'nextCursor': null,
        'posts': [],
      }),
    });

    final service = CommunityService(
      baseUrl: 'https://example.test/community',
      client: MockClient((_) async {
        getHits++;
        return http.Response(
          jsonEncode({'posts': [], 'nextCursor': null}),
          200,
        );
      }),
    );

    await service.fetchPosts(tab: CommunityFeedTab.recent);
    await service.fetchPosts(tab: CommunityFeedTab.mine);
    expect(getHits, 2);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('community_feed_cache_recent'), isNotNull);
    expect(prefs.getString('community_feed_cache_mine'), isNotNull);
  });

  test('comments cache evicts least recently used beyond cap and refreshes on hits and mutations', () async {
    final hits = <String, int>{};
    final service = CommunityService(
      baseUrl: 'https://example.test/community',
      client: MockClient((req) async {
        if (req.method == 'POST' && req.url.path.endsWith('/comments')) {
          final id = req.url.pathSegments[req.url.pathSegments.length - 2];
          return http.Response(
            jsonEncode({
              'comment': {
                'id': 'c_$id',
                'postId': id,
                'body': 'Nice',
                'authorName': 'Ali',
                'createdAt': 1700000000000,
                'isMine': true,
              },
              'commentCount': 1,
            }),
            200,
          );
        }
        final id = req.url.pathSegments[req.url.pathSegments.length - 2];
        hits[id] = (hits[id] ?? 0) + 1;
        return http.Response(
          jsonEncode({'comments': [], 'nextCursor': null}),
          200,
        );
      }),
    );

    const total = CommunityService.maxCommentsCacheEntries;
    for (var i = 0; i < total; i++) {
      await service.fetchComments('post_$i');
    }
    // Promote post_0 via cache hit so post_1 becomes least recently used.
    await service.fetchComments('post_0');
    expect(hits['post_0'], 1);

    // Adding one more entry evicts post_1, keeping post_0 cached.
    await service.fetchComments('post_overflow');
    await service.fetchComments('post_0');
    await service.fetchComments('post_1');
    expect(hits['post_0'], 1);
    expect(hits['post_1'], 2);

    // Mutating post_2 via addComment promotes it ahead of post_3.
    await service.addComment('post_2', 'Salam');
    await service.fetchComments('post_overflow_2');
    await service.fetchComments('post_2');
    await service.fetchComments('post_3');
    expect(hits['post_2'], 1);
    expect(hits['post_3'], 2);
  });
}
