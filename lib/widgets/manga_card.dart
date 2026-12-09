import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:mangaloader/l10n/strings/card_strings.dart';
import 'package:mangaloader/l10n/strings/home_strings.dart';
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/providers/library_provider.dart';
import 'package:mangaloader/theme/app_tokens.dart';
import 'package:mangaloader/utils/search_highlight.dart';

/// Tag shared by a cover thumbnail and the large cover on the details header.
String coverHeroTag(String slugUrl) => 'cover-$slugUrl';

/// Declares a cover-hero namespace. The shell keeps several screens mounted at
/// once, and a tag may only be claimed by one live Hero per namespace, so each
/// tab gets its own scope while a flight to the details page still matches on
/// the plain [coverHeroTag] string.
class CoverHeroScope extends InheritedWidget {
  const CoverHeroScope({super.key, required super.child});

  @override
  bool updateShouldNotify(CoverHeroScope oldWidget) => false;
}

/// Claims a hero tag for its subtree. The first card of a given title inside a
/// scope owns the tag; duplicates stay static instead of throwing
/// "multiple heroes share the same tag" when a flight starts.
class _CoverHero extends StatefulWidget {
  const _CoverHero({required this.tag, required this.child});

  final String tag;
  final Widget child;

  @override
  State<_CoverHero> createState() => _CoverHeroState();
}

class _CoverHeroState extends State<_CoverHero> {
  static final Object _globalScope = Object();

  Object? _scope;
  String? _claimedTag;
  bool _ownsTag = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncClaim();
  }

  @override
  void didUpdateWidget(covariant _CoverHero oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tag != widget.tag) _syncClaim();
  }

  @override
  void dispose() {
    _releaseClaim();
    super.dispose();
  }

  void _syncClaim() {
    final scope =
        context.getElementForInheritedWidgetOfExactType<CoverHeroScope>() ??
            ModalRoute.of(context) ??
            _globalScope;
    if (_claimedTag == widget.tag && identical(_scope, scope)) return;
    _releaseClaim();
    _scope = scope;
    _claimedTag = widget.tag;
    _ownsTag = _CoverHeroRegistry.claim(scope, widget.tag, this);
  }

  void _releaseClaim() {
    final scope = _scope;
    final tag = _claimedTag;
    if (scope == null || tag == null) return;
    _CoverHeroRegistry.release(scope, tag, this);
    _scope = null;
    _claimedTag = null;
    _ownsTag = false;
  }

  void _promote() {
    if (!mounted || _ownsTag) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _ownsTag = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    return HeroMode(
      enabled: _ownsTag,
      child: Hero(tag: widget.tag, child: widget.child),
    );
  }
}

class _CoverHeroRegistry {
  static final Map<Object, Map<String, List<_CoverHeroState>>> _owners = {};

  static bool claim(Object scope, String tag, _CoverHeroState hero) {
    final byTag = _owners.putIfAbsent(
      scope,
      () => <String, List<_CoverHeroState>>{},
    );
    final queue = byTag.putIfAbsent(tag, () => <_CoverHeroState>[]);
    queue.add(hero);
    return identical(queue.first, hero);
  }

  static void release(Object scope, String tag, _CoverHeroState hero) {
    final byTag = _owners[scope];
    final queue = byTag?[tag];
    if (byTag == null || queue == null) return;
    final wasOwner = queue.isNotEmpty && identical(queue.first, hero);
    queue.remove(hero);
    if (queue.isEmpty) {
      byTag.remove(tag);
      if (byTag.isEmpty) _owners.remove(scope);
      return;
    }
    if (wasOwner) queue.first._promote();
  }
}

class MangaCard extends ConsumerWidget {
  final MangaSearchResult manga;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool posterShelf;
  final VoidCallback? onPreview;

  /// Set to false in contexts rendered outside a ProviderScope, or where the
  /// library indicator is redundant (the library screen itself).
  final bool showLibraryBadge;

  /// Marks the parts of the title that matched a search, so offline results show
  /// why they were returned. Null in grids that were not produced by a search.
  final String? highlightQuery;

  const MangaCard({
    super.key,
    required this.manga,
    required this.onTap,
    this.onLongPress,
    this.posterShelf = false,
    this.onPreview,
    this.showLibraryBadge = true,
    this.highlightQuery,
  });

