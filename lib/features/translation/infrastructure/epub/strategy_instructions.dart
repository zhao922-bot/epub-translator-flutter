part of 'epub_chapter_translator.dart';

extension _StrategyInstructions on _EpubTranslationStrategy {
  String _styleProfileInstruction({
    required TranslationConfig config,
    TranslationStyleProfile? styleProfile,
    bool confirmed = false,
  }) {
    if (!config.styleProfileEnabled) {
      return '';
    }
    final TranslationStyleProfile? profile = styleProfile;
    if (profile == null || profile.isEmpty) {
      return '';
    }
    if (confirmed) {
      return profile.toConfirmedPromptInstruction(
        targetLanguage: config.targetLanguage,
      );
    }
    return profile.toPromptInstruction(targetLanguage: config.targetLanguage);
  }

  /// Combined style-related system-prompt fragment: style profile,
  /// terminology gloss, and second-person rule.
  ///
  /// Normalizes the target language once and reuses the result (C-30):
  /// previously the terminology and second-person builders below each
  /// normalized [config.targetLanguage] independently on every batch,
  /// repeating identical regex work for an identical input.
  String _styleInstructionFragment({
    required TranslationConfig config,
    TranslationStyleProfile? styleProfile,
    bool confirmed = false,
  }) {
    final String normalizedTargetLanguage =
        EpubChapterTranslator.normalizeTargetLanguage(config.targetLanguage);
    return '${_styleProfileInstruction(config: config, styleProfile: styleProfile, confirmed: confirmed)}'
        '${_terminologyGlossInstruction(config: config, normalizedTargetLanguage: normalizedTargetLanguage)}'
        '${_chineseSecondPersonInstruction(config: config, normalizedTargetLanguage: normalizedTargetLanguage)}';
  }

  /// Terminology gloss rule that applies to every translation path.
  ///
  /// For CJK targets (mainly Chinese), a term that is hard to transliterate and
  /// carries real historical/technical meaning (for example "assarting") should
  /// be translated and, on its FIRST occurrence in the book, kept in the
  /// original language inside full-width parentheses as a gloss. Later
  /// occurrences use only the translated form. This helps preserve semantic
  /// precision without leaving bare source-language tokens flagged by the
  /// residual-quality check.
  String _terminologyGlossInstruction({
    required TranslationConfig config,
    String? normalizedTargetLanguage,
  }) {
    // CJK membership is tested against the already-normalized language when
    // the caller provides it (see [_styleInstructionFragment], C-30);
    // standalone callers fall back to normalizing here. The set mirrors
    // EpubChapterTranslator._isCjkTargetLanguage.
    final String normalized =
        normalizedTargetLanguage ??
        EpubChapterTranslator.normalizeTargetLanguage(config.targetLanguage);
    if (normalized != 'zh' && normalized != 'ja' && normalized != 'ko') {
      return '';
    }
    return ' For a term that is hard to transliterate and carries real '
        'historical or technical meaning (for example "assarting" meaning '
        '"clearing forest land"), translate it into ${config.targetLanguage} '
        'and, on its first occurrence in the book, keep the original term '
        'inside full-width parentheses as a gloss, for example '
        '伐林开垦（assarting） (translated term followed by original term). On later occurrences use only the translated '
        'form without parentheses. Keep the gloss term inside the same inline '
        'text run and exact same element as the translated term would occupy.';
  }

  /// Second-person formality rule for Chinese targets, applied to every
  /// translation path like the terminology gloss rule.
  ///
  /// Second-person formality is a pragmatic judgment, not a fixed rule:
  /// 按关系选 您/你 — the model chooses between 您 (formal) and 你
  /// (informal) from the speaker/addressee relationship visible in
  /// context, rather than defaulting to 您 throughout. Prompt-level only:
  /// a model can still deviate, but in practice the explicit instruction
  /// holds. (质量-#56: the old comment wrongly said published translations
  /// conventionally use 您 throughout, contradicting this rule.)
  String _chineseSecondPersonInstruction({
    required TranslationConfig config,
    String? normalizedTargetLanguage,
  }) {
    // Reuses the caller's normalized value when provided (C-30); standalone
    // callers fall back to normalizing here.
    final String normalized =
        normalizedTargetLanguage ??
        EpubChapterTranslator.normalizeTargetLanguage(config.targetLanguage);
    if (normalized != 'zh') {
      return '';
    }
    // Second-person formality is a pragmatic judgment, not a fixed rule: the
    // model chooses between 您 and 你 from the speaker/addressee relationship
    // visible in context. Prompt-level only; consistency for the same speaker
    // pair across batches is best-effort.
    return ' When the target language is Chinese, choose between 您 (formal) '
        'and 你 (informal) for the second person based on the relationship '
        'between speaker and addressee: use 您 for strangers, business or '
        'service interactions, and respectful address; use 你 for family, '
        'close friends, lovers, children, and the narrator\'s intimate asides '
        'to the reader (for example, "you see" as a discourse marker becomes '
        '你看, not 您看). Once chosen for a given pair of speakers, keep it '
        'consistent throughout the book.';
  }

  /// Universal (not language-gated): render meaning, not words. Idioms,
  /// metaphors, and figurative expressions must be translated by their
  /// intended meaning in natural target-language phrasing, never word for
  /// word. Prompt-level only; the model can still produce translationese.
  String _idiomaticTranslationInstruction() {
    return ' Translate meaning, not words: render idioms, metaphors, and '
        'figurative expressions by their intended meaning in natural, '
        'idiomatic target-language phrasing. Never translate them word for '
        'word or calque source-language metaphors literally. '
        'Before returning, compare each clause with the source for factual fidelity: '
        'preserve literal alphabet letters and initials when they represent a written label or abbreviation, not their phonetic spelling. '
        'Distinguish an occurrence count from a day or sequence ordinal; keep each ordinal and its event in the original order. '
        'Do not invent an extra physical action, observation, intention, geographic direction, or a stronger result to make prose vivid. '
        'Resolve occupations, official titles and ambiguous word senses from the person and situation established in the source context, not just the most common dictionary sense. '
        'A discourse or motion particle is not automatically a compass direction; require explicit geographic evidence. '
        'Preserve ambiguity where context is insufficient. Reuse established translations for every recurring named entity, including secondary characters and shortened forms. '
        'For an unqualified kinship term such as cousin, preserve the source’s unspecified side and age order; in Chinese use one neutral form such as 表亲 with the established name, and do not alternate to 堂兄、表哥 or 表姐 without explicit source evidence. '
        'If the source explicitly names a person, preserve that name rather than replacing it with an anonymous pronoun. '
        'Track each pronoun to its referent, preserving singular/plural and who is absent, present or acting. '
        'Preserve the scope of every negation, comparison, qualifier and evaluative clause; nested negatives must not reverse the claim. '
        'An attempt, movement toward a goal or participation is not a successful outcome unless the source states success; check the next sentence before asserting a result. '
        'Interpret domain roles and rule-following expressions in their surrounding situation. '
        'Read consecutive text nodes as one sentence before translating. Allocate each meaning once across inline tags; do not duplicate an adverb, time abbreviation or punctuation already rendered in a neighboring node. '
        'When target syntax differs from English, reorder clauses rather than copying English order. Convert abstract-noun comparisons, long relative clauses and prepositional metaphors into natural target-language clauses without changing facts, modality or emphasis. '
        'Keep the markup and emphasis, and do not leave ordinary source-language words between translated words. '
        'Perform this fidelity check silently; return only the requested translation format.';
  }
}
