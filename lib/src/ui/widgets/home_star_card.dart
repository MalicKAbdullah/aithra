import 'package:core_star/core_star.dart';
import 'package:core_theme/core_theme.dart';
import 'package:flutter/material.dart';

import '../../assistant.dart';
import '../../chat/chat_session.dart';
import '../../updates.dart';

/// The star card over a new chat, once Aithra can answer and nothing else on
/// the screen asks for attention. A chat that has begun is never covered.
class HomeStarCard extends StatelessWidget {
  const HomeStarCard({
    required this.prompt,
    required this.session,
    required this.assistant,
    required this.updates,
    super.key,
  });

  final StarPrompt prompt;
  final ChatSession session;
  final Assistant assistant;
  final UpdateWatcher updates;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([session, assistant, updates]),
    builder: (context, _) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.gutter),
      child: StarCard(
        prompt: prompt,
        ready:
            session.conversation == null &&
            !session.busy &&
            assistant.activeModel != null &&
            assistant.calibrating == null &&
            updates.settled &&
            updates.offered == null,
      ),
    ),
  );
}
