import '../../../../shared/localization/app_strings.dart';
import '../../../translation/domain/models/translation_config.dart';
import '../../application/reasoning_probe.dart';
import '../../infrastructure/reasoning_probe_client.dart';
import 'settings_copy.dart';

extension ReasoningProbeCopy on AppStrings {
  String get probeTitle => isChinese ? '思考能力检测' : 'Check reasoning controls';

  String probeStatus(ProbeStatus value) => switch (value) {
    ProbeStatus.verified => isChinese ? '已验证' : 'Verified',
    ProbeStatus.rejected => isChinese ? '参数被拒绝' : 'Parameter rejected',
    ProbeStatus.suspected => isChinese ? '疑似未生效' : 'Possibly ineffective',
    ProbeStatus.unknown => isChinese ? '无法判断' : 'Inconclusive',
  };

  String probeChoice(ProbeChoice choice) {
    if (choice.off) return isChinese ? '关闭' : 'Off';
    if (choice.field == null) return isChinese ? '服务商默认' : 'Provider default';
    if (choice.field!.isBudget) {
      return isChinese ? '预算 ${choice.value}' : 'Budget ${choice.value}';
    }
    if (choice.value == 'enabled') return isChinese ? '开启' : 'On';
    for (final effort in ModelReasoningEffort.wireValues) {
      if (effort.name == choice.value) {
        return reasoningEffortLabel(effort).split('（').first;
      }
    }
    return choice.value;
  }

  String probeDialect(ProbeDialect trial) => switch (trial) {
    ProbeDialect.deepSeek => 'thinking.type + reasoning_effort',
    ProbeDialect.enableWithEffort => 'enable_thinking + reasoning_effort',
    ProbeDialect.thinking => 'thinking.type',
    ProbeDialect.enableThinking => 'enable_thinking',
    ProbeDialect.effort => 'reasoning_effort',
    ProbeDialect.routerEffort => 'reasoning.effort',
    ProbeDialect.routerEnabled => 'reasoning.enabled',
    ProbeDialect.thinkingBudget => 'thinking_budget',
    ProbeDialect.routerBudget => 'reasoning.max_tokens',
  };

  String get probeUnlisted => isChinese
      ? '此接口未声明思考能力。请选择要试的参数，只用于本次检测，不会修改翻译设置。'
      : 'This endpoint did not specify its controls. Select fields to test for this check only. Translation settings stay unchanged.';
  String get probeLocked => isChinese
      ? '此模型没有已知的可调项，无法进行对照检测。可重新获取模型以更新档位。没有发送请求。'
      : 'No adjustable settings are known for this model. Refresh the model list to update available levels. No requests sent.';

  String probeInputProblem(ProbeInputProblem problem) => switch (problem) {
    ProbeInputProblem.address =>
      isChinese ? '请先检查接口地址。' : 'Check your API endpoint first.',
    ProbeInputProblem.key =>
      isChinese
          ? '请先填写该接口的 API 密钥。'
          : 'Enter an API key for this endpoint first.',
    ProbeInputProblem.model =>
      isChinese ? '请先填写或选择模型。' : 'Enter or select a model first.',
    ProbeInputProblem.proxy =>
      isChinese ? '请先检查代理设置。' : 'Check your proxy settings first.',
  };

  String probeCost(int count) => isChinese
      ? '本次检测可能产生费用。最多 $count 次真实请求，每次输出上限设为 ${ProbePlan.outputLimit} Token。实际费用以服务商为准。'
      : 'Up to $count real requests with an output limit of ${ProbePlan.outputLimit} tokens each. Requests may incur charges at your provider’s rates.';

  String get probeDescription => isChinese
      ? '用相同的两道短题比较各项设置，不发送书籍或术语表。如果服务商不报告推理用量，结果为“无法判断”。'
      : 'Each setting gets the same two short questions. No book or glossary is sent. Without reported reasoning usage the result is inconclusive.';

  String get probeStale => isChinese
      ? '接口、凭据或运行状态已变化。已停止检测，请重新打开。'
      : 'The connection, credentials or run state changed. The check stopped. Reopen to continue.';