  Widget? _buildLibraryStatusBadge(BuildContext context, WidgetRef ref) {
    // Only the membership of this single title is watched, so the card is not
    // rebuilt when another title changes list.
    final listType = ref.watch(mangaListTypeProvider(manga.id.toInt()));
    if (listType == null) return null;

    IconData icon;
    Color color;
    String tooltip;

    final s = CardStrings.of(context);
    switch (listType) {
      case ListType.reading:
        icon = Icons.auto_stories_rounded;
        color = const Color(0xFF64B5F6);
        tooltip = s.reading;
        break;
      case ListType.planToRead:
        icon = Icons.bookmark_rounded;
        color = const Color(0xFFFFB74D);
        tooltip = s.planToRead;
        break;
      case ListType.completed:
        icon = Icons.check_circle_rounded;
        color = const Color(0xFF81C784);
        tooltip = s.completed;
        break;
      case ListType.favorites:
        icon = Icons.favorite_rounded;
        color = const Color(0xFFF06292);
        tooltip = s.favorites;
        break;
      case ListType.dropped:
        icon = Icons.delete_outline_rounded;
        color = Colors.redAccent;
        tooltip = s.dropped;
        break;
      case ListType.onHold:
        icon = Icons.pause_circle_outline_rounded;
        color = Colors.grey;
        tooltip = s.onHold;
        break;
    }

    return Tooltip(
      message: tooltip,
      child: Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: color.withValues(alpha: 0.85), width: 1),
        ),
        child: Icon(icon, size: 12, color: color),
      ),
    );
  }

  TextSpan _titleSpan(String title) {
    final query = highlightQuery;
    final ranges =
        query == null ? const <(int, int)>[] : highlightRanges(title, query);
    if (ranges.isEmpty) return TextSpan(text: title);

    final children = <TextSpan>[];
    var cursor = 0;
    for (final (start, end) in ranges) {
      if (start > cursor) {
        children.add(TextSpan(text: title.substring(cursor, start)));
      }
      children.add(TextSpan(
        text: title.substring(start, end),
        style: const TextStyle(
          decoration: TextDecoration.underline,
          fontWeight: FontWeight.w800,
        ),
      ));
      cursor = end;
    }
    if (cursor < title.length) {
      children.add(TextSpan(text: title.substring(cursor)));
    }
    return TextSpan(children: children);
  }

  Widget _cover(ColorScheme colors) => _CoverHero(
        tag: coverHeroTag(manga.slugUrl),
        child: CachedNetworkImage(
          imageUrl: manga.coverUrl,
          httpHeaders: const {'Referer': 'https://mangalib.org/'},
          alignment: Alignment.topCenter,
          fit: BoxFit.cover,
          memCacheWidth: 320,
          memCacheHeight: 480,
          placeholder: (_, __) => ColoredBox(
            color: colors.surfaceContainerHighest,
          ),
          errorWidget: (_, __, ___) => ColoredBox(
            color: colors.surfaceContainerHighest,
            child: Center(
              child: Icon(
                Icons.broken_image_outlined,
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
        ),
      );

  static double posterCaptionHeight(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(17) * 2 * 1.18 +
      MediaQuery.textScalerOf(context).scale(13) * 1.25 +
      15;

  Widget _shelfPoster(BuildContext context, String title) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final radius = BorderRadius.circular(AppTokens.radiusMd);
    return GestureDetector(
      onSecondaryTap: onPreview,
      child: Material(
        color: Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          borderRadius: radius,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: radius,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      _cover(colors),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.all(
                            color:
                                theme.dividerTheme.color ?? theme.dividerColor,
                          ),
                          borderRadius: radius,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                height: posterCaptionHeight(context),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(5, 6, 5, 1),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                              child: Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontSize: 17,
                              height: 1.18,
                              fontWeight: FontWeight.w700,
                            ),
                          )),
                          if (onPreview != null)
                            IconButton(
                              tooltip: HomeStrings.of(context).quickPreview,
                              onPressed: onPreview,
                              icon: const Icon(Icons.visibility_outlined,
                                  size: 16),
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints.tightFor(
                                  width: 28, height: 24),
                            ),
                        ],
                      ),
                      if (manga.mangaType.isNotEmpty ||
                          (double.tryParse(manga.ratingAverage) ?? 0) > 0)
                        Text(
                          [
                            if ((double.tryParse(manga.ratingAverage) ?? 0) > 0)
                              manga.ratingAverage,
                            if (manga.mangaType.isNotEmpty) manga.mangaType,
                          ].join('  /  '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                            fontSize: 13,
                            height: 1.25,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final title = manga.rusName.isNotEmpty ? manga.rusName : manga.name;
    if (posterShelf) return _shelfPoster(context, title);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final libBadge =
        showLibraryBadge ? _buildLibraryStatusBadge(context, ref) : null;
    final rating = double.tryParse(manga.ratingAverage) ?? 0;

    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: colors.surface,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppTokens.radiusSm),
        side: BorderSide(color: theme.dividerColor),
      ),
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        focusColor: colors.onSurface.withValues(alpha: 0.18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _cover(colors),
                  if (libBadge != null)
                    PositionedDirectional(
                      top: AppTokens.spaceSm,
                      end: AppTokens.spaceSm,
                      child: libBadge,
                    ),
                  if (manga.mangaType.isNotEmpty)
                    PositionedDirectional(
                      top: AppTokens.spaceSm,
                      start: AppTokens.spaceSm,
                      end: libBadge == null
                          ? AppTokens.spaceSm
                          : AppTokens.spaceXl + AppTokens.spaceSm,
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppTokens.spaceXs,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppTokens.surfaceDeep,
                            borderRadius: BorderRadius.circular(
                              AppTokens.spaceXs,
                            ),
                          ),
                          child: Text(
                            manga.mangaType,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: AppTokens.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(AppTokens.spaceSm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    _titleSpan(title),
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: colors.onSurface,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (rating > 0)
                    Row(
                      children: [
                        Icon(
                          Icons.star_outline_rounded,
                          size: 14,
                          color: colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: AppTokens.spaceXs),
                        Flexible(
                          child: Text(
                            manga.ratingAverage,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
