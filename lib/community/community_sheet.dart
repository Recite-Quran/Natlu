import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_state.dart';
import '../l10n/l10n.dart';
import '../ui/design/ui_style.dart';
import '../ui/widgets/dialogs/dialog_base.dart';
import 'community_models.dart';
import 'community_service.dart';

/// Isolated Community modal bottom sheet matching [MeetingScreen] and
/// [SurahPickerSheet] conventions.
class CommunitySheet extends StatefulWidget {
  final CommunityService? service;

  const CommunitySheet({super.key, this.service});

  static Future<void> open(BuildContext context) {
    return AppSheets.show<void>(
      context,
      useRootNavigator: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (_) => const CommunitySheet(),
    );
  }

  @override
  State<CommunitySheet> createState() => _CommunitySheetState();
}

class _CommunitySheetState extends State<CommunitySheet> {
  late final CommunityService _service =
      widget.service ?? CommunityService.instance;

  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _composerCtrl = TextEditingController();
  final TextEditingController _replyCtrl = TextEditingController();

  bool _initializing = true;
  bool _editingName = false;
  bool _loadingPosts = false;
  bool _loadingMore = false;
  bool _posting = false;
  String? _postsError;

  int _postsReqGen = 0;
  int _commentsReqGen = 0;
  DateTime? _lastFeedRefresh;
  DateTime? _lastCommentsRefresh;

  CommunityFeedTab _tab = CommunityFeedTab.recent;
  List<CommunityPost> _posts = [];
  String? _nextCursor;

  CommunityPost? _activePost;
  bool _loadingComments = false;
  bool _loadingMoreComments = false;
  bool _replying = false;
  String? _commentsError;
  String? _commentsCursor;
  List<CommunityComment> _comments = [];

