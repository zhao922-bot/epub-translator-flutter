import 'package:flutter/material.dart';

import '../../../../shared/localization/app_strings.dart';
import '../../../../shared/localization/review_strings.dart';
import '../../application/review_service.dart';
import '../../../../shared/localization/review_action_strings.dart';

class ReviewTextDialog extends StatefulWidget {
  const ReviewTextDialog({
    super.key,
    required this.initialText,
    required this.strings,
    required this.title,
    required this.saveLabel,
    required this.maxLines,
    this.preview,
    this.onAdvance,
  });

  final String initialText, title, saveLabel;
  final AppStrings strings;
  final int maxLines;
  final Widget? preview;
  final VoidCallback? onAdvance;

  @override
  State<ReviewTextDialog> createState() => _ReviewTextDialogState();
}

class _ReviewTextDialogState extends State<ReviewTextDialog> {
  late final _controller = TextEditingController(text: widget.initialText);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save({bool advance = false}) {
    if (_controller.text.trim().isEmpty) return;
    if (advance) widget.onAdvance?.call();
    Navigator.pop(context, _controller.text);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.title),
    content: SizedBox(
      width: 600,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?widget.preview,
          TextField(
            controller: _controller,
            minLines: 4,
            maxLines: widget.maxLines,
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(widget.strings.dialogCancel),
      ),
      TextButton(onPressed: _save, child: Text(widget.saveLabel)),
      if (widget.onAdvance != null)
        _saveAndNext(widget.strings, () => _save(advance: true)),
    ],
  );
}

Widget _saveAndNext(AppStrings strings, VoidCallback save) => FilledButton(
  onPressed: save,
  child: Text(ReviewActionStrings(strings.isChinese).saveNext),
);

class ReviewReplaceDialog extends StatefulWidget {
  const ReviewReplaceDialog({
    super.key,
    required this.markup,
    required this.strings,
    this.preview,
    this.onAdvance,
  });

  final Widget? preview;
  final VoidCallback? onAdvance;
  final String markup;
  final AppStrings strings;

  @override
  State<ReviewReplaceDialog> createState() => _ReviewReplaceDialogState();
}

class _ReviewReplaceDialogState extends State<ReviewReplaceDialog> {
  final _before = TextEditingController();
  final _after = TextEditingController();
  bool _replacementRejected = false;

  @override
  void dispose() {
    _before.dispose();
    _after.dispose();
    super.dispose();
  }

  void _save({bool advance = false}) {
    try {
      final changed = TranslationReviewStore.replaceText(
        widget.markup,
        _before.text,
        _after.text,
      );
      if (advance) widget.onAdvance?.call();
      Navigator.pop(context, changed);
    } on FormatException {
      setState(() => _replacementRejected = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = widget.strings;
    return AlertDialog(
      scrollable: true,
      title: Text(strings.manualReviewReplaceTitle),
      content: SizedBox(
        width: 600,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ?widget.preview,
            Text(strings.manualReviewReplaceHelp),
            TextField(
              controller: _before,
              minLines: 1,
              maxLines: 4,
              decoration: InputDecoration(
                labelText: strings.manualReviewFindText,
              ),
            ),
            TextField(
              controller: _after,
              minLines: 1,
              maxLines: 4,
              decoration: InputDecoration(
                labelText: strings.manualReviewReplaceWith,
              ),
            ),
            if (_replacementRejected)
              Text(
                strings.manualReviewReplaceFailed,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.dialogCancel),
        ),
        TextButton(onPressed: _save, child: Text(strings.manualReviewSave)),
        if (widget.onAdvance != null)
          _saveAndNext(strings, () => _save(advance: true)),
      ],
    );
  }
}
