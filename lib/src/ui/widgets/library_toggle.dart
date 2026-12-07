import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

import '../../chat/chat_session.dart';
import '../../services.dart';
import '../aithra_type.dart';

/// "Search my library" above the message box: whether this chat's replies
/// also search the user's library folders. Hidden until a folder is added.
class LibraryToggle extends StatelessWidget {
  const LibraryToggle({required this.session, super.key});

  final ChatSession session;

  @override
  Widget build(BuildContext context) {
    final library = context.services.library;
    return ListenableBuilder(
      listenable: Listenable.merge([library, session]),
      builder: (context, _) {
        if (library.folderCount == 0) return const SizedBox.shrink();
        final c = SuiteColors.of(context);
        final on = session.searchLibrary;
        return Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(
              left: AppSpacing.xs,
              bottom: AppSpacing.xs,
            ),
            child: FilterChip(
              avatar: Icon(
                Icons.folder_outlined,
                size: 16,
                color: on ? c.accent : c.textTertiary,
              ),
              label: Text(
                'Search my library',
                style: AithraType.caption.copyWith(
                  color: on ? c.accent : c.textSecondary,
                ),
              ),
              selected: on,
              showCheckmark: false,
              visualDensity: VisualDensity.compact,
              onSelected: session.busy ? null : session.setSearchLibrary,
            ),
          ),
        );
      },
    );
  }
}