  String? _toast;
  Timer? _toastTimer;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    _nameCtrl.dispose();
    _composerCtrl.dispose();
    _replyCtrl.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    await _service.loadLocal();
    if (!mounted) return;
    _nameCtrl.text = _service.displayName;
    final bool needsName = _service.displayName.isEmpty;
    setState(() {
      _initializing = false;
      _editingName = needsName;
    });
    if (!needsName) {
      await _loadPosts(reset: true);
    }
  }

  void _showToast(String message) {
    if (!mounted) return;
    _toastTimer?.cancel();
    setState(() => _toast = message);
    _toastTimer = Timer(const Duration(milliseconds: 2000), () {
      if (!mounted) return;
      setState(() => _toast = null);
    });
  }

  String _formatTime(
    AppLocalizations l10n,
    int createdAtMs, {
    required DateTime now,
    required MaterialLocalizations ml,
    required bool use24h,
  }) {
    return formatFacebookTimestamp(
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdAtMs),
      now: now,
      justNow: l10n.communityJustNow,
      minutesAgo: (m) => l10n.communityMinutesAgo(l10n.digits(m)),
      hoursAgo: (h) => l10n.communityHoursAgo(l10n.digits(h)),
      yesterdayAt: l10n.communityYesterdayAt,
      dateAt: l10n.communityDateAt,
      formatTime: (d) => l10n.digits(
        ml.formatTimeOfDay(
          TimeOfDay.fromDateTime(d),
          alwaysUse24HourFormat: use24h,
        ),
      ),
      formatMonthDay: (d) => l10n.digits(ml.formatShortMonthDay(d)),
      formatMonthDayYear: (d) => l10n.digits(ml.formatShortDate(d)),
    );
  }

  String _errorMessage(BuildContext context, Object error) {
    final l10n = context.l10n;
    if (error is CommunityException) {
      if (error.statusCode == 429) return l10n.communityRateLimited;
      if (error.code == 'reserved_name') return l10n.communityReservedName;
      if (error.code == 'duplicate_content') {
        return l10n.communityDuplicateContent;
      }
      if (error.code == 'too_many_links') return l10n.communityTooManyLinks;
      if (error.code == 'banned') return l10n.communityBanned;
    }
    return l10n.communityError;
  }

  Future<void> _closeThread() async {
    _commentsReqGen++;
    if (!mounted) return;
    setState(() {
      _activePost = null;
      _loadingComments = false;
      _loadingMoreComments = false;
    });
  }

  Future<void> _saveName() async {
    final raw = _nameCtrl.text.trim();
    if (raw.isEmpty) {
      _showToast(context.l10n.communityNamePromptTitle);
      return;
    }
    final wasEmpty = _service.displayName.isEmpty;
    await _service.saveDisplayName(raw);
    if (!mounted) return;
    unawaited(HapticFeedback.selectionClick());
    setState(() => _editingName = false);
    if (wasEmpty || _posts.isEmpty) {
      await _loadPosts(reset: true);
    }
  }

  List<CommunityPost> _appendUniquePosts(
    List<CommunityPost> existing,
    List<CommunityPost> incoming,
  ) {
    final seen = <String>{for (final p in existing) p.id};
    return [
      ...existing,
      for (final p in incoming)
        if (seen.add(p.id)) p,
    ];
  }

  List<CommunityComment> _appendUniqueComments(
    List<CommunityComment> existing,
    List<CommunityComment> incoming,
  ) {
    final seen = <String>{for (final c in existing) c.id};
    return [
      ...existing,
      for (final c in incoming)
        if (seen.add(c.id)) c,
    ];
  }

  Future<void> _loadPosts({
    bool reset = false,
    bool forceRefresh = false,
  }) async {
    if (!reset && (_loadingPosts || _loadingMore || _nextCursor == null)) {
      return;
    }
    if (forceRefresh) {
      final last = _lastFeedRefresh;
      if (last != null &&
          DateTime.now().difference(last) < CommunityService.refreshCooldown) {
        _showToast(context.l10n.communityRateLimited);
        return;
      }
      _lastFeedRefresh = DateTime.now();
    }
    final int gen = reset ? ++_postsReqGen : _postsReqGen;
    final CommunityFeedTab tab = _tab;
    final String? cursor = reset ? null : _nextCursor;

    setState(() {
      if (reset) {
        _loadingPosts = true;
        _loadingMore = false;
        _postsError = null;
      } else {
        _loadingMore = true;
      }
    });
    try {
      final page = await _service.fetchPosts(
        tab: tab,
        cursor: cursor,
        forceRefresh: forceRefresh,
      );
      if (!mounted || gen != _postsReqGen) return;
      final hidden = _service.hiddenPostIds;
      final visible = page.posts.where((p) => !hidden.contains(p.id)).toList();
      setState(() {
        _posts = reset ? visible : _appendUniquePosts(_posts, visible);
        _nextCursor = page.nextCursor;
        _postsError = null;
      });
    } catch (e) {
      if (!mounted || gen != _postsReqGen) return;
      if (reset) {
        setState(() => _postsError = _errorMessage(context, e));
      } else {
        _showToast(_errorMessage(context, e));
      }
    } finally {
      if (mounted && gen == _postsReqGen) {
        setState(() {
          _loadingPosts = false;
          _loadingMore = false;
        });
      }
    }
  }

  Future<void> _submitPost() async {
    final text = _composerCtrl.text.trim();
    if (text.isEmpty || _posting) return;
    setState(() => _posting = true);
    try {
      final created = await _service.createPost(text);
      if (!mounted) return;
      _composerCtrl.clear();
      unawaited(HapticFeedback.lightImpact());
      setState(() {
        final filtered = _posts.where((p) => p.id != created.id).toList();
        _posts = [created, ...filtered];
        _postsError = null;
      });
    } catch (e) {
      if (!mounted) return;
      _showToast(_errorMessage(context, e));
    } finally {
      if (mounted) setState(() => _posting = false);
    }
  }

  CommunityPost? _findPost(String postId) {
    if (_activePost?.id == postId) return _activePost;
    for (final p in _posts) {
      if (p.id == postId) return p;
    }
    return null;
  }

  void _updatePostById(
    String postId,
    CommunityPost Function(CommunityPost current) transform,
  ) {
    setState(() {
      _posts = [
        for (final p in _posts) p.id == postId ? transform(p) : p,
      ];
      final active = _activePost;
      if (active != null && active.id == postId) {
        _activePost = transform(active);
      }
    });
  }

  Future<void> _openThread(CommunityPost post) async {
    _commentsReqGen++;
    setState(() {
      _activePost = _findPost(post.id) ?? post;
      _comments = [];
      _commentsCursor = null;
      _commentsError = null;
      _loadingComments = true;
      _loadingMoreComments = false;
    });
    _replyCtrl.clear();
    await _loadComments(post.id, reset: true);
  }

  Future<void> _loadComments(
    String postId, {
    bool reset = false,
    bool forceRefresh = false,
  }) async {
    if (!reset &&
        (_loadingComments || _loadingMoreComments || _commentsCursor == null)) {
      return;
    }
    if (forceRefresh) {
      final last = _lastCommentsRefresh;
      if (last != null &&
          DateTime.now().difference(last) < CommunityService.refreshCooldown) {
        _showToast(context.l10n.communityRateLimited);
        return;
      }
      _lastCommentsRefresh = DateTime.now();
    }
    final int gen = reset ? ++_commentsReqGen : _commentsReqGen;
    final String? cursor = reset ? null : _commentsCursor;

    setState(() {
      if (reset) {
        _loadingComments = true;
        _loadingMoreComments = false;
        _commentsError = null;
      } else {
        _loadingMoreComments = true;
      }
    });
    try {
      final page = await _service.fetchComments(
        postId,
        cursor: cursor,
        forceRefresh: forceRefresh,
      );
      if (!mounted || gen != _commentsReqGen || _activePost?.id != postId) {
        return;
      }
      final hidden = _service.hiddenCommentIds;
      final visible =
          page.comments.where((c) => !hidden.contains(c.id)).toList();
      setState(() {
        _comments = reset ? visible : _appendUniqueComments(_comments, visible);
        _commentsCursor = page.nextCursor;
        _commentsError = null;
      });
    } catch (e) {
      if (!mounted || gen != _commentsReqGen || _activePost?.id != postId) {
        return;
      }
      if (reset) {
        setState(() => _commentsError = _errorMessage(context, e));
      } else {
        _showToast(_errorMessage(context, e));
      }
    } finally {
      if (mounted && gen == _commentsReqGen && _activePost?.id == postId) {
        setState(() {
          _loadingComments = false;
          _loadingMoreComments = false;
        });
      }
    }
  }

  Future<void> _submitReply() async {
    final post = _activePost;
    final text = _replyCtrl.text.trim();
    if (post == null || text.isEmpty || _replying) return;
    final postId = post.id;
    setState(() => _replying = true);
    try {
      final created = await _service.createComment(postId, text);
      if (!mounted) return;
      _replyCtrl.clear();
      unawaited(HapticFeedback.lightImpact());
      if (_activePost?.id == postId) {
        setState(() {
          _comments = _appendUniqueComments(_comments, [created.comment]);
        });
      }
      _updatePostById(
        postId,
        (p) => p.copyWith(commentCount: created.commentCount),
      );
    } catch (e) {
      if (!mounted) return;
      _showToast(_errorMessage(context, e));
    } finally {
      if (mounted) setState(() => _replying = false);
    }
  }

  Future<void> _hidePost(CommunityPost post) async {
    await _service.hidePost(post.id);
    if (!mounted) return;
    final bool closingActive = _activePost?.id == post.id;
    if (closingActive) _commentsReqGen++;
    setState(() {
      _posts = _posts.where((p) => p.id != post.id).toList();
      if (closingActive) {
        _activePost = null;
        _loadingComments = false;
        _loadingMoreComments = false;
      }
    });
    _showToast(context.l10n.communityHidden);
  }

  Future<void> _hideComment(CommunityComment comment) async {
    await _service.hideComment(comment.id);
    if (!mounted) return;
    setState(() {
      _comments = _comments.where((c) => c.id != comment.id).toList();
    });
    _showToast(context.l10n.communityHidden);
  }

  Future<bool> _confirmDelete() async {
    final l10n = context.l10n;
    final bool? confirmed = await showDialog<bool>(
      context: context,
      barrierColor: DialogTokens.barrierColor,
      builder: (ctx) {
        return AppDialog(
          title: l10n.communityDeleteTitle,
          secondaryAction: AppDialogActionItem(
            label: l10n.cancel,
            onPressed: () => Navigator.of(ctx).pop(false),
          ),
          primaryAction: AppDialogActionItem(
            label: l10n.communityDelete,
            onPressed: () => Navigator.of(ctx).pop(true),
            isDestructive: true,
          ),
        );
      },
    );
    return confirmed == true;
  }

  Future<void> _deletePost(CommunityPost post) async {
    if (!await _confirmDelete() || !mounted) return;
    try {
      await _service.deletePost(post.id);
      if (!mounted) return;
      final bool closingActive = _activePost?.id == post.id;
      if (closingActive) _commentsReqGen++;
      setState(() {
        _posts = _posts.where((p) => p.id != post.id).toList();
        if (closingActive) {
          _activePost = null;
          _loadingComments = false;
          _loadingMoreComments = false;
        }
      });
      _showToast(context.l10n.communityDeleted);
    } catch (e) {
      if (!mounted) return;
      _showToast(_errorMessage(context, e));
    }
  }

  Future<void> _deleteComment(CommunityComment comment) async {
    if (!await _confirmDelete() || !mounted) return;
    try {
      final res = await _service.deleteComment(comment.id);
      if (!mounted) return;
      setState(() {
        _comments = _comments.where((c) => c.id != comment.id).toList();
      });
      final postId = res.postId ?? comment.postId;
      _updatePostById(
        postId,
        (p) => p.copyWith(
          commentCount: res.commentCount ??
              (p.commentCount > 0 ? p.commentCount - 1 : 0),
        ),
      );
      _showToast(context.l10n.communityDeleted);
    } catch (e) {
      if (!mounted) return;
      _showToast(_errorMessage(context, e));
    }
  }

  Future<void> _reportTarget(String targetType, String targetId) async {
    final l10n = context.l10n;
    final String? reason = await showDialog<String>(
      context: context,
      barrierColor: DialogTokens.barrierColor,
      builder: (_) => _ReportDialog(l10n: l10n),
    );
    if (reason == null || !mounted) return;
    try {
      await _service.report(
        targetType: targetType,
        targetId: targetId,
        reason: reason,
      );
      if (!mounted) return;
      _showToast(l10n.communityReported);
    } catch (e) {
      if (!mounted) return;
      _showToast(_errorMessage(context, e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool canLeaveNameEdit = _editingName && _service.displayName.isNotEmpty;
    return PopScope(
      canPop: _activePost == null && !canLeaveNameEdit,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_activePost != null) {
          unawaited(_closeThread());
        } else if (canLeaveNameEdit) {
          setState(() => _editingName = false);
        }
      },
      child: AppBottomSheet(
        maxHeightFactor: 0.85,
        isFixed: true,
        builder: (context, c, isDark) {
          final Widget body;
          if (_initializing) {
            body = Center(
              child: CircularProgressIndicator(color: c.primary, strokeWidth: 2.5),
            );
          } else if (_editingName) {
            body = _buildNamePrompt(context, c, isDark);
          } else if (_activePost != null) {
            body = _buildThread(context, c, isDark, _activePost!);
          } else {
            body = _buildFeed(context, c, isDark);
          }

          return Stack(
            children: [
              body,
              ToastPillOverlay(toast: _toast, c: c, topOffset: 4),
            ],
          );
        },
      ),
    );
  }

  Widget _buildNamePrompt(BuildContext context, ThemeColors c, bool isDark) {
    final l10n = context.l10n;
    final bool canCancel = _service.displayName.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSheetHeader(
          leading: canCancel
              ? AppSheetIconButton(
                  icon: Icons.arrow_back_rounded,
                  tooltip: l10n.communityBack,
                  onPressed: () => setState(() => _editingName = false),
                )
              : null,
          title: l10n.communityTitle,
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  l10n.communityNamePromptTitle,
                  style: UiType.title(c.text, size: 19),
                ),
                const SizedBox(height: 14),
                _StyledTextField(
                  controller: _nameCtrl,
                  hint: l10n.communityNameHint,
                  maxLength: CommunityService.maxNameLength,
                  maxLines: 1,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => unawaited(_saveName()),
                  c: c,
                  isDark: isDark,
                ),
                const SizedBox(height: 16),
                AppButton(
                  label: canCancel ? l10n.save : l10n.communityNameContinue,
                  onPressed: () => unawaited(_saveName()),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFeed(BuildContext context, ThemeColors c, bool isDark) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSheetHeader(
          title: l10n.communityTitle,
          action: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppSheetIconButton(
                icon: Icons.edit_outlined,
                tooltip: l10n.communityEditName,
                onPressed: () {
                  _nameCtrl.text = _service.displayName;
                  setState(() => _editingName = true);
                },
              ),
              const SizedBox(width: 6),
              AppSheetIconButton(
                icon: Icons.refresh_rounded,
                tooltip: l10n.communityRefresh,
                onPressed: () => unawaited(
                  _loadPosts(reset: true, forceRefresh: true),
                ),
              ),
              const SizedBox(width: 6),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: AppSegmentedPillSelector(
            labels: [l10n.communitySortNew, l10n.communityMyPosts],
            selected: _tab == CommunityFeedTab.recent ? 0 : 1,
            c: c,
            height: 40,
            onSelected: (i) {
              final next =
                  i == 0 ? CommunityFeedTab.recent : CommunityFeedTab.mine;
              if (next == _tab) return;
              setState(() => _tab = next);
              unawaited(_loadPosts(reset: true));
            },
          ),
        ),
        Expanded(child: _buildFeedList(context, c, isDark)),
        const UiDivider(),
        _ComposerBar(
          controller: _composerCtrl,
          hint: l10n.communityPostHint,
          maxLength: CommunityService.maxPostLength,
          busy: _posting,
          c: c,
          isDark: isDark,
          onSend: () => unawaited(_submitPost()),
        ),
      ],
    );
  }

  Widget _buildFeedList(BuildContext context, ThemeColors c, bool isDark) {
    final l10n = context.l10n;
    if (_loadingPosts) {
      return Center(
        child: CircularProgressIndicator(color: c.primary, strokeWidth: 2.5),
      );
    }
    if (_postsError != null && _posts.isEmpty) {
      return _ErrorState(
        message: _postsError!,
        retryLabel: l10n.meetingRetry,
        c: c,
        onRetry: () => unawaited(_loadPosts(reset: true)),
      );
    }
    if (_posts.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.forum_outlined, size: 38, color: c.muted),
              const SizedBox(height: 12),
              Text(
                _tab == CommunityFeedTab.mine
                    ? l10n.communityMyPostsEmpty
                    : l10n.communityEmpty,
                textAlign: TextAlign.center,
                style: UiType.body(c.textSecondary, size: 14),
              ),
            ],
          ),
        ),
      );
    }

    final bool hasMore = _nextCursor != null;
    final DateTime now = DateTime.now();
    final MaterialLocalizations ml = MaterialLocalizations.of(context);
    final bool use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    return ListView.separated(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      addAutomaticKeepAlives: false,
      itemCount: _posts.length + (hasMore ? 1 : 0),
      separatorBuilder: (_, _) => const UiDivider(),
      itemBuilder: (context, index) {
        if (index == _posts.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Center(
              child: TextButton(
                onPressed: _loadingMore ? null : () => unawaited(_loadPosts()),
                child: _loadingMore
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          color: c.primary,
                          strokeWidth: 2,
                        ),
                      )
                    : Text(
                        l10n.communityLoadMore,
                        style: UiType.button(c.primary, size: 13.5),
                      ),
              ),
            ),
          );
        }
        final post = _posts[index];
        return _PostTile(
          post: post,
          timeLabel: _formatTime(
            l10n,
            post.createdAt,
            now: now,
            ml: ml,
            use24h: use24h,
          ),
          c: c,
          isDark: isDark,
          onOpenThread: () => unawaited(_openThread(post)),
          onReport: () => unawaited(_reportTarget('post', post.id)),
          onHide: () => unawaited(_hidePost(post)),
          onDelete: post.isMine ? () => unawaited(_deletePost(post)) : null,
        );
      },
    );
  }

  Widget _buildThread(
    BuildContext context,
    ThemeColors c,
    bool isDark,
    CommunityPost post,
  ) {
    final l10n = context.l10n;
    final DateTime now = DateTime.now();
    final MaterialLocalizations ml = MaterialLocalizations.of(context);
    final bool use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    final bool showCommentsList =
        !_loadingComments && _commentsError == null && _comments.isNotEmpty;
    final int commentCount = showCommentsList ? _comments.length : 0;
    final bool hasMore = showCommentsList && _commentsCursor != null;
    final int itemCount =
        showCommentsList ? 1 + commentCount + (hasMore ? 1 : 0) : 2;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSheetHeader(
          leading: AppSheetIconButton(
            icon: Icons.arrow_back_rounded,
            tooltip: l10n.communityBack,
            onPressed: () => unawaited(_closeThread()),
          ),
          title: l10n.communityReplies,
          action: Padding(
            padding: const EdgeInsetsDirectional.only(end: 6),
            child: AppSheetIconButton(
              icon: Icons.refresh_rounded,
              tooltip: l10n.communityRefresh,
              onPressed: () => unawaited(
                _loadComments(post.id, reset: true, forceRefresh: true),
              ),
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            addAutomaticKeepAlives: false,
            itemCount: itemCount,
            itemBuilder: (context, index) {
              if (index == 0) {
                return Padding(
                  padding: const EdgeInsets.only(bottom: 14),
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: UiFill.card(c, isDark),
                      borderRadius: BorderRadius.circular(UiRadius.card),
                      border: Border.all(color: UiFill.line(c, isDark)),
                    ),
                    child: _PostTile(
                      post: post,
                      timeLabel: _formatTime(
                        l10n,
                        post.createdAt,
                        now: now,
                        ml: ml,
                        use24h: use24h,
                      ),
                      c: c,
                      isDark: isDark,
                      compact: true,
                      onOpenThread: null,
                      onReport: () => unawaited(_reportTarget('post', post.id)),
                      onHide: () => unawaited(_hidePost(post)),
                      onDelete: post.isMine
                          ? () => unawaited(_deletePost(post))
                          : null,
                    ),
                  ),
                );
              }
              if (!showCommentsList) {
                if (_loadingComments) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Center(
                      child: CircularProgressIndicator(
                        color: c.primary,
                        strokeWidth: 2.5,
                      ),
                    ),
                  );
                }
                if (_commentsError != null) {
                  return _ErrorState(
                    message: _commentsError!,
                    retryLabel: l10n.meetingRetry,
                    c: c,
                    onRetry: () =>
                        unawaited(_loadComments(post.id, reset: true)),
                  );
                }
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Text(
                    l10n.communityNoReplies,
                    textAlign: TextAlign.center,
                    style: UiType.caption(c.textSecondary, size: 13),
                  ),
                );
              }
              final int replyIndex = index - 1;
              if (replyIndex == commentCount) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Center(
                    child: TextButton(
                      onPressed: _loadingMoreComments
                          ? null
                          : () => unawaited(_loadComments(post.id)),
                      child: _loadingMoreComments
                          ? SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                color: c.primary,
                                strokeWidth: 2,
                              ),
                            )
                          : Text(
                              l10n.communityLoadMore,
                              style: UiType.button(c.primary, size: 13.5),
                            ),
                    ),
                  ),
                );
              }
              final reply = _comments[replyIndex];
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (replyIndex > 0) const UiDivider(),
                  _ReplyTile(
                    comment: reply,
                    timeLabel: _formatTime(
                      l10n,
                      reply.createdAt,
                      now: now,
                      ml: ml,
                      use24h: use24h,
                    ),
                    c: c,
                    isDark: isDark,
                    onReport: () =>
                        unawaited(_reportTarget('comment', reply.id)),
                    onHide: () => unawaited(_hideComment(reply)),
                    onDelete: reply.isMine
                        ? () => unawaited(_deleteComment(reply))
                        : null,
                  ),
                ],
              );
            },
          ),
        ),
        const UiDivider(),
        _ComposerBar(
          controller: _replyCtrl,
          hint: l10n.communityReplyHint,
          maxLength: CommunityService.maxCommentLength,
          busy: _replying,
          c: c,
          isDark: isDark,
          onSend: () => unawaited(_submitReply()),
        ),
      ],
    );
  }
}

