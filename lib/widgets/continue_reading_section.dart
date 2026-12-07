import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:mangaloader/providers/continue_reading_provider.dart';
import 'package:mangaloader/desktop/desktop_platform.dart';
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/theme/app_tokens.dart';
import 'package:mangaloader/l10n/strings/continue_reading_strings.dart';

class ContinueReadingSection extends ConsumerWidget {
  final bool isRu;
  final MangaSearchResult? featured;

  const ContinueReadingSection({super.key, required this.isRu, this.featured});

  double _calculateProgress(ContinueReadingItem item) {
    if (item.totalChapters > 0) {
      if (item.readChapters > 0) {
        return (item.readChapters / item.totalChapters).clamp(0.0, 1.0);
      }
      final chNum = double.tryParse(item.lastReadChapter) ?? 0.0;
      if (chNum > 0) {
        return (chNum / item.totalChapters).clamp(0.0, 1.0);
      }
    }
    return 0.05;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ContinueReadingStrings(isRu);
    final continueAsync = ref.watch(continueReadingProvider);

    if (isDesktopPlatform) {
      return _desktopSection(context, ref, s, continueAsync.valueOrNull);
    }

    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return continueAsync.when(
      data: (items) {
        if (items.isEmpty) return const SizedBox.shrink();

        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppTokens.spaceLg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(s.title, style: theme.textTheme.headlineLarge),
                  ),
                  TextButton(
                    onPressed: () => context.go('/library'),
                    child: Text(s.library),
                  ),
                ],
              ),
              const SizedBox(height: AppTokens.spaceSm),
              LayoutBuilder(
                builder: (context, constraints) {
                  final cardWidth =
                      constraints.maxWidth.clamp(0.0, 360.0).toDouble();
                  return SizedBox(
                    height: 148,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: items.length,
                      separatorBuilder: (_, __) =>
                          const SizedBox(width: AppTokens.spaceMd),
                      itemBuilder: (context, index) {
                        final item = items[index];
                        final title =
                            item.rusName.isEmpty ? item.name : item.rusName;
                        final progress = _calculateProgress(item);

                        return SizedBox(
                          width: cardWidth,
                          child: Card(
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: () async {
                                await context.push('/manga/${item.slugUrl}');
                                if (context.mounted) {
                                  ref.invalidate(continueReadingProvider);
                                }
                              },
                              child: Row(
                                children: [
                                  SizedBox(
                                    width: 88,
                                    height: double.infinity,
                                    child: CachedNetworkImage(
                                      imageUrl: item.coverUrl,
                                      httpHeaders: const {
                                        'Referer': 'https://mangalib.org/',
                                      },
                                      fit: BoxFit.cover,
                                      placeholder: (_, __) => ColoredBox(
                                        color: colors.surfaceContainerHighest,
                                      ),
                                      errorWidget: (_, __, ___) => Icon(
                                        Icons.broken_image_outlined,
                                        color: colors.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.all(
                                        AppTokens.spaceMd,
                                      ),
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.titleMedium,
                                          ),
                                          const SizedBox(
                                              height: AppTokens.spaceXs),
                                          LinearProgressIndicator(
                                            value: progress,
                                            minHeight: 3,
                                            semanticsLabel: s.subtitle,
                                          ),
                                          const SizedBox(
                                              height: AppTokens.spaceXs),
                                          Text(
                                            s.chapter(item.lastReadVolume,
                                                item.lastReadChapter),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodySmall,
                                          ),
                                          if (item.unreadCount > 0)
                                            Text(
                                              s.unread('${item.unreadCount}'),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: theme.textTheme.bodySmall,
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  IconButton.filled(
                                    tooltip: s.title,
                                    onPressed: () async {
                                      await context.push(
                                        '/read/${item.slugUrl}/${item.lastReadVolume}/${item.lastReadChapter}',
                                      );
                                      if (context.mounted) {
                                        ref.invalidate(continueReadingProvider);
                                      }
                                    },
                                    icon: const Icon(Icons.play_arrow_rounded),
                                  ),
                                  const SizedBox(width: AppTokens.spaceSm),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  );
                },
              ),
            ],
          ),
        );
      },
      loading: () => const SizedBox.shrink(),
      error: (_, __) => const SizedBox.shrink(),
    );
  }

  Widget _desktopSection(
    BuildContext context,
    WidgetRef ref,
    ContinueReadingStrings s,
    List<ContinueReadingItem>? items,
  ) {
    final recent = items?.firstOrNull;
    final next = items?.skip(1).firstOrNull;
    final fallback = featured;
    final theme = Theme.of(context);

    Future<void> openReader(ContinueReadingItem item) async {
      await context.push(
        '/read/${item.slugUrl}/${item.lastReadVolume}/${item.lastReadChapter}',
      );
      if (context.mounted) ref.invalidate(continueReadingProvider);
    }

    final hero = switch ((recent, fallback)) {
      (final item?, _) => _ReadingFeature(
          title: item.rusName.isEmpty ? item.name : item.rusName,
          chapter: s.chapter(item.lastReadVolume, item.lastReadChapter),
          progress: _knownProgress(item),
          coverUrl: item.coverUrl,
          buttonLabel: s.resume,
          onPressed: () => openReader(item),
          onDetails: () => context.push('/manga/${item.slugUrl}'),
        ),
      (_, final manga?) => _ReadingFeature(
          title: manga.rusName.isEmpty ? manga.name : manga.rusName,
          coverUrl: manga.coverUrl,
          buttonLabel: s.openTitle,
          onPressed: () => context.push('/manga/${manga.slugUrl}'),
        ),
      _ => null,
    };

    if (hero == null) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  recent == null ? s.start : s.title,
                  style: theme.textTheme.headlineLarge?.copyWith(
                    fontSize: 29,
                    height: 1.15,
                  ),
                ),
              ),
            ),
            if ((items?.length ?? 0) > 2)
              TextButton(
                onPressed: () => context.go('/library'),
                child: Text(s.library),
              ),
          ],
        ),
        const SizedBox(height: 16),
        LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 865;
            final extraTextHeight =
                MediaQuery.textScalerOf(context).scale(130) - 130;
            final height = (constraints.maxWidth * 0.19).clamp(220.0, 260.0) +
                extraTextHeight.clamp(0.0, 180.0);
            final secondary = next == null
                ? null
                : _NextReading(
                    item: next,
                    strings: s,
                    onDetails: () => context.push('/manga/${next.slugUrl}'),
                    onResume: () => openReader(next),
                  );
            if (wide && secondary != null) {
              return SizedBox(
                height: height.toDouble(),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 3, child: hero),
                    const SizedBox(width: 30),
                    Expanded(flex: 2, child: secondary),
                  ],
                ),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(height: height.toDouble(), child: hero),
                if (secondary != null) ...[
                  const SizedBox(height: AppTokens.spaceMd),
                  SizedBox(height: 104, child: secondary),
                ],
              ],
            );
          },
        ),
      ],
    );
  }
}

