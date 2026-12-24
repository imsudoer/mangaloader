import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:mangaloader/src/rust/api/models.dart';
import 'package:mangaloader/services/content_filter.dart';
import 'package:mangaloader/widgets/collection_details_modal.dart';
import 'package:mangaloader/widgets/cover_tilt.dart';
import 'package:mangaloader/theme/app_tokens.dart';
import 'package:mangaloader/l10n/strings/collection_strings.dart';

class CollectionCard extends StatelessWidget {
  final MangaCollectionItem collection;

  const CollectionCard({
    super.key,
    required this.collection,
  });

  @override
  Widget build(BuildContext context) {
    final s = CollectionStrings.of(context);

    // A user collection may be titled after prohibited media, so it is hidden in
    // builds that are subject to the local content regulations.
    if (ContentFilter.isBlockedText(collection.name) ||
        ContentFilter.isBlockedText(collection.description)) {
      return const SizedBox.shrink();
    }

    return CoverTilt(
      borderRadius: 14,
      child: Card(
      clipBehavior: Clip.antiAlias,
      color: context.tokens.surfaceCard,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: context.tokens.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () {
          CollectionDetailsModal.show(
            context,
            collectionId: collection.id,
            fallbackTitle: collection.name,
          );
        },
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Top row: Author & Views
              Row(
                children: [
                  CircleAvatar(
                    radius: 12,
                    backgroundColor: context.tokens.borderStrong,
                    backgroundImage: collection.userAvatar.isNotEmpty
                      ? CachedNetworkImageProvider(collection.userAvatar)
                      : null,
                    child: collection.userAvatar.isEmpty
                      ? Text(
                          collection.username.isNotEmpty ? collection.username[0].toUpperCase() : '?',
                          style: TextStyle(fontSize: 10, color: context.tokens.textPrimary, fontWeight: FontWeight.bold),
                        )
                      : null,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      collection.username.isNotEmpty ? collection.username : (s.user),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: context.tokens.textPrimary, fontWeight: FontWeight.w500),
                    ),
                  ),
                  Icon(Icons.menu_book_rounded, size: 12, color: context.tokens.textSecondary),
                  const SizedBox(width: 4),
                  Text(
                    '${collection.itemsCount}',
                    style: TextStyle(fontSize: 11, color: context.tokens.textSecondary),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // Title
              Text(
                collection.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: context.tokens.textStrong,
                  height: 1.25,
                ),
              ),

              if (collection.description.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  collection.description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: context.tokens.textSecondary,
                    height: 1.3,
                  ),
                ),
              ],

              const Spacer(),

              // Bottom Stats Row
              Row(
                children: [
                  Icon(Icons.visibility_rounded, size: 12, color: context.tokens.textSecondary),
                  const SizedBox(width: 4),
                  Text(
                    '${collection.views}',
                    style: TextStyle(fontSize: 11, color: context.tokens.textSecondary),
                  ),
                  const SizedBox(width: 12),
                  Icon(Icons.thumb_up_alt_rounded, size: 12, color: context.tokens.textSecondary),
                  const SizedBox(width: 4),
                  Text(
                    '${collection.votesUp}',
                    style: TextStyle(fontSize: 11, color: context.tokens.textSecondary),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: context.tokens.accent.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      s.view,
                      style: TextStyle(fontSize: 10, color: context.tokens.textPrimary, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }
}