  String probeFailure(ProbeRow row) {
    final error = row.samples.lastOrNull;
    final code = error?.httpStatus;
    final prefix = code != null && code >= 300 ? 'HTTP $code · ' : '';
    final message = switch (error?.issue) {
      ProbeIssue.missingUsage =>
        isChinese ? '服务商未返回推理用量。' : 'No reasoning token count was reported.',
      ProbeIssue.inconsistentUsage =>
        isChinese ? '用量数据或实际响应模型不一致。' : 'Inconsistent usage or serving model.',
      ProbeIssue.truncated =>
        isChinese
            ? '回答被截断或达到上限。'
            : 'The answer was truncated or reached the limit.',
      ProbeIssue.rejected =>
        isChinese
            ? '服务端明确拒绝了本组思考参数。'
            : 'The server rejected a reasoning parameter in this setting.',
      ProbeIssue.access =>
        isChinese ? '请检查密钥、访问权限或代理。' : 'Check the API key, access or proxy.',
      ProbeIssue.rateLimit =>
        isChinese ? '额度不足或请求受限。' : 'Quota or rate limit reached.',
      ProbeIssue.timeout =>
        isChinese ? '请求超时，已停止。' : 'The request timed out. Check stopped.',
      ProbeIssue.network =>
        isChinese ? '网络异常，已停止。' : 'Network failure. Check stopped.',
      ProbeIssue.http =>
        isChinese
            ? '请求失败，无法确认是否与思考参数有关。'
            : 'The request failed for an unconfirmed reason.',
      ProbeIssue.invalidResponse =>
        isChinese ? '没有收到完整、有效的回答。' : 'No complete, valid answer was received.',
      null =>
        row.samples.isEmpty
            ? (isChinese ? '未发送。' : 'Not sent.')
            : (isChinese ? '缺少第二轮对照数据。' : 'Missing the second comparison.'),
    };
    return '$prefix$message';
  }

  String probeExplanation(ProbeCheck check) => switch (check.reason) {
    ProbeReason.offClean =>
      isChinese
          ? '关闭后两次均为 0，对照组两次均有推理用量。'
          : 'Both off samples reported zero, with positive counts in both control samples.',
    ProbeReason.offUsed =>
      isChinese
          ? '关闭后仍报告推理 Token。服务商或中转平台可能没有应用开关。'
          : 'Reasoning tokens were reported with thinking off. The provider or relay may have ignored the switch.',
    ProbeReason.noControl =>
      isChinese
          ? '关闭后为 0，缺少两次都有推理用量的对照组。'
          : 'Off reported zero without a consistently positive control.',
    ProbeReason.separated =>
      isChinese
          ? '两道题的推理用量均有明显差异，变化方向一致。'
          : 'Both questions showed a clear difference in the same direction.',
    ProbeReason.similar =>
      isChinese
          ? '两道题的用量均相近。题目可能过于简单，服务商或中转平台也可能忽略了档位。'
          : 'Both pairs were close. The tasks may be too easy, or the provider or relay may have ignored the levels.',
    ProbeReason.noTrend =>
      isChinese ? '样本差异不足或方向不一致。' : 'The difference was small or inconsistent.',
    ProbeReason.incomplete || ProbeReason.rejected => probeFailure(check.first),
  };

  String get probeScope => isChinese
      ? '仅反映这两道题上报的用量，不能证明平台内部行为。结果按接口和模型保存在本机，换密钥或服务更新后可重新检测。'
      : 'Only the reported counts on these questions are measured. They cannot prove server behavior. Results are local to this endpoint and model. Recheck after key or service changes.';

  String get probeThresholds => isChinese
      ? '两道题的差值都达到 16 Token 且达到较小值的 25%，方向一致且符合已知档位顺序，才算差异明显。两次差值都不超过 4 Token 或较大值的 10%，视为相近。没有明确推理用量、回答截断或缺少对照时不作验证。'
      : 'A clear difference needs at least 16 tokens and 25% of the smaller count in both pairs, in the same direction and consistent with known levels. Differences within 4 tokens or 10% of the larger count in each pair are considered close. Missing, truncated or unpaired measurements cannot verify a setting.';
}
