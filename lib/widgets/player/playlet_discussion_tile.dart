import 'package:flutter/material.dart';

import '../comment_images.dart';
import '../home/home_design.dart';
import '../../theme/md3.dart';

/// 剧评与回复共用官方的头像、昵称、正文和计数布局；账号写操作不在本页提供。
class PlayletDiscussionTile extends StatelessWidget {
  const PlayletDiscussionTile({
    super.key,
    required this.text,
    this.imageUrls = const [],
    required this.userName,
    required this.userAvatar,
    required this.published,
    required this.diggCount,
    this.replyCount,
    this.onReplies,
    this.highlighted = false,
  });

  final String text;
  final List<String> imageUrls;
  final String userName;
  final String userAvatar;
  final String published;
  final int diggCount;
  final int? replyCount;
  final VoidCallback? onReplies;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final palette = HomePalette.of(context);
    return Container(
      color: highlighted
          ? Theme.of(context)
              .colorScheme
              .primary
              .withValues(alpha: Md3State.hover)
          : null,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 16,
            backgroundColor: palette.dark
                ? palette.soft
                : Theme.of(context).colorScheme.surfaceContainerHighest,
            foregroundImage: userAvatar.isEmpty
                ? null
                : NetworkImage(userAvatar),
            child: userAvatar.isEmpty
                ? Text(userName.isEmpty ? '?' : userName.characters.first)
                : null,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  userName.isEmpty ? '익명 사용자' : userName,
                  style: Theme.of(context)
                      .textTheme
                      .bodySmall
                      ?.copyWith(color: palette.muted),
                ),
                const SizedBox(height: 4),
                if (text.isNotEmpty)
                  Text(
                    text,
                    style: Theme.of(context)
                        .textTheme
                        .bodyLarge
                        ?.copyWith(color: palette.ink),
                  ),
                if (imageUrls.isNotEmpty) ...[
                  if (text.isNotEmpty) const SizedBox(height: 8),
                  CommentImages(imageUrls: imageUrls),
                ],
                const SizedBox(height: 6),
                Wrap(
                  spacing: 16,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (published.isNotEmpty)
                      Text(
                        published,
                        style: Theme.of(context)
                            .textTheme
                            .labelSmall
                            ?.copyWith(color: palette.muted),
                      ),
                    Semantics(
                      label: '좋아요 $diggCount개',
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.thumb_up_alt_outlined,
                            size: 14,
                            color: palette.muted,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '$diggCount',
                            style: Theme.of(context)
                                .textTheme
                                .labelSmall
                                ?.copyWith(color: palette.muted),
                          ),
                        ],
                      ),
                    ),
                    if (replyCount != null)
                      TextButton(
                        onPressed: onReplies,
                        style: TextButton.styleFrom(
                          foregroundColor: palette.muted,
                          minimumSize: const Size(48, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                        ),
                        child: Text(
                          '답글 $replyCount개',
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