class _PostTile extends StatelessWidget {
  final CommunityPost post;
  final String timeLabel;
  final ThemeColors c;
  final bool isDark;
  final bool compact;
  final VoidCallback? onOpenThread;
  final VoidCallback onReport;
  final VoidCallback onHide;
  final VoidCallback? onDelete;

  const _PostTile({
    required this.post,
    required this.timeLabel,
    required this.c,
    required this.isDark,
    this.compact = false,
    required this.onOpenThread,
    required this.onReport,
    required this.onHide,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;

    return Padding(
      padding: EdgeInsets.symmetric(vertical: compact ? 0 : 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _AuthorHeader(
            authorName: post.authorName,
            authorTag: post.authorTag,
            timeLabel: timeLabel,
            c: c,
            isDark: isDark,
            onReport: onReport,
            onHide: onHide,
            onDelete: onDelete,
          ),
          const SizedBox(height: 6),
          Text(
            post.body,
            style: UiType.body(c.text, size: 14.5, height: 1.5),
          ),
          if (onOpenThread != null) ...[
            const SizedBox(height: 10),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: AppScaleButton(
                onTap: onOpenThread!,
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: UiFill.quiet(c, isDark),
                    borderRadius: BorderRadius.circular(UiRadius.pill),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.chat_bubble_outline_rounded,
                        size: 15,
                        color: c.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        l10n.digits(post.commentCount),
                        style: UiType.display(
                          c.textSecondary,
                          size: 13,
                          weight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Reply tile.
class _ReplyTile extends StatelessWidget {
  final CommunityComment comment;
  final String timeLabel;
  final ThemeColors c;
  final bool isDark;
  final VoidCallback onReport;
  final VoidCallback onHide;
  final VoidCallback? onDelete;

  const _ReplyTile({
    required this.comment,
    required this.timeLabel,
    required this.c,
    required this.isDark,
    required this.onReport,
    required this.onHide,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _AuthorHeader(
            authorName: comment.authorName,
            authorTag: comment.authorTag,
            timeLabel: timeLabel,
            c: c,
            isDark: isDark,
            onReport: onReport,
            onHide: onHide,
            onDelete: onDelete,
          ),
          const SizedBox(height: 4),
          Text(
            comment.body,
            style: UiType.body(c.text, size: 14, height: 1.5),
          ),
        ],
      ),
    );
  }
}

class _AuthorHeader extends StatelessWidget {
  final String authorName;
  final String authorTag;
  final String timeLabel;
  final ThemeColors c;
  final bool isDark;
  final VoidCallback onReport;
  final VoidCallback onHide;
  final VoidCallback? onDelete;

  const _AuthorHeader({
    required this.authorName,
    required this.authorTag,
    required this.timeLabel,
    required this.c,
    required this.isDark,
    required this.onReport,
    required this.onHide,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      authorName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: UiType.rowTitle(c.text),
                    ),
                  ),
                  if (authorTag.isNotEmpty) ...[
                    const SizedBox(width: 4),
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        '#$authorTag',
                        style: UiType.caption(c.muted, size: 11.5),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 1),
              Text(
                timeLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: UiType.caption(c.muted, size: 11.5),
              ),
            ],
          ),
        ),
        _OverflowMenu(
          c: c,
          isDark: isDark,
          onReport: onReport,
          onHide: onHide,
          onDelete: onDelete,
        ),
      ],
    );
  }
}

