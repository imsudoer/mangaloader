import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:mangaloader/desktop/desktop_platform.dart';
import 'package:mangaloader/l10n/strings/continue_reading_strings.dart';
import 'package:mangaloader/l10n/strings/home_strings.dart';
import 'package:mangaloader/providers/settings_provider.dart';
import 'package:mangaloader/theme/app_tokens.dart';

/// Order and visibility editor for the home tab blocks.
Future<void> showHomeSectionsEditor(BuildContext context) {
  if (isDesktopPlatform) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: context.tokens.surfaceBase,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusXl),
          side: BorderSide(color: context.tokens.border),
        ),
        child: const SizedBox(
          width: 480,
          height: 540,
          child: _HomeSectionsEditor(),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.tokens.surfaceBase,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(AppTokens.radiusXl)),
    ),
    builder: (ctx) => SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(ctx).height * 0.72,
        child: const _HomeSectionsEditor(),
      ),
    ),
  );
}

class _HomeSectionsEditor extends ConsumerWidget {
  const _HomeSectionsEditor();

  String _titleFor(
    HomeSection section,
    HomeStrings home,
    ContinueReadingStrings continueReading,
  ) {
    return switch (section) {
      HomeSection.continueReading => continueReading.title,
      HomeSection.recommendations => home.recommendations,
      HomeSection.popular => home.popular,
      HomeSection.topViews => home.topViews,
      HomeSection.latestUpdates => home.latestUpdates,
      HomeSection.newReleases => home.newReleases,
    };
  }

  String _subtitleFor(
    HomeSection section,
    HomeStrings home,
    ContinueReadingStrings continueReading,
  ) {
    return switch (section) {
      HomeSection.continueReading => continueReading.subtitle,
      HomeSection.recommendations => home.recommendationsSubtitle,
      HomeSection.popular => home.popularSubtitle,
      HomeSection.topViews => home.topViewsSubtitle,
      HomeSection.latestUpdates => home.latestUpdatesSubtitle,
      HomeSection.newReleases => home.newReleasesSubtitle,
    };
  }

  IconData _iconFor(HomeSection section) {
    return switch (section) {
      HomeSection.continueReading => Icons.auto_stories_rounded,
      HomeSection.recommendations => Icons.recommend_rounded,
      HomeSection.popular => Icons.local_fire_department_rounded,
      HomeSection.topViews => Icons.trending_up_rounded,
      HomeSection.latestUpdates => Icons.update_rounded,
      HomeSection.newReleases => Icons.auto_awesome_rounded,
    };
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isRu = HomeStrings.of(context).isRu;
    final home = HomeStrings(isRu);
    final continueReading = ContinueReadingStrings(isRu);
    final prefs = ref.watch(homeSectionsProvider);
    final notifier = ref.read(homeSectionsProvider.notifier);
    final isDefault = prefs.length == HomeSection.values.length &&
        [
          for (var i = 0; i < prefs.length; i++)
            prefs[i].section == HomeSection.values[i] && prefs[i].visible,
        ].every((value) => value);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  home.sectionsTitle,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: context.tokens.textStrong,
                  ),
                ),
              ),
              TextButton(
                onPressed: isDefault ? null : notifier.reset,
                child: Text(home.sectionsReset),
              ),
              IconButton(
                tooltip: home.sectionsDone,
                icon: Icon(Icons.close_rounded, color: context.tokens.textPrimary),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              home.sectionsHint,
              style: TextStyle(
                fontSize: 12,
                color: context.tokens.textSecondary,
                height: 1.35,
              ),
            ),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            padding: const EdgeInsets.fromLTRB(10, 10, 10, 16),
            itemCount: prefs.length,
            onReorderItem: notifier.move,
            itemBuilder: (context, index) {
              final pref = prefs[index];
              final title = _titleFor(pref.section, home, continueReading);
              final subtitle = _subtitleFor(pref.section, home, continueReading);
              return Material(
                key: ValueKey(pref.section.id),
                color: Colors.transparent,
                child: Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: context.tokens.surfaceRaised,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: context.tokens.border),
                  ),
                  child: Row(
                    children: [
                      ReorderableDragStartListener(
                        index: index,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(8, 14, 4, 14),
                          child: Icon(
                            Icons.drag_handle_rounded,
                            color: context.tokens.textSecondary,
                          ),
                        ),
                      ),
                      Icon(
                        _iconFor(pref.section),
                        size: 18,
                        color: pref.visible ? context.tokens.accent : context.tokens.textSecondary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              title,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: pref.visible ? context.tokens.textStrong : context.tokens.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              subtitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: context.tokens.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Switch(
                          value: pref.visible,
                          onChanged: (_) => notifier.toggle(pref.section),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
