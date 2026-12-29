part of 'translation_dashboard_controller.dart';

extension _DashboardStyleProfile on TranslationDashboardController {
  Future<void> _generateStyleProfile() async {
    if (!await _waitForSettingsReady()) {
      return;
    }
    if (!_snapshot.config.styleProfileEnabled) {
      _snapshot = _snapshot.copyWith(
        styleProfile: TranslationStyleProfile.empty,
        styleProfileConfirmed: true,
        isGeneratingStyleProfile: false,
        logs: <String>[..._snapshot.logs, _s.logStyleProfileDisabled],
      );
      return;
    }
    if (_snapshot.inspectedChapters.isEmpty) {
      _snapshot = _snapshot.copyWith(
        logs: <String>[..._snapshot.logs, _s.logInspectBeforeStyleProfile],
      );
      return;
    }
    if (_snapshot.isRunActive && !_snapshot.isGeneratingStyleProfile) {
      _snapshot = _snapshot.copyWith(
        logs: <String>[..._snapshot.logs, _s.logRunAlreadyActiveGeneric],
      );
      return;
    }

    _cancelRequested = false;
    _runApiKey = _snapshot.config.apiKey;
    // Do NOT clear _styleFieldsEditedDuringGeneration here: edits made during
    // a previous generation that was cancelled/failed are still live in
    // _snapshot.styleProfile and must survive into the next generation's merge.
    // The set is cleared after a successful merge, and at every wholesale
    // profile reset (new input path, new inspection, retry).
    _snapshot = _snapshot.copyWith(
      isGeneratingStyleProfile: true,
      styleProfileConfirmed: false,
      actionableError: null,
      logs: <String>[..._snapshot.logs, _s.logGeneratingStyleProfile],
    );

    try {
      final TranslationStyleProfile profile = await _engine
          .generateStyleProfile(
            initialJob: _snapshot.job,
            config: _snapshot.config,
            chapters: _snapshot.inspectedChapters,
            isCancelled: () => _cancelRequested,
          );
      if (!mounted) return;
      if (_cancelRequested) {
        _snapshot = _snapshot.copyWith(isGeneratingStyleProfile: false);
        return;
      }
      final paused = _snapshot.job;
      if (paused?.isBudgetPaused == true &&
          paused!.phase == TranslationJobPhase.inspection) {
        final resumed = _resumeInspectionPausedJob(
          paused,
          maxBookTokens: _snapshot.config.maxBookTokens,
        );
        _snapshot = _snapshot.copyWith(
          job: resumed,
          jobHistory: _jobHistoryWith(resumed),
        );
      }
      if (profile.isEmpty) {
        // In single-book mode an empty profile means generic style: auto-confirm it
        // (restores the pre-v1.6.7 semantics). The v1.6.7 "empty sampling
        // must not overwrite" fix is unaffected because this early-return
        // never merges anything into _snapshot.styleProfile. A cancelled
        // generation never reaches this branch (checked above).
        _snapshot = _snapshot.copyWith(
          isGeneratingStyleProfile: false,
          // A queue always waits for a decision before starting paid text.
          styleProfileConfirmed: BatchBudget.current == null,
          logs: <String>[..._snapshot.logs, _s.logStyleProfileEmpty],
        );
        return;
      }
      // The user may have hand-edited fields while the generation was in
      // flight (the card stays editable). Keep those edits: take the
      // generated profile as the base and overlay the user-touched fields
      // from the pre-completion profile, which holds the live edits.
      final TranslationStyleProfile userEdited = _snapshot.styleProfile;
      final Set<String> edited = _styleFieldsEditedDuringGeneration;
      final TranslationStyleProfile merged = edited.isEmpty
          ? profile
          : profile.copyWith(
              primaryGenre: edited.contains('primaryGenre')
                  ? userEdited.primaryGenre
                  : null,
              secondaryGenres: edited.contains('secondaryGenres')
                  ? userEdited.secondaryGenres
                  : null,
              tone: edited.contains('tone') ? userEdited.tone : null,
              sentenceStyle: edited.contains('sentenceStyle')
                  ? userEdited.sentenceStyle
                  : null,
              translationConstraints: edited.contains('translationConstraints')
                  ? userEdited.translationConstraints
                  : null,
              avoid: edited.contains('avoid') ? userEdited.avoid : null,
              confidence: edited.contains('confidence')
                  ? userEdited.confidence
                  : null,
            );
      _styleFieldsEditedDuringGeneration.clear();
      _snapshot = _snapshot.copyWith(
        styleProfile: merged,
        styleProfileConfirmed: false,
        isGeneratingStyleProfile: false,
        logs: <String>[
          ..._snapshot.logs,
          merged.isEmpty
              ? _s.logStyleProfileEmpty
              : _s.logStyleProfileReady(merged.summaryLabel),
        ],
      );
    } catch (error) {
      if (!mounted) return;
      if (error is TranslationCancelledException ||
          (error is DioException && error.type == DioExceptionType.cancel)) {
        _snapshot = _snapshot.copyWith(isGeneratingStyleProfile: false);
        return;
      }
      final job = _snapshot.job;
      if (error is TranslationBudgetPausedException && job != null) {
        final paused = job.hasExportableEpub
            ? job.copyWith(
                id: _newJobId(),
                status: TranslationJobStatus.budgetPaused,
                phase: TranslationJobPhase.inspection,
                outputPath: '',
                qualityReportPath: null,
                progress: 0,
                completedFiles: 0,
                completedBlocks: 0,
                elapsedMilliseconds: 0,
                degradedBlockCount: 0,
                warningBlockCount: 0,
                apiDegradedBlocks: 0,
                reviewSuggestionCount: 0,
                consistencyWarningCount: 0,
                unreviewedBlockCount: 0,
                apiUsage: error.apiUsage,
                currentChapter: null,
                currentBlock: null,
                errorMessage: null,
                selectedChapterPaths: [
                  for (final chapter in _snapshot.inspectedChapters)
                    if (chapter.includeInTranslation) chapter.path,
                ],
              )
            : job.copyWith(
                status: TranslationJobStatus.budgetPaused,
                phase: TranslationJobPhase.inspection,
                outputPath: '',
                apiUsage: error.apiUsage,
                currentChapter: null,
                currentBlock: null,
                errorMessage: null,
                selectedChapterPaths: [
                  for (final chapter in _snapshot.inspectedChapters)
                    if (chapter.includeInTranslation) chapter.path,
                ],
              );
        _snapshot = _snapshot.copyWith(
          job: paused,
          jobHistory: _jobHistoryWith(paused),
          runEstimate: _buildEstimate(job: paused),
          isGeneratingStyleProfile: false,
          logs: [..._snapshot.logs, _s.budgetPaused],
        );
        return;
      }
      final String safeError = _safeErrorText(error);
      AppLogger.error(
        'Style profile generation failed',
        tag: 'dashboard',
        error: safeError,
      );
      _snapshot = _snapshot.copyWith(
        isGeneratingStyleProfile: false,
        styleProfileConfirmed: false,
        logs: <String>[..._snapshot.logs, _s.logStyleProfileFailed(safeError)],
      );
    }
  }