class _OverflowMenu extends StatelessWidget {
  final ThemeColors c;
  final bool isDark;
  final VoidCallback onReport;
  final VoidCallback onHide;
  final VoidCallback? onDelete;

  const _OverflowMenu({
    required this.c,
    required this.isDark,
    required this.onReport,
    required this.onHide,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return PopupMenuButton<String>(
      icon: Icon(Icons.more_horiz_rounded, size: 18, color: c.muted),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      elevation: 0,
      color: isDark ? c.surfaceHigh : c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(UiRadius.md),
        side: BorderSide(color: UiFill.line(c, isDark)),
      ),
      onSelected: (value) {
        if (value == 'delete') onDelete?.call();
        if (value == 'report') onReport();
        if (value == 'hide') onHide();
      },
      itemBuilder: (_) => [
        if (onDelete != null)
          PopupMenuItem(
            value: 'delete',
            child: Text(
              l10n.communityDelete,
              style: UiType.body(c.red, size: 14),
            ),
          ),
        PopupMenuItem(
          value: 'report',
          child: Text(l10n.communityReport, style: UiType.body(c.text, size: 14)),
        ),
        PopupMenuItem(
          value: 'hide',
          child: Text(l10n.hide, style: UiType.body(c.text, size: 14)),
        ),
      ],
    );
  }
}

