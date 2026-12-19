import 'package:flutter/material.dart';
import 'reaction_value.dart';

const emojiStyle = TextStyle(fontFamily: 'NotoEmoji', fontSize: 20);

Future<String?> pickReaction(BuildContext context, String current) =>
    showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          20,
          20,
          20 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Wrap(
                children: [
                  for (final value in [
                    '👍',
                    '❤️',
                    '😂',
                    '🔥',
                    '👏',
                    '😢',
                    '😮',
                    '👎',
                  ])
                    IconButton(
                      isSelected: current == value,
                      onPressed: () =>
                          Navigator.pop(context, current == value ? '' : value),
                      icon: Text(value, style: emojiStyle),
                    ),
                ],
              ),
              TextFormField(
                style: const TextStyle(fontFamilyFallback: ['NotoEmoji']),
                maxLength: 1,
                decoration: const InputDecoration(
                  labelText: 'Другой эмодзи',
                  hintText: 'Введите эмодзи и нажмите Enter',
                ),
                autovalidateMode: AutovalidateMode.onUserInteraction,
                validator: (value) =>
                    value == null || value.isEmpty || validReactionEmoji(value)
                    ? null
                    : 'Введите один эмодзи',
                onFieldSubmitted: (value) {
                  if (validReactionEmoji(value)) {
                    Navigator.pop(context, current == value ? '' : value);
                  }
                },
              ),
              if (current.isNotEmpty)
                TextButton(
                  onPressed: () => Navigator.pop(context, ''),
                  child: const Text('Убрать реакцию'),
                ),
            ],
          ),
        ),
      ),
    );