  void _updateStyleProfileImpl(TranslationStyleProfile profile) {
    if (_snapshot.isRunActive && !_snapshot.isGeneratingStyleProfile) {
      return;
    }
    // A whole-profile replacement during generation is a manual edit too:
    // mark every field so the in-flight generation result cannot clobber it
    // on completion (see _generateStyleProfile).
    if (_snapshot.isGeneratingStyleProfile) {
      _styleFieldsEditedDuringGeneration.addAll(const <String>{
        'primaryGenre',
        'secondaryGenres',
        'tone',
        'sentenceStyle',
        'translationConstraints',
        'avoid',
        'confidence',
      });
    }
    _snapshot = _snapshot.copyWith(
      styleProfile: profile,
      styleProfileConfirmed: false,
    );
  }

  void _setStyleProfileFieldImpl({
    String? primaryGenre,
    String? secondaryGenresCsv,
    String? tone,
    String? sentenceStyle,
    String? constraintsText,
    String? avoidText,
    TranslationStyleConfidence? confidence,
  }) {
    if (_snapshot.isRunActive && !_snapshot.isGeneratingStyleProfile) {
      return;
    }
    // Manual edits are allowed while a generation is in flight; remember
    // which fields were touched so the generation result doesn't silently
    // discard them on completion (see _generateStyleProfile).
    if (_snapshot.isGeneratingStyleProfile) {
      if (primaryGenre != null) {
        _styleFieldsEditedDuringGeneration.add('primaryGenre');
      }
      if (secondaryGenresCsv != null) {
        _styleFieldsEditedDuringGeneration.add('secondaryGenres');
      }
      if (tone != null) _styleFieldsEditedDuringGeneration.add('tone');
      if (sentenceStyle != null) {
        _styleFieldsEditedDuringGeneration.add('sentenceStyle');
      }
      if (constraintsText != null) {
        _styleFieldsEditedDuringGeneration.add('translationConstraints');
      }
      if (avoidText != null) _styleFieldsEditedDuringGeneration.add('avoid');
      if (confidence != null) {
        _styleFieldsEditedDuringGeneration.add('confidence');
      }
    }
    final TranslationStyleProfile current = _snapshot.styleProfile;
    final List<String> secondary = secondaryGenresCsv == null
        ? current.secondaryGenres
        : secondaryGenresCsv
              .split(RegExp(r'[,;\n]'))
              .map((String part) => part.trim())
              .where((String part) => part.isNotEmpty)
              .toList(growable: false);
    final List<String> constraints = constraintsText == null
        ? current.translationConstraints
        : constraintsText
              .split('\n')
              .map((String part) => part.trim())
              .where((String part) => part.isNotEmpty)
              .toList(growable: false);
    final List<String> avoid = avoidText == null
        ? current.avoid
        : avoidText
              .split('\n')
              .map((String part) => part.trim())
              .where((String part) => part.isNotEmpty)
              .toList(growable: false);
    _snapshot = _snapshot.copyWith(
      styleProfile: current.copyWith(
        primaryGenre: primaryGenre,
        secondaryGenres: secondary,
        tone: tone,
        sentenceStyle: sentenceStyle,
        translationConstraints: constraints,
        avoid: avoid,
        confidence: confidence,
      ),
      styleProfileConfirmed: false,
    );
  }