class _ReadingFeature extends StatelessWidget {
  const _ReadingFeature({
    required this.title,
    required this.coverUrl,
    required this.buttonLabel,
    required this.onPressed,
    this.chapter,
    this.progress,
    this.onDetails,
  });

  final String title;
  final String coverUrl;
  final String buttonLabel;
  final VoidCallback onPressed;
  final String? chapter;
  final double? progress;
  final VoidCallback? onDetails;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(AppTokens.radiusMd);

    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        border: Border.all(color: AppTokens.border),
        borderRadius: radius,
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: ColoredBox(
          color: AppTokens.heroBackground,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 580;
              final padding = compact ? 20.0 : 36.0;
              return Stack(
                fit: StackFit.expand,
                children: [
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: FractionallySizedBox(
                      widthFactor: compact ? 0.88 : 0.68,
                      heightFactor: 1,
                      child: _ReadingCover(coverUrl: coverUrl, wide: true),
                    ),
                  ),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: AlignmentDirectional.centerStart,
                        end: AlignmentDirectional.centerEnd,
                        colors: [
                          AppTokens.heroBackground,
                          AppTokens.heroBackground,
                          AppTokens.heroScrim,
                          Colors.transparent,
                        ],
                        stops: [0, 0.32, 0.49, 0.86],
                      ),
                    ),
                  ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                          horizontal: padding, vertical: 18),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: compact
                              ? constraints.maxWidth * 0.72
                              : (constraints.maxWidth * 0.53).clamp(0.0, 382.0),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Material(
                              type: MaterialType.transparency,
                              child: InkWell(
                                onTap: onDetails,
                                borderRadius: radius,
                                child: Text(
                                  title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context)
                                      .textTheme
                                      .displayLarge
                                      ?.copyWith(
                                        fontSize: compact ? 27 : 38,
                                        letterSpacing: -0.8,
                                        height: 1.03,
                                        color: Colors.white,
                                      ),
                                ),
                              ),
                            ),
                            if (chapter case final label?) ...[
                              const SizedBox(height: 10),
                              Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: AppTokens.textSecondary,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 17,
                                ),
                              ),
                            ],
                            if (progress case final value?) ...[
                              const SizedBox(height: 8),
                              _ReadingProgress(
                                value: value,
                                trackColor: AppTokens.borderStrong,
                                labelColor: AppTokens.textSecondary,
                              ),
                            ],
                            const SizedBox(height: 12),
                            FilledButton(
                              onPressed: onPressed,
                              style: FilledButton.styleFrom(
                                backgroundColor: AppTokens.heroButton,
                                foregroundColor: AppTokens.ink,
                                shape: RoundedRectangleBorder(
                                    borderRadius: radius),
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 22),
                                minimumSize: const Size(0, 42),
                                textStyle: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              child: Text(buttonLabel,
                                  overflow: TextOverflow.ellipsis),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _NextReading extends StatelessWidget {
  const _NextReading({
    required this.item,
    required this.strings,
    required this.onDetails,
    required this.onResume,
  });

  final ContinueReadingItem item;
  final ContinueReadingStrings strings;
  final VoidCallback onDetails;
  final VoidCallback onResume;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxHeight < 150;
        final coverWidth = (constraints.maxHeight * 0.75)
            .clamp(0.0, constraints.maxWidth * 0.44)
            .toDouble();
        final radius = BorderRadius.circular(AppTokens.radiusMd);
        final title = item.rusName.isEmpty ? item.name : item.rusName;
        return Row(
          children: [
            SizedBox(
              width: coverWidth,
              height: constraints.maxHeight,
              child: Material(
                color: AppTokens.heroBackground,
                borderRadius: radius,
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _ReadingCover(coverUrl: item.coverUrl),
                    Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        onTap: onDetails,
                        child: Semantics(label: title),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            SizedBox(width: compact ? 14 : 22),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontSize: compact ? 16 : 22,
                      fontWeight: FontWeight.w700,
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    strings.chapter(item.lastReadVolume, item.lastReadChapter),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: compact ? 13 : 16,
                    ),
                  ),
                  if ((compact ? null : _knownProgress(item))
                      case final double value) ...[
                    const SizedBox(height: 10),
                    _ReadingProgress(value: value),
                  ],
                ],
              ),
            ),
            IconButton(
              tooltip: strings.resume,
              onPressed: onResume,
              color: theme.colorScheme.primary,
              icon: const Icon(Icons.arrow_forward_rounded),
            ),
          ],
        );
      },
    );
  }
}

