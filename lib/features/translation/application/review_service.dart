import '../infrastructure/epub/translation_consistency_checker.dart';

export '../infrastructure/translation_review_store.dart'
    show ReviewChoicesSaveException, TranslationReviewStore;

String extractReviewParagraphText(String markup) =>
    TranslationConsistencyChecker.text(markup);