  void _confirmStyleProfileImpl() {
    if (_snapshot.isRunActive && !_snapshot.isGeneratingStyleProfile) {
      return;
    }
    final TranslationJob? paused = _snapshot.job;
    final TranslationJob? resumedJob =
        paused != null &&
            paused.isBudgetPaused &&
            paused.phase == TranslationJobPhase.inspection
        ? _resumeInspectionPausedJob(
            paused,
            maxBookTokens: _snapshot.config.maxBookTokens,
          )
        : null;
    if (!_snapshot.config.styleProfileEnabled) {
      _snapshot = _snapshot.copyWith(
        styleProfileConfirmed: true,
        job: resumedJob ?? _snapshot.job,
        jobHistory: resumedJob != null
            ? _jobHistoryWith(resumedJob)
            : _snapshot.jobHistory,
        runEstimate: resumedJob != null
            ? _buildEstimate(job: resumedJob)
            : _snapshot.runEstimate,
      );
      return;
    }
    // Empty profile is allowed: it means use generic translation style.
    final String label = _snapshot.styleProfile.isEmpty
        ? (_snapshot.config.uiLanguage == UiLanguage.chinese
              ? '通用风格'
              : 'generic style')
        : _snapshot.styleProfile.summaryLabel;
    _snapshot = _snapshot.copyWith(
      styleProfileConfirmed: true,
      job: resumedJob ?? _snapshot.job,
      jobHistory: resumedJob != null
          ? _jobHistoryWith(resumedJob)
          : _snapshot.jobHistory,
      runEstimate: resumedJob != null
          ? _buildEstimate(job: resumedJob)
          : _snapshot.runEstimate,
      logs: <String>[..._snapshot.logs, _s.logStyleProfileConfirmed(label)],
    );
  }

  void _clearStyleProfileConfirmationImpl() {
    if (_snapshot.isRunActive && !_snapshot.isGeneratingStyleProfile) {
      return;
    }
    _snapshot = _snapshot.copyWith(styleProfileConfirmed: false);
  }
}