class _ReadingCover extends StatelessWidget {
  const _ReadingCover({required this.coverUrl, this.wide = false});

  final String coverUrl;
  final bool wide;

  @override
  Widget build(BuildContext context) {
    return CachedNetworkImage(
      imageUrl: coverUrl,
      httpHeaders: const {'Referer': 'https://mangalib.org/'},
      fit: BoxFit.cover,
      alignment: wide ? const Alignment(0, -0.55) : Alignment.topCenter,
      errorWidget: (_, __, ___) =>
          const ColoredBox(color: AppTokens.surfaceCard),
    );
  }
}

double? _knownProgress(ContinueReadingItem item) => item.totalChapters > 0
    ? (item.readChapters / item.totalChapters).clamp(0.0, 1.0)
    : null;

class _ReadingProgress extends StatelessWidget {
  const _ReadingProgress({
    required this.value,
    this.trackColor,
    this.labelColor,
  });
  final double value;
  final Color? trackColor;
  final Color? labelColor;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final percent = '${(value * 100).round()}%';
    return Row(
      children: [
        Expanded(
          child: LinearProgressIndicator(
            value: value,
            color: AppTokens.success,
            backgroundColor: trackColor ?? colors.surfaceContainerHighest,
            minHeight: 3,
            semanticsValue: percent,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          percent,
          style: TextStyle(color: labelColor ?? colors.onSurfaceVariant),
        ),
      ],
    );
  }
}
