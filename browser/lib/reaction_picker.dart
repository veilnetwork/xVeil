import 'language.dart';
import 'package:flutter/material.dart';
import 'reaction_value.dart';

const emojiStyle = TextStyle(fontFamily: 'NotoEmoji', fontSize: 20);

Future<String?> pickReaction(
  BuildContext context,
  String current, {
  ValueChanged<bool>? onPublic,
  bool alreadyPublic = false,
}) {
  var publish = alreadyPublic;
  return showModalBottomSheet<String>(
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
            if (alreadyPublic)
              ListTile(
                leading: Icon(Icons.public),
                title: Text(ui('Публичная реакция', 'Public reaction')),
                subtitle: Text(
                  ui(
                    'Изменение увидят все. Чтобы выбрать закрытую реакцию, сначала уберите публичную.',
                    'Everyone will see the change. Remove your public reaction before choosing a private one.',
                  ),
                ),
              )
            else if (onPublic != null)
              StatefulBuilder(
                builder: (context, update) => SwitchListTile(
                  title: Text(ui('Публичная реакция', 'Public reaction')),
                  subtitle: Text(
                    publish
                        ? ui(
                            'Эмодзи и ваш ID будут видны за пределами сообщества.',
                            'Your emoji and ID will be visible outside the community.',
                          )
                        : ui(
                            'Только для участников сообщества.',
                            'Community members only.',
                          ),
                  ),
                  value: publish,
                  onChanged: (v) {
                    update(() => publish = v);
                    onPublic(v);
                  },
                ),
              ),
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
              decoration: InputDecoration(
                labelText: ui('Другой эмодзи', 'Other emoji'),
                hintText: ui(
                  'Введите эмодзи и нажмите Enter',
                  'Enter an emoji and press Enter',
                ),
              ),
              autovalidateMode: AutovalidateMode.onUserInteraction,
              validator: (value) =>
                  value == null || value.isEmpty || validReactionEmoji(value)
                  ? null
                  : ui('Введите один эмодзи', 'Enter one emoji'),
              onFieldSubmitted: (value) {
                if (validReactionEmoji(value)) {
                  Navigator.pop(context, current == value ? '' : value);
                }
              },
            ),
            if (current.isNotEmpty)
              TextButton(
                onPressed: () => Navigator.pop(context, ''),
                child: Text(ui('Убрать реакцию', 'Remove reaction')),
              ),
          ],
        ),
      ),
    ),
  );
}