class _ComposerBar extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final int maxLength;
  final bool busy;
  final ThemeColors c;
  final bool isDark;
  final VoidCallback onSend;

  const _ComposerBar({
    required this.controller,
    required this.hint,
    required this.maxLength,
    required this.busy,
    required this.c,
    required this.isDark,
    required this.onSend,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: _StyledTextField(
              controller: controller,
              hint: hint,
              maxLength: maxLength,
              maxLines: 3,
              minLines: 1,
              c: c,
              isDark: isDark,
            ),
          ),
          const SizedBox(width: 8),
          IgnorePointer(
            ignoring: busy,
            child: Tooltip(
              message: context.l10n.communitySend,
              child: AppScaleButton(
                onTap: onSend,
                child: Container(
                  width: 48,
                  height: 48,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    gradient: UiFill.accent(c.primary),
                    borderRadius: BorderRadius.circular(UiRadius.button),
                  ),
                  child: busy
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            color: c.onPrimary,
                            strokeWidth: 2,
                          ),
                        )
                      : Icon(
                          Icons.send_rounded,
                          color: c.onPrimary,
                          size: 20,
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StyledTextField extends StatelessWidget {
  final TextEditingController controller;
  final String hint;
  final int maxLength;
  final int maxLines;
  final int minLines;
  final bool autofocus;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;
  final ThemeColors c;
  final bool isDark;

  const _StyledTextField({
    required this.controller,
    required this.hint,
    required this.maxLength,
    required this.maxLines,
    this.minLines = 1,
    this.autofocus = false,
    this.textInputAction,
    this.onSubmitted,
    required this.c,
    required this.isDark,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: UiFill.card(c, isDark),
        borderRadius: BorderRadius.circular(UiRadius.button),
        border: Border.all(color: UiFill.line(c, isDark)),
      ),
      child: TextField(
        controller: controller,
        maxLength: maxLength,
        maxLines: maxLines,
        minLines: minLines,
        autofocus: autofocus,
        textInputAction: textInputAction,
        onSubmitted: onSubmitted,
        style: UiType.body(c.text, size: 14, weight: FontWeight.w500),
        cursorColor: c.primary,
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: UiType.body(c.textSecondary, size: 14),
          counterText: '',
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          filled: false,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 12),
        ),
      ),
    );
  }
}

