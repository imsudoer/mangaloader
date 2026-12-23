import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:mangaloader/l10n/strings/onboarding_strings.dart';
import 'package:mangaloader/providers/library_provider.dart';
import 'package:mangaloader/providers/settings_provider.dart';
import 'package:mangaloader/services/onboarding_service.dart';
import 'package:mangaloader/src/rust/api/storage.dart' as rust_storage;
import 'package:mangaloader/theme/app_tokens.dart';

/// Four short setup steps shown on a fresh install: language and theme,
/// reader preset, optional account and optional backup restore.
class OnboardingPage extends ConsumerStatefulWidget {
  const OnboardingPage({super.key});

  @override
  ConsumerState<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends ConsumerState<OnboardingPage> {
  static const int _pageCount = 4;
  static const Duration _pageDuration = Duration(milliseconds: 240);

  final PageController _pageController = PageController();
  int _page = 0;
  String _readerPreset = 'vertical';
  bool _restoring = false;
  bool _restored = false;
  bool _restoreFailed = false;
  bool _finishing = false;

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _goNext() {
    if (_page >= _pageCount - 1) return;
    _pageController.nextPage(duration: _pageDuration, curve: Curves.easeOutCubic);
  }

  void _goBack() {
    if (_page == 0) return;
    _pageController.previousPage(duration: _pageDuration, curve: Curves.easeOutCubic);
  }

  Future<void> _finish() async {
    if (_finishing) return;
    setState(() => _finishing = true);
    await OnboardingService.markCompleted();
    if (!mounted) return;
    context.go('/');
  }

  void _selectPreset(String mode) {
    setState(() => _readerPreset = mode);
    final prefs = ref.read(readerPrefsProvider);
    ref.read(readerPrefsProvider.notifier).update(prefs.copyWith(mode: mode));
  }

  Future<void> _restoreBackup() async {
    if (_restoring) return;
    setState(() {
      _restoring = true;
      _restored = false;
      _restoreFailed = false;
    });
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
      );
      final path = result?.files.single.path;
      if (path == null) {
        if (mounted) setState(() => _restoring = false);
        return;
      }
      final content = await File(path).readAsString();
      final restored = await rust_storage.importBackupJson(jsonContent: content);
      if (restored) {
        await ref.read(libraryProvider.notifier).loadAll();
      }
      if (!mounted) return;
      setState(() {
        _restoring = false;
        _restored = restored;
        _restoreFailed = !restored;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _restoring = false;
        _restored = false;
        _restoreFailed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final selectedLocale = ref.watch(localeProvider);
    final isRu =
        (selectedLocale?.languageCode ?? Localizations.localeOf(context).languageCode) == 'ru';
    final s = OnboardingStrings(isRu);
    final isLast = _page == _pageCount - 1;
    final signedIn = ref.watch(currentUserProfileProvider) != null;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 620),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 8, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          s.stepLabel(_page + 1, _pageCount),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: context.tokens.textSecondary,
                          ),
                        ),
                      ),
                      if (!isLast)
                        TextButton(
                          onPressed: _finishing ? null : _finish,
                          child: Text(s.skip),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: PageView(
                    controller: _pageController,
                    physics: const NeverScrollableScrollPhysics(),
                    onPageChanged: (index) => setState(() => _page = index),
                    children: [
                      _buildLanguageThemePage(s, isRu, selectedLocale),
                      _buildReaderPage(s),
                      _buildAccountPage(s),
                      _buildBackupPage(s),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                  child: Row(
                    children: [
                      if (_page > 0)
                        TextButton(
                          onPressed: _finishing ? null : _goBack,
                          child: Text(s.back),
                        ),
                      const Spacer(),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: context.tokens.accent,
                          foregroundColor: context.tokens.onAccent,
                          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                        onPressed: _finishing ? null : (isLast ? _finish : _goNext),
                        child: Text(isLast
                            ? s.finish
                            : (_page == 2 && !signedIn ? s.later : s.next)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _pageShell({
    required String title,
    required String subtitle,
    required List<Widget> children,
  }) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.bold,
              color: context.tokens.textStrong,
              height: 1.2,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            subtitle,
            style: TextStyle(
              fontSize: 13,
              color: context.tokens.textSecondary,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 24),
          ...children,
        ],
      ),
    );
  }

  Widget _label(String text) {
    return Text(
      text,
      style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: context.tokens.textStrong),
    );
  }

  Widget _buildLanguageThemePage(OnboardingStrings s, bool isRu, Locale? selectedLocale) {
    final currentLocaleCode = selectedLocale == null ? 'system' : selectedLocale.languageCode;
    final themeMode = ref.watch(themeModeProvider);

    return _pageShell(
      title: s.welcomeTitle,
      subtitle: s.welcomeSubtitle,
      children: [
        _label(s.languageTitle),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SegmentedButton<String>(
            style: SegmentedButton.styleFrom(
              selectedBackgroundColor: context.tokens.accent,
              selectedForegroundColor: context.tokens.onAccent,
              foregroundColor: context.tokens.textPrimary,
            ),
            segments: [
              ButtonSegment(value: 'system', label: Text(s.languageAuto)),
              const ButtonSegment(value: 'ru', label: Text('Русский')),
              const ButtonSegment(value: 'en', label: Text('English')),
            ],
            selected: {currentLocaleCode},
            onSelectionChanged: (val) {
              final code = val.first;
              ref
                  .read(localeProvider.notifier)
                  .setLocale(code == 'system' ? null : Locale(code));
            },
          ),
        ),
        const SizedBox(height: 24),
        _label(s.themeTitle),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SegmentedButton<ThemeMode>(
            style: SegmentedButton.styleFrom(
              selectedBackgroundColor: context.tokens.accent,
              selectedForegroundColor: context.tokens.onAccent,
              foregroundColor: context.tokens.textPrimary,
            ),
            segments: [
              ButtonSegment(value: ThemeMode.system, label: Text(s.themeSystem)),
              ButtonSegment(value: ThemeMode.dark, label: Text(s.themeDark)),
              ButtonSegment(value: ThemeMode.light, label: Text(s.themeLight)),
            ],
            selected: {themeMode},
            onSelectionChanged: (val) {
              ref.read(themeModeProvider.notifier).setThemeMode(val.first);
            },
          ),
        ),
      ],
    );
  }

  Widget _buildReaderPage(OnboardingStrings s) {
    final presets = <(String, IconData, String, String)>[
      ('vertical', Icons.swap_vert_rounded, s.webtoonTitle, s.webtoonDescription),
      ('rtl', Icons.auto_stories_rounded, s.mangaTitle, s.mangaDescription),
      ('ltr', Icons.menu_book_rounded, s.comicTitle, s.comicDescription),
    ];

    return _pageShell(
      title: s.readerTitle,
      subtitle: s.readerSubtitle,
      children: [
        for (final (mode, icon, title, description) in presets) ...[
          _presetCard(
            mode: mode,
            icon: icon,
            title: title,
            description: description,
            selected: _readerPreset == mode,
            onTap: () => _selectPreset(mode),
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }

  Widget _presetCard({
    required String mode,
    required IconData icon,
    required String title,
    required String description,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      selected: selected,
      label: title,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: selected ? context.tokens.accent.withValues(alpha: 0.14) : context.tokens.surfaceRaised,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? context.tokens.accent : context.tokens.border,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: context.tokens.surfaceBase,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: selected ? context.tokens.accent : context.tokens.textPrimary, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: context.tokens.textStrong),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      description,
                      style: TextStyle(fontSize: 12, color: context.tokens.textSecondary, height: 1.3),
                    ),
                  ],
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 8),
                Icon(Icons.check_circle_rounded, color: context.tokens.accent, size: 22),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAccountPage(OnboardingStrings s) {
    final profile = ref.watch(currentUserProfileProvider);

    return _pageShell(
      title: s.accountTitle,
      subtitle: s.accountSubtitle,
      children: [
        if (profile != null)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: context.tokens.surfaceRaised,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: context.tokens.accent.withValues(alpha: 0.5)),
            ),
            child: Row(
              children: [
                Icon(Icons.check_circle_rounded, color: context.tokens.accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    s.accountSignedIn(profile.username),
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: context.tokens.textStrong),
                  ),
                ),
              ],
            ),
          )
        else
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: context.tokens.textPrimary,
              side: BorderSide(color: context.tokens.accent),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () => context.push('/login'),
            icon: const Icon(Icons.login_rounded, size: 18),
            label: Text(s.signIn),
          ),
      ],
    );
  }

  Widget _buildBackupPage(OnboardingStrings s) {
    return _pageShell(
      title: s.backupTitle,
      subtitle: s.backupSubtitle,
      children: [
        FilledButton.tonalIcon(
          style: FilledButton.styleFrom(
            backgroundColor: context.tokens.surfaceRaised,
            foregroundColor: context.tokens.onAccent,
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          onPressed: _restoring ? null : _restoreBackup,
          icon: _restoring
              ? SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: context.tokens.onAccent),
                )
              : const Icon(Icons.restore_rounded, size: 18),
          label: Text(s.restoreBackup),
        ),
        if (_restored) ...[
          const SizedBox(height: 14),
          Row(
            children: [
              Icon(Icons.check_circle_rounded, color: context.tokens.positive, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  s.backupRestored,
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: context.tokens.positive),
                ),
              ),
            ],
          ),
        ],
        if (_restoreFailed) ...[
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.error_outline_rounded, color: context.tokens.error, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  s.backupFailed,
                  style: TextStyle(fontSize: 13, color: context.tokens.error, height: 1.3),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}
