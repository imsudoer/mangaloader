import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:go_router/go_router.dart';
import 'package:mangaloader/l10n/strings/profile_strings.dart';
import 'package:mangaloader/providers/settings_provider.dart';
import 'package:mangaloader/providers/library_provider.dart';
import 'package:mangaloader/providers/streak_provider.dart';
import 'package:mangaloader/services/backup_service.dart';
import 'package:mangaloader/services/mangalib_sync_service.dart';
import 'package:mangaloader/src/rust/api/mangalib_client.dart' as rust_api;
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/widgets/manga_recap_modal.dart';
import 'package:mangaloader/widgets/user_search_modal.dart';
import 'package:mangaloader/widgets/home_sections_sheet.dart';
import 'package:mangaloader/widgets/shell_back_scope.dart';
import 'package:mangaloader/utils/plural.dart';
import 'package:mangaloader/utils/tab_reselect.dart';
import 'package:mangaloader/desktop/desktop_layout.dart';
import 'package:mangaloader/desktop/desktop_platform.dart';
import 'package:mangaloader/desktop/desktop_providers.dart';
import 'package:mangaloader/desktop/desktop_widgets.dart';
import 'package:mangaloader/theme/app_tokens.dart';

class ProfilePage extends ConsumerStatefulWidget {
  const ProfilePage({super.key, this.reselect});

  final TabReselectSignal? reselect;