class _ReportDialog extends StatefulWidget {
  final AppLocalizations l10n;

  const _ReportDialog({required this.l10n});

  @override
  State<_ReportDialog> createState() => _ReportDialogState();
}

class _ReportDialogState extends State<_ReportDialog> {
  final TextEditingController _ctrl = TextEditingController();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = widget.l10n;
    final app = AppState.instance;
    return AppDialog(
      title: l10n.communityReportTitle,
      content: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: ListenableBuilder(
          listenable: app.themeAndLanguageListenable,
          builder: (_, _) => _StyledTextField(
            controller: _ctrl,
            hint: l10n.communityReportHint,
            maxLength: CommunityService.maxReasonLength,
            maxLines: 3,
            c: app.colors,
            isDark: app.isDarkMode,
          ),
        ),
      ),
      secondaryAction: AppDialogActionItem(
        label: l10n.cancel,
        onPressed: () => Navigator.of(context).pop(),
      ),
      primaryAction: AppDialogActionItem(
        label: l10n.communityReport,
        onPressed: () => Navigator.of(context).pop(_ctrl.text.trim()),
        isDestructive: true,
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  final String message;
  final String retryLabel;
  final ThemeColors c;
  final VoidCallback onRetry;

  const _ErrorState({
    required this.message,
    required this.retryLabel,
    required this.c,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_rounded, size: 36, color: c.muted),
            const SizedBox(height: 10),
            Text(
              message,
              textAlign: TextAlign.center,
              style: UiType.body(c.textSecondary, size: 14),
            ),
            const SizedBox(height: 10),
            TextButton(
              onPressed: onRetry,
              child: Text(
                retryLabel,
                style: UiType.button(c.primary, size: 14),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