  @override
  ConsumerState<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends ConsumerState<ProfilePage> with ShellBackHandler {
  final ScrollController _scrollController = ScrollController();
  UserDetailedProfile? _detailedProfile;
  bool _isSyncing = false;
  int _unreadNotifications = 0;

  @override
  void initState() {
    super.initState();
    widget.reselect?.addListener(_onReselect);
    _loadProfileDetails();
    _checkNotifications();
  }

  @override
  void didUpdateWidget(covariant ProfilePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.reselect, oldWidget.reselect)) {
      oldWidget.reselect?.removeListener(_onReselect);
      widget.reselect?.addListener(_onReselect);
    }
  }

  @override
  void dispose() {
    widget.reselect?.removeListener(_onReselect);
    _scrollController.dispose();
    super.dispose();
  }

  void _onReselect() {
    unawaited(reselectOrRefresh(_scrollController, _refreshProfile));
  }

  @override
  String get shellBackRoute => '/profile';

  @override
  bool handleShellBack() => scrollToTopIfNeeded(_scrollController);

  Future<void> _refreshProfile() async {
    await _loadProfileDetails();
    await _checkNotifications();
  }

  Future<void> _loadProfileDetails() async {
    final basicProfile = ref.read(currentUserProfileProvider);
    if (basicProfile == null) return;

    try {
      final detailed = await rust_api.getUserDetailedProfile(userId: basicProfile.id);
      if (mounted) {
        setState(() {
          _detailedProfile = detailed;
        });
      }
    } catch (_) {}
  }

  Future<void> _checkNotifications() async {
    try {
      final notif = await rust_api.getNotificationCount();
      if (mounted) {
        setState(() {
          _unreadNotifications = notif.count.toInt();
        });
      }
    } catch (_) {}
  }

  Future<void> _syncMangaLibBookmarks(bool isRu) async {
    if (_isSyncing) return;
    final profile = ref.read(currentUserProfileProvider);
    if (profile == null) return;

    final s = ProfileStrings(isRu);
    setState(() => _isSyncing = true);
    try {
      final result = await runMangaLibBookmarkSync(
        context: context,
        userId: profile.id.toInt(),
        isRu: isRu,
      );
      if (!mounted) return;
      if (result.cancelled) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(s.syncCancelled)),
        );
        return;
      }
      if (result.error != null) {
        debugPrint('MangaLib profile sync failed: ${result.error}');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(s.syncFailed),
            action: SnackBarAction(
              label: s.retry,
              onPressed: () {
                if (mounted) _syncMangaLibBookmarks(isRu);
              },
            ),
          ),
        );
        return;
      }

      await ref.read(libraryProvider.notifier).loadAll();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(s.syncedTitles('${result.imported}')),
            backgroundColor: Colors.green.shade800,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  void _showEditProfileDialog(BuildContext context, bool isRu) {
    final s = ProfileStrings(isRu);
    final profile = _detailedProfile;
    final basicProfile = ref.read(currentUserProfileProvider);
    if (basicProfile == null) return;

    final usernameCtrl = TextEditingController(text: profile?.username ?? basicProfile.username);
    final aboutCtrl = TextEditingController(text: profile?.about ?? '');
    int selectedGender = profile?.gender.toInt() ?? 0;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: context.tokens.surfaceRaised,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(s.editProfile),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: usernameCtrl,
                  decoration: InputDecoration(
                    labelText: s.usernameLabel,
                    prefixIcon: const Icon(Icons.person_outline_rounded),
                    filled: true,
                    fillColor: context.tokens.surfaceRaised,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
                const SizedBox(height: 12),
                Text(s.gender, style: TextStyle(fontSize: 12, color: context.tokens.textPrimary)),
                const SizedBox(height: 6),
                SegmentedButton<int>(
                  style: SegmentedButton.styleFrom(
                    selectedBackgroundColor: context.tokens.accent,
                    selectedForegroundColor: context.tokens.onAccent,
                  ),
                  segments: [
                    ButtonSegment(value: 0, label: Text(s.genderNone)),
                    ButtonSegment(value: 1, label: Text(s.genderMale)),
                    ButtonSegment(value: 2, label: Text(s.genderFemale)),
                  ],
                  selected: {selectedGender},
                  onSelectionChanged: (val) => setDialogState(() => selectedGender = val.first),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: aboutCtrl,
                  maxLines: 3,
                  decoration: InputDecoration(
                    labelText: s.bioLabel,
                    alignLabelWithHint: true,
                    filled: true,
                    fillColor: context.tokens.surfaceRaised,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(s.cancel),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: context.tokens.accent),
              onPressed: () async {
                final nav = Navigator.of(ctx);
                final messenger = ScaffoldMessenger.of(context);
                nav.pop();
                try {
                  await rust_api.updateUserProfile(
                    userId: basicProfile.id,
                    username: usernameCtrl.text.trim(),
                    gender: selectedGender,
                    about: aboutCtrl.text.trim(),
                    avatar: null,
                    cover: null,
                  );
                  _loadProfileDetails();
                  if (mounted) {
                    messenger.showSnackBar(
                      SnackBar(content: Text(s.profileUpdated)),
                    );
                  }
                } catch (e) {
                  if (mounted) {
                    messenger.showSnackBar(
                      SnackBar(content: Text(s.profileUpdateFailed('$e'))),
                    );
                  }
                }
              },
              child: Text(s.save),
            ),
          ],
        ),
      ),
    );
  }

  void _showPrivacyDialog(BuildContext context, bool isRu) async {
    final s = ProfileStrings(isRu);
    final basicProfile = ref.read(currentUserProfileProvider);
    if (basicProfile == null) return;

    UserPrivacySettings privacy;
    try {
      privacy = await rust_api.getUserPrivacy(userId: basicProfile.id);
    } catch (_) {
      privacy = UserPrivacySettings(
        profileVisibility: 0,
        statisticsVisibility: 3,
        statisticsSiteIds: Int64List.fromList([1]),
        previousUsernamesVisibility: 0,
      );
    }

    if (!context.mounted) return;

    int profileVis = privacy.profileVisibility.toInt();
    int statsVis = privacy.statisticsVisibility.toInt();

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: context.tokens.surfaceRaised,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(s.privacySettings),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(s.profileVisibility, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              DropdownButtonFormField<int>(
                initialValue: profileVis,
                dropdownColor: context.tokens.surfaceRaised,
                decoration: InputDecoration(
                  filled: true,
                  fillColor: context.tokens.surfaceRaised,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
                items: [
                  DropdownMenuItem(value: 0, child: Text(s.visibilityEveryone)),
                  DropdownMenuItem(value: 1, child: Text(s.visibilityFriends)),
                  DropdownMenuItem(value: 2, child: Text(s.visibilityHidden)),
                ],
                onChanged: (val) {
                  if (val != null) setDialogState(() => profileVis = val);
                },
              ),
              const SizedBox(height: 16),
              Text(s.statisticsVisibility, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              DropdownButtonFormField<int>(
                initialValue: statsVis,
                dropdownColor: context.tokens.surfaceRaised,
                decoration: InputDecoration(
                  filled: true,
                  fillColor: context.tokens.surfaceRaised,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
                items: [
                  DropdownMenuItem(value: 0, child: Text(s.statsHidden)),
                  DropdownMenuItem(value: 1, child: Text(s.visibilityFriends)),
                  DropdownMenuItem(value: 3, child: Text(s.statsPublic)),
                ],
                onChanged: (val) {
                  if (val != null) setDialogState(() => statsVis = val);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(s.cancel),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: context.tokens.accent),
              onPressed: () async {
                final nav = Navigator.of(ctx);
                final messenger = ScaffoldMessenger.of(context);
                nav.pop();
                try {
                  await rust_api.updateUserPrivacy(
                    userId: basicProfile.id,
                    profileVisibility: profileVis,
                    statisticsVisibility: statsVis,
                    previousUsernamesVisibility: 0,
                  );
                  if (mounted) {
                    messenger.showSnackBar(
                      SnackBar(content: Text(s.privacyUpdated)),
                    );
                  }
                } catch (e) {
                  if (mounted) {
                    messenger.showSnackBar(
                      SnackBar(content: Text(s.privacyUpdateFailed('$e'))),
                    );
                  }
                }
              },
              child: Text(s.save),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _importMalFromUrl(bool isRu) async {
    final imported = await showMalUrlImportDialog(context, isRu: isRu);
    if (imported && mounted) {
      await ref.read(libraryProvider.notifier).loadAll();
    }
  }

  @override
  Widget build(BuildContext context) {
    final selectedLocale = ref.watch(localeProvider);
    final isRu = (selectedLocale?.languageCode ?? Localizations.localeOf(context).languageCode) == 'ru';
    final s = ProfileStrings(isRu);
    final basicProfile = ref.watch(currentUserProfileProvider);
    final streakAsync = ref.watch(streakProvider);
    final streakCount = streakAsync.value?.currentStreak ?? 0;

    if (isDesktopPlatform) {
      ref.listen<int>(desktopRefreshProvider, (_, __) {
        _loadProfileDetails();
        _checkNotifications();
        ref.read(streakProvider.notifier).loadStreak();
      });
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(s.title),
        actions: [
          IconButton(
            icon: const Icon(Icons.person_search_rounded),
            tooltip: s.searchUsers,
            onPressed: () => UserSearchModal.show(context),
          ),
          Stack(
            children: [
              IconButton(
                icon: const Icon(Icons.notifications_outlined),
                tooltip: s.notifications,
                onPressed: () {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(s.notificationCount('$_unreadNotifications')),
                      duration: const Duration(seconds: 2),
                    ),
                  );
                },
              ),
              if (_unreadNotifications > 0)
                Positioned(
                  right: 8,
                  top: 8,
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: BoxDecoration(color: context.tokens.error, shape: BoxShape.circle),
                    constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                    child: Text(
                      '$_unreadNotifications',
                      style: TextStyle(color: context.tokens.onAccent, fontSize: 10, fontWeight: FontWeight.bold),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: s.settings,
            onPressed: () => context.push('/settings'),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refreshProfile,
        child: DesktopWidthLimit(
          maxWidth: DesktopLayout.formMaxWidth,
          child: ListView(
              controller: _scrollController,
              padding: EdgeInsets.all(isDesktopPlatform ? 24 : 16),
              children: [
            // 1. User Profile Header Card
            _buildUserHeaderCard(context, isRu, basicProfile, streakCount),
            const SizedBox(height: 18),

            // 2. Manga Recap Spotlight Card
            _buildRecapSpotlightCard(context, isRu),
            const SizedBox(height: 18),

            // 3. Quick Stats & Achievements Grid
            _buildQuickActionsGrid(context, isRu),
            const SizedBox(height: 18),

            // 4. Page bookmarks saved from the reader
            Card(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: context.tokens.border),
              ),
              child: ListTile(
                leading: Icon(Icons.bookmarks_rounded, color: context.tokens.accent),
                title: Text(s.bookmarks),
                subtitle: Text(
                  s.bookmarksSubtitle,
                  style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => context.push('/bookmarks'),
              ),
            ),
            const SizedBox(height: 18),

            // 4.1 Home tab blocks: order and visibility
            Card(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: context.tokens.border),
              ),
              child: ListTile(
                leading: Icon(Icons.view_agenda_outlined, color: context.tokens.accent),
                title: Text(s.homeSections),
                subtitle: Text(
                  s.homeSectionsSubtitle,
                  style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => showHomeSectionsEditor(context),
              ),
            ),
            const SizedBox(height: 18),

            // 5. Data import from a MyAnimeList export link
            _buildSectionTitle(s.dataAndExport),
            Card(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: context.tokens.border),
              ),
              child: ListTile(
                leading: const Icon(Icons.link_rounded, color: Color(0xFF2E7D32)),
                title: Text(s.importFromUrl),
                subtitle: Text(
                  s.importFromUrlSubtitle,
                  style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => _importMalFromUrl(isRu),
              ),
            ),
            const SizedBox(height: 18),

            // 6. Account Settings & MangaLib Actions
            if (basicProfile != null) ...[
              _buildSectionTitle(s.accountManagement),
              Card(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(color: context.tokens.border),
                ),
                child: Column(
                  children: [
                    ListTile(
                      leading: Icon(Icons.edit_outlined, color: context.tokens.accent),
                      title: Text(s.editProfile),
                      subtitle: Text(
                        s.editProfileSubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _showEditProfileDialog(context, isRu),
                    ),
                    const Divider(height: 1, indent: 56),
                    ListTile(
                      leading: Icon(Icons.privacy_tip_outlined, color: context.tokens.accent),
                      title: Text(s.privacyTitle),
                      subtitle: Text(
                        s.privacySubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () => _showPrivacyDialog(context, isRu),
                    ),
                    const Divider(height: 1, indent: 56),
                    ListTile(
                      leading: _isSyncing
                          ? SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: context.tokens.accent))
                          : Icon(Icons.sync_rounded, color: context.tokens.accent),
                      title: Text(s.syncBookmarks),
                      subtitle: Text(
                        s.syncBookmarksSubtitle,
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _isSyncing ? null : () => _syncMangaLibBookmarks(isRu),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
            ],
          ],
            ),
          ),
        ),
    );
  }

  Widget _buildUserHeaderCard(BuildContext context, bool isRu, UserProfile? basicProfile, int streakCount) {
    final s = ProfileStrings(isRu);
    if (basicProfile == null) {
      return Card(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: context.tokens.border),
        ),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 30,
                    backgroundColor: context.tokens.borderStrong,
                    child: Icon(Icons.person_outline_rounded, size: 36, color: context.tokens.accent),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          s.guestMode,
                          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          s.guestSubtitle,
                          style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: context.tokens.accent,
                  minimumSize: const Size.fromHeight(44),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                ),
                onPressed: () => context.push('/login'),
                icon: const Icon(Icons.login_rounded, size: 18),
                label: Text(s.signIn),
              ),
            ],
          ),
        ),
      );
    }

    final avatarUrl = _detailedProfile?.avatarUrl ?? basicProfile.avatarUrl;
    final username = _detailedProfile?.username ?? basicProfile.username;
    final bio = _detailedProfile?.about ?? '';
    final points = _detailedProfile?.points ?? 0;
    final roles = _detailedProfile?.roles ?? [];

    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: context.tokens.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  context.tokens.accent.withValues(alpha: 0.22),
                  context.tokens.surfaceBase,
                ],
              ),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 34,
                  backgroundColor: context.tokens.borderStrong,
                  backgroundImage: avatarUrl.isNotEmpty ? CachedNetworkImageProvider(avatarUrl) : null,
                  child: avatarUrl.isEmpty
                      ? Icon(Icons.person, size: 38, color: context.tokens.accent)
                      : null,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        username,
                        style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'ID: ${basicProfile.id}',
                        style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFF9800).withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: const Color(0xFFFF9800), width: 0.8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.local_fire_department_rounded, size: 14, color: Color(0xFFFF9800)),
                                const SizedBox(width: 4),
                                Text(
                                  Plural.days(streakCount, Localizations.localeOf(context).languageCode),
                                  style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Color(0xFFFF9800)),
                                ),
                              ],
                            ),
                          ),
                          if (points > 0)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: const Color(0xFF64B5F6).withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: const Color(0xFF64B5F6), width: 0.8),
                              ),
                              child: Text(
                                '$points pts',
                                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Color(0xFF64B5F6)),
                              ),
                            ),
                          ...roles.map((r) => Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: context.tokens.accent.withValues(alpha: 0.3),
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(r, style: TextStyle(fontSize: 10, color: context.tokens.textStrong)),
                          )),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (bio.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Text(
                bio,
                style: TextStyle(fontSize: 13, color: context.tokens.textPrimary, height: 1.3),
              ),
            ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                TextButton.icon(
                  onPressed: () => _showEditProfileDialog(context, isRu),
                  icon: const Icon(Icons.edit_rounded, size: 16),
                  label: Text(s.edit),
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: context.tokens.error),
                  onPressed: () {
                    ref.read(cookiesProvider.notifier).setCookies('');
                    ref.read(currentUserProfileProvider.notifier).setProfile(null);
                    setState(() => _detailedProfile = null);
                  },
                  icon: const Icon(Icons.logout_rounded, size: 16),
                  label: Text(s.logout),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecapSpotlightCard(BuildContext context, bool isRu) {
    final s = ProfileStrings(isRu);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            context.tokens.surfaceRaised,
            context.tokens.surfaceBase,
          ],
        ),
        border: Border.all(color: context.tokens.accent.withValues(alpha: 0.4), width: 1),
      ),
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: context.tokens.accent.withValues(alpha: 0.2),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.auto_awesome_rounded, color: context.tokens.accent, size: 28),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  s.recapTitle,
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: context.tokens.textStrong),
                ),
                const SizedBox(height: 4),
                Text(
                  s.recapSubtitle,
                  style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: context.tokens.accent,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: () => MangaRecapModal.show(context),
            child: Text(s.view, style: const TextStyle(fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickActionsGrid(BuildContext context, bool isRu) {
    final s = ProfileStrings(isRu);
    return Row(
      children: [
        Expanded(
          child: Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: context.tokens.border),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => context.push('/history'),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
                child: Column(
                  children: [
                    const Icon(Icons.history_rounded, color: Color(0xFF81C784), size: 26),
                    const SizedBox(height: 6),
                    Text(
                      s.history,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      s.historySubtitle,
                      style: TextStyle(fontSize: 10, color: context.tokens.textPrimary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: context.tokens.border),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => context.push('/achievements'),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
                child: Column(
                  children: [
                    const Icon(Icons.emoji_events_rounded, color: Color(0xFFFFD700), size: 26),
                    const SizedBox(height: 6),
                    Text(
                      s.awardsTitle,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      s.awardsSubtitle,
                      style: TextStyle(fontSize: 10, color: context.tokens.textPrimary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Card(
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: context.tokens.border),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => context.push('/statistics'),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
                child: Column(
                  children: [
                    const Icon(Icons.bar_chart_rounded, color: Color(0xFF64B5F6), size: 26),
                    const SizedBox(height: 6),
                    Text(
                      s.statistics,
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      s.statisticsSubtitle,
                      style: TextStyle(fontSize: 10, color: context.tokens.textPrimary),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 4),
      child: Text(
        title,
        style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: context.tokens.accent),
      ),
    );
  }
}

/// Asks for a MyAnimeList export link, downloads it and imports its entries.
///
/// Returns true when an import completed, so the caller can refresh its library.
/// Failures stay inside the dialog: a mistyped link is the common case and
/// retyping beats reopening the whole flow.
Future<bool> showMalUrlImportDialog(BuildContext context, {required bool isRu}) async {
  final s = ProfileStrings(isRu);
  final controller = TextEditingController();
  final messenger = ScaffoldMessenger.of(context);
  var busy = false;
  String? errorText;

  Future<void> submit(StateSetter setDialogState, BuildContext dialogContext) async {
    final url = controller.text.trim();
    if (url.isEmpty) {
      setDialogState(
        () => errorText = s.pasteLinkError,
      );
      return;
    }
    setDialogState(() {
      busy = true;
      errorText = null;
    });

    try {
      final result = await MalUrlImporter.importFromUrl(url);
      final parts = <String>[
        s.addedTitles('${result.importedCount}'),
        s.updatedTitles('${result.updatedCount}'),
      ];
      if (result.failedCount > 0) {
        parts.add(s.failedTitles('${result.failedCount}'));
      }
      messenger.showSnackBar(
        SnackBar(
          content: Text(s.malUrlImport(parts.join(', '))),
          backgroundColor: Colors.green.shade800,
        ),
      );
      if (dialogContext.mounted) Navigator.of(dialogContext).pop(true);
    } on MalUrlImportException catch (e) {
      if (!dialogContext.mounted) return;
      setDialogState(() {
        busy = false;
        errorText = _malImportErrorText(e.kind, isRu);
      });
    } catch (_) {
      if (!dialogContext.mounted) return;
      setDialogState(() {
        busy = false;
        errorText = s.importFailed;
      });
    }
  }

  final imported = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        backgroundColor: context.tokens.surfaceRaised,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(s.importFromUrl),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              s.importDialogDescription,
              style: TextStyle(fontSize: 12, color: context.tokens.textPrimary),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              enabled: !busy,
              autofocus: true,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.go,
              onSubmitted: busy ? null : (_) => submit(setDialogState, dialogContext),
              decoration: InputDecoration(
                hintText: 'https://example.com/mangalist.xml',
                errorText: errorText,
                errorMaxLines: 3,
                prefixIcon: const Icon(Icons.link_rounded),
                filled: true,
                fillColor: context.tokens.surfaceRaised,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
            if (busy) ...[
              const SizedBox(height: 14),
              LinearProgressIndicator(minHeight: 3, color: context.tokens.accent),
              const SizedBox(height: 6),
              Text(
                s.importInProgress,
                style: TextStyle(fontSize: 11, color: context.tokens.accent),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.of(dialogContext).pop(false),
            child: Text(s.cancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: context.tokens.accent),
            onPressed: busy ? null : () => submit(setDialogState, dialogContext),
            child: busy
                ? SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2, color: context.tokens.onAccent),
                  )
                : Text(s.importAction),
          ),
        ],
      ),
    ),
  );

  // The text field keeps listening during the pop animation, so the controller
  // is released only after the route is fully gone.
  Future<void>.delayed(const Duration(milliseconds: 400), controller.dispose);
  return imported == true;
}

String _malImportErrorText(MalUrlImportError kind, bool isRu) {
  final s = ProfileStrings(isRu);
  switch (kind) {
    case MalUrlImportError.invalidUrl:
      return s.errorInvalidUrl;
    case MalUrlImportError.timeout:
      return s.errorTimeout;
    case MalUrlImportError.tooLarge:
      return s.errorTooLarge;
    case MalUrlImportError.httpStatus:
      return s.errorHttpStatus;
    case MalUrlImportError.network:
      return s.errorNetwork;
    case MalUrlImportError.importFailed:
      return s.errorNotMalExport;
  }
}
